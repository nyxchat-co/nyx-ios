import Foundation
import NyxDomain
import NyxFoundation
import NyxTor
import os

/// Keeps the `WakeState` in one file of the app's own `Library/Application Support`, with the
/// protection `completeUntilFirstUserAuthentication`, not the Keychain: the Keychain items of the app
/// are readable only while the phone is unlocked, and a refresh task on a locked phone, after the
/// first unlock, must still read the tags. The file is excluded from backups, so a restored install
/// starts with no mailbox. Duress and reset delete it.
///
/// The file holds slot ids and precomputed tags, never a wake key and never a mailbox kind. The open
/// app hands the keys in (`sync`, `register`, `mute`, `unregister`); the store derives the slots and
/// the tags for the days from the cursor to `AppConstants.Mailbox.wakeAheadDays` past today, and
/// keeps the keys only in memory for the next call of the same process. The slot list is padded with
/// ids and tags that look like a mailbox's to a multiple of `AppConstants.Mailbox.wakeSlotPad`, and
/// empty when there is no mailbox. The padding comes from a seed the open app keeps behind the PIN
/// (`WakeTags.padKey`), so it is the same at every rebuild: two copies of the file taken across an
/// unlock do not tell the real slots from the padding.
///
/// Read once and kept in memory; every write goes to the file first. A file the system does not hand
/// over, as before the first unlock, reads as empty for now: it is read again at the next call and
/// never written over. One that holds no state is empty and is replaced by the next write. Safe from
/// any thread.
public final class WakeTagStore: Sendable {
  static let fileName = "nyx_wake.bin"

  private struct Memory {
    var state: WakeState?
    /// The keys the last `sync` of this process left; nil until there was one.
    var known: [WakeKey]?
    /// The seed of the padding, handed in with the keys and kept as long as they are.
    var padSeed: Data?
  }

  private let url: URL
  private let now: @Sendable () -> Int64
  private let cache = OSAllocatedUnfairLock<Memory>(initialState: Memory())
  private let log = NyxLog(.push)

  public init(
    directory: URL, now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis }
  ) {
    url = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
    self.now = now
  }

  public func read() -> WakeState { stored() ?? WakeState() }

  /// The state, or nil while the file cannot be read.
  public func stored() -> WakeState? {
    cache.withLock { memory in try? current(&memory) }
  }

  /// Writes what `transform` makes of the state, when it changes it, and returns the result.
  ///
  /// - Throws: `WakeStateUnreadableError` while the file cannot be read, and what the write throws;
  ///   the state stays as it was.
  @discardableResult
  public func update(_ transform: @Sendable (WakeState) -> WakeState) throws -> WakeState {
    try cache.withLock { memory in try apply(&memory, transform) }
  }

  /// Makes the slots exactly those of `keys`, and their tags the window's. The cursor stays, and a
  /// pending hit of a slot that is gone does not. The mailbox table is the truth, so this runs from
  /// it when a session opens, after a restore and whenever a mailbox or a mute changes.
  /// `padSeed` (32 bytes) fixes the padding slots.
  public func sync(_ keys: [WakeKey], padSeed: Data) throws {
    try cache.withLock { memory in
      memory.known = keys
      memory.padSeed = padSeed
      try rebuild(&memory)
    }
  }

  /// Lets go of the keys the last `sync` left in memory, as the session that held them closes:
  /// `register`, `mute` and `unregister` do nothing until the next `sync`.
  public func forgetKeys() {
    cache.withLock { $0.known = nil }
  }

  /// Adds `key`. Nothing until the first `sync` of the process, which has every mailbox.
  public func register(_ key: String) throws {
    try cache.withLock { memory in
      guard var keys = memory.known, !keys.contains(where: { $0.key == key }) else { return }
      keys.append(WakeKey(key: key))
      memory.known = keys
      try rebuild(&memory)
    }
  }

  public func unregister(_ key: String) throws {
    try cache.withLock { memory in
      guard let keys = memory.known, keys.contains(where: { $0.key == key }) else { return }
      memory.known = keys.filter { $0.key != key }
      try rebuild(&memory)
    }
  }

  /// Mutes `key` until `untilMs`, epoch milliseconds; 0 lifts it.
  public func mute(_ key: String, untilMs: Int64) throws {
    try cache.withLock { memory in
      guard let keys = memory.known,
        keys.contains(where: { $0.key == key && $0.muteUntilMs != untilMs })
      else { return }
      memory.known = keys.map { $0.key == key ? WakeKey(key: key, muteUntilMs: untilMs) : $0 }
      try rebuild(&memory)
    }
  }

  /// Runs `catchUp` over the slots that hit and are still pending. A slot stays pending until its
  /// mailbox is up, so an app that is ended while Tor is down, or between two mailboxes, loses
  /// none.
  public func catchUpPending(_ catchUp: @Sendable (Set<String>) async -> Set<String>) async {
    let hit = read().pending
    if hit.isEmpty { return }
    let owed = await catchUp(hit)
    try? settle(hit.subtracting(owed))
  }

  /// The slots hit whose mailboxes have not been brought up since.
  public func pendingHits() -> Set<String> { read().pending }

  /// Forgets the pending slots `keys`, whose mailboxes are up.
  func settle(_ keys: Set<String>) throws {
    if keys.isEmpty { return }
    try update {
      var next = $0
      next.pending.subtract(keys)
      return next
    }
  }

  /// Remembers the bridge choice for the closed app: Tor starts with it when the keychain cannot be
  /// read.
  public func setBridges(_ choice: TorBridgeChoice) throws {
    try update { state in
      var next = state
      next.bridges = WakeBridges(choice)
      return next
    }
  }

  /// Forgets the copy of the bridge choice, so a pass refuses to start Tor until one is saved.
  public func clearBridges() throws {
    try update {
      var next = $0
      next.bridges = nil
      return next
    }
  }

  /// The saved bridge choice, as the last `setBridges` left it.
  ///
  /// - Throws: `WakeBridgesUnknownError` when none was saved or the copy cannot be read, so a start
  ///   never goes to the network without the bridge the person chose.
  public func bridges() throws -> TorBridgeChoice {
    guard let choice = read().bridges?.choice else { throw WakeBridgesUnknownError() }
    return choice
  }

  /// The route memory, which the closed app reads and writes without the keychain.
  public func bridgeMemory() -> TorBridgeMemory? { read().bridgeMemory }

  /// Stores the route memory, or forgets it with nil. A write that fails changes nothing: the next
  /// session tries direct first.
  public func setBridgeMemory(_ memory: TorBridgeMemory?) {
    try? update {
      var next = $0
      next.bridgeMemory = memory
      return next
    }
  }

  /// Deletes the file: duress and reset.
  public func clear() {
    cache.withLock { memory in
      try? FileManager.default.removeItem(at: url)
      memory = Memory(state: WakeState(), known: nil, padSeed: nil)
    }
  }

  private func apply(_ memory: inout Memory, _ transform: (WakeState) -> WakeState) throws
    -> WakeState
  {
    let current = try current(&memory)
    let next = transform(current)
    if next != current { try save(next) }
    memory.state = next
    return next
  }

  private func rebuild(_ memory: inout Memory) throws {
    guard let keys = memory.known, let seed = memory.padSeed else { return }
    let today = UInt32(max(0, now() / WakeClock.dayMs))
    let real: [(id: String, bytes: Data, muteUntilMs: Int64)] = keys.compactMap {
      guard let bytes = Base64Url.decode($0.key), bytes.count == WakeTags.keyBytes else {
        return nil
      }
      return (WakeTags.slotId(of: bytes), bytes, $0.muteUntilMs)
    }
    let pad = AppConstants.Mailbox.wakeSlotPad
    let padding = real.isEmpty ? 0 : (pad - real.count % pad) % pad
    // Indices below `real.count` are the mailboxes, the ones from there on the padding slots
    let padKeys = (0..<padding).map { WakeTags.padKey(seed: seed, index: $0) }
    let order = Array(0..<(real.count + padding)).shuffled()
    let slots = order.map { index -> WakeSlot in
      guard index < real.count else {
        return WakeSlot(id: WakeTags.slotId(of: padKeys[index - real.count]))
      }
      return WakeSlot(id: real[index].id, muteUntilMs: real[index].muteUntilMs)
    }
    let ids = Set(slots.map(\.id))
    let current = try current(&memory)
    let first = max(
      UInt32(max(0, Int(today) - (AppConstants.Mailbox.wakeRetentionDays - 1))),
      current.cursor?.day ?? 0)
    let last = today + UInt32(AppConstants.Mailbox.wakeAheadDays + 1)
    var days: [UInt32: Data] = [:]
    if !real.isEmpty, first <= last {
      for day in first...last {
        var tags = Data()
        for index in order {
          let key = index < real.count ? real[index].bytes : padKeys[index - real.count]
          tags.append(WakeTags.dayBytes(of: key, day: day))
        }
        days[day] = tags
      }
    }
    try apply(&memory) { state in
      var next = state
      next.slots = slots
      next.days = days
      next.pending = state.pending.intersection(ids)
      return next
    }
  }

  private func save(_ state: WakeState) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(state).write(
      to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    try? url.excludeFromBackup()
  }

  private func current(_ memory: inout Memory) throws -> WakeState {
    if let state = memory.state { return state }
    let state = try load()
    memory.state = state
    return state
  }

  private func load() throws -> WakeState {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return WakeState()
    } catch {
      throw WakeStateUnreadableError()
    }
    guard let state = try? JSONDecoder().decode(WakeState.self, from: data) else {
      log.warning("Wake state unreadable; it reads as empty until the next write")
      return WakeState()
    }
    return state
  }
}

/// The wake file is there and the system does not hand it over yet.
public struct WakeStateUnreadableError: Error, Sendable, Equatable {}

/// The wake store holds no bridge choice, or one this build cannot read.
public struct WakeBridgesUnknownError: Error, Sendable, Equatable {}

/// The route memory of the Tor controller, kept in the wake file so the closed app can read and
/// write it before the first unlock.
public struct WakeBridgeMemory: TorBridgeMemoryStore {
  private let store: WakeTagStore

  public init(_ store: WakeTagStore) {
    self.store = store
  }

  public func read() -> TorBridgeMemory? { store.bridgeMemory() }

  public func write(_ memory: TorBridgeMemory?) { store.setBridgeMemory(memory) }
}
