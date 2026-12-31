import CryptoKit
import Foundation
@preconcurrency import Navia
import NyxArchiveFormat
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxSecurity
import os

@testable import NyxBackup

// MARK: - Navia

/// A Navia store held in a dictionary, behaving like the real one for a fresh store:
/// `importEntries` fails on an existing key. The port of `FakeNaviaStore`.
final class FakeNaviaStore: NaviaEntryStore, @unchecked Sendable {
  struct StoreUnavailable: Error {}
  struct Exists: Error {}

  /// What Askar says for an entry it does not hold: Navia's own error, which `isMissingEntry`
  /// reads by its text.
  static var notFound: DidCommError {
    .DatabaseError(message: "Database error: Entry Not Found in the store")
  }

  private struct State {
    var categories: [String: [(key: String, value: [UInt8])]] = [:]
    var failRemove = false
    var missingKeysAreErrors = false
    var removed: [String] = []
    var importError: (any Error)?
    var exported: [Buffer] = []
    var imported: [Buffer] = []
  }

  /// The place and size of a buffer the archive code was handed, kept as numbers: the test reads it
  /// back later without holding a reference, which would make the code's wipe copy the array.
  struct Buffer: Sendable {
    let address: UInt
    let count: Int

    init(_ bytes: [UInt8]) {
      address = bytes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
      count = bytes.count
    }

    /// The bytes the buffer holds now, which stay readable only while its owner keeps them.
    var contents: [UInt8] {
      guard let start = UnsafeRawPointer(bitPattern: address) else { return [] }
      return Array(UnsafeRawBufferPointer(start: start, count: count))
    }
  }

  /// The buffers of every value `exportEntries` handed out, in order.
  var exportedBuffers: [Buffer] { state.withLock { $0.exported } }

  /// The buffers of every value `importEntries` was handed, in order.
  var importedBuffers: [Buffer] { state.withLock { $0.imported } }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  /// When set, `remove` throws, as a store that cannot be reached would.
  var failRemove: Bool {
    get { state.withLock { $0.failRemove } }
    set { state.withLock { $0.failRemove = newValue } }
  }

  /// When set, `remove` of a key the store does not hold throws the `not found` Askar writes.
  var missingKeysAreErrors: Bool {
    get { state.withLock { $0.missingKeysAreErrors } }
    set { state.withLock { $0.missingKeysAreErrors = newValue } }
  }

  /// The `category/key` of every entry removed, in order.
  var removed: [String] { state.withLock { $0.removed } }

  /// When set, `importEntries` throws it before it adds anything: a cancellation that lands there.
  var importError: (any Error)? {
    get { state.withLock { $0.importError } }
    set { state.withLock { $0.importError = newValue } }
  }

  func put(_ category: String, _ key: String, _ value: String) {
    state.withLock { state in
      var entries = state.categories[category] ?? []
      entries.removeAll { $0.key == key }
      entries.append((key, Array(value.utf8)))
      state.categories[category] = entries
    }
  }

  /// `put` of a record as the store's `insert` keeps it: the JSON encoding of its text.
  func insert(_ category: String, _ key: String, _ text: String) {
    let encoded = (try? JSONEncoder().encode(text)) ?? Data()
    put(category, key, String(decoding: encoded, as: UTF8.self))
  }

  func keys(_ category: String) -> Set<String> {
    state.withLock { Set(($0.categories[category] ?? []).map(\.key)) }
  }

  /// The values of `category`, as the archive code reads them.
  func values(_ category: String) -> [[UInt8]] {
    state.withLock { ($0.categories[category] ?? []).map(\.value) }
  }

  func text(_ category: String, _ key: String) -> String? {
    state.withLock { state in
      (state.categories[category] ?? []).first { $0.key == key }
        .map { String(decoding: $0.value, as: UTF8.self) }
    }
  }

  var isEmpty: Bool { state.withLock { $0.categories.values.allSatisfy(\.isEmpty) } }

  /// A buffer of its own, as Navia's answer is: the store's own bytes are not the caller's to wipe.
  private static func copy(_ bytes: [UInt8]) -> [UInt8] {
    bytes.withUnsafeBufferPointer { Array($0) }
  }

  func exportEntries(category: String) async throws -> [NaviaRawEntry] {
    state.withLock { state in
      (state.categories[category] ?? []).map { entry in
        let value = Self.copy(entry.value)
        state.exported.append(Buffer(value))
        return NaviaRawEntry(key: entry.key, value: value)
      }
    }
  }

  func importEntries(category: String, entries: [NaviaRawEntry]) async throws {
    try state.withLock { state in
      if let error = state.importError { throw error }
      var target = state.categories[category] ?? []
      for entry in entries {
        if target.contains(where: { $0.key == entry.key }) { throw Exists() }
        state.imported.append(Buffer(entry.value))
        target.append((entry.key, Self.copy(entry.value)))
      }
      state.categories[category] = target
    }
  }

  func remove(category: String, key: String) async throws {
    try state.withLock { state in
      if state.failRemove { throw StoreUnavailable() }
      var entries = state.categories[category] ?? []
      let before = entries.count
      entries.removeAll { $0.key == key }
      if entries.count == before && state.missingKeysAreErrors { throw Self.notFound }
      state.categories[category] = entries
      state.removed.append("\(category)/\(key)")
    }
  }
}

/// The key a passphrase gives under the test's cheap stand-in for Argon2id: SHA-256 of the
/// NFKC UTF-8 of the passphrase and the salt, as `FakeNaviaStore.mock` answers `deriveBackupKey`.
struct HashArgon2: Argon2Kdf {
  func derive(
    secret: SecretBytes, salt: [UInt8], params: Argon2Params
  ) async throws -> SecretBytes {
    let input = secret.withUnsafeBytes { Array($0) } + salt
    return SecretBytes(copying: Array(SHA256.hash(data: input)))
  }
}

// MARK: - Settings

final class FakePrefsStore: BackupPrefsStore, @unchecked Sendable {
  struct DiskError: Error {}

  private struct State {
    var current: BackupPrefs
    var written: BackupPrefs?
    var failWrite = false
    var removed: [String] = []
    var failRemove = false
    var beforeWrite: (@Sendable () -> Void)?
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ current: BackupPrefs = BackupPrefs()) {
    state = OSAllocatedUnfairLock(initialState: State(current: current))
  }

  var current: BackupPrefs {
    get { state.withLock { $0.current } }
    set { state.withLock { $0.current = newValue } }
  }

  var written: BackupPrefs? { state.withLock { $0.written } }

  var failWrite: Bool {
    get { state.withLock { $0.failWrite } }
    set { state.withLock { $0.failWrite = newValue } }
  }

  func read() async throws -> BackupPrefs { current }

  /// Runs when `write` is called, before it stores anything.
  var beforeWrite: (@Sendable () -> Void)? {
    get { state.withLock { $0.beforeWrite } }
    set { state.withLock { $0.beforeWrite = newValue } }
  }

  func write(_ prefs: BackupPrefs) async throws {
    beforeWrite?()
    try state.withLock { state in
      if state.failWrite { throw DiskError() }
      // As the store: the display name and avatar are the profile's, not written here
      var stored = prefs
      stored.strings[BackupPrefKeys.displayName] = nil
      stored.strings[BackupPrefKeys.avatar] = nil
      state.written = stored
    }
  }

  /// When set, `remove` throws and takes nothing back.
  var failRemove: Bool {
    get { state.withLock { $0.failRemove } }
    set { state.withLock { $0.failRemove = newValue } }
  }

  /// The keys `remove` was asked for, in order.
  var removed: [String] { state.withLock { $0.removed } }

  func remove(keys: [String]) async throws {
    try state.withLock { state in
      if state.failRemove { throw DiskError() }
      state.removed += keys
      guard var written = state.written else { return }
      for key in keys {
        written.strings[key] = nil
        written.longs[key] = nil
        written.bools[key] = nil
      }
      state.written =
        written.strings.isEmpty && written.longs.isEmpty && written.bools.isEmpty
        ? nil : written
    }
  }
}

final class FakeMarker: RestoreMarker, @unchecked Sendable {
  struct KeychainRefused: Error {}

  private let flag: OSAllocatedUnfairLock<Bool>
  private let failing = OSAllocatedUnfairLock(initialState: false)

  init(pending: Bool = false) {
    flag = OSAllocatedUnfairLock(initialState: pending)
  }

  var pending: Bool { flag.withLock { $0 } }

  func isPending() throws -> Bool { pending }

  func set() throws { flag.withLock { $0 = true } }

  /// When set, `clear` throws and the flag stays as it is, as a Keychain write that is refused.
  var failClear: Bool {
    get { failing.withLock { $0 } }
    set { failing.withLock { $0 = newValue } }
  }

  func clear() throws {
    if failClear { throw KeychainRefused() }
    flag.withLock { $0 = false }
  }
}

/// The time the restore recorded for the ratchet's `have_until`, in memory.
final class KitHistory: RestoredHistory, @unchecked Sendable {
  struct DiskError: Error {}

  private let stored: OSAllocatedUnfairLock<Int64?>
  private let failing = OSAllocatedUnfairLock(initialState: false)
  private let failingSet = OSAllocatedUnfairLock(initialState: false)

  init(_ value: Int64? = nil) {
    stored = OSAllocatedUnfairLock(initialState: value)
  }

  var value: Int64? {
    get { stored.withLock { $0 } }
    set { stored.withLock { $0 = newValue } }
  }

  /// When set, `clear` throws and takes nothing back.
  var failClear: Bool {
    get { failing.withLock { $0 } }
    set { failing.withLock { $0 = newValue } }
  }

  /// When set, `set` throws and stores nothing.
  var failSet: Bool {
    get { failingSet.withLock { $0 } }
    set { failingSet.withLock { $0 = newValue } }
  }

  func get() throws -> Int64? { value }

  func set(_ newestMs: Int64) throws {
    if failSet { throw DiskError() }
    stored.withLock { $0 = newestMs }
  }

  func clear() throws {
    if failClear { throw DiskError() }
    stored.withLock { $0 = nil }
  }
}

final class KitDeviceEpoch: DeviceEpochRepository, @unchecked Sendable {
  struct DiskError: Error {}

  private let epoch: OSAllocatedUnfairLock<Int64?>
  private let failing = OSAllocatedUnfairLock(initialState: false)

  init(_ value: Int64? = nil) {
    epoch = OSAllocatedUnfairLock(initialState: value)
  }

  var value: Int64? {
    get { epoch.withLock { $0 } }
    set { epoch.withLock { $0 = newValue } }
  }

  /// When set, `clear` throws and takes nothing back.
  var failClear: Bool {
    get { failing.withLock { $0 } }
    set { failing.withLock { $0 = newValue } }
  }

  func get() throws -> Int64? { value }

  func set(_ epoch: Int64) throws { self.epoch.withLock { $0 = epoch } }

  func clear() throws {
    if failClear { throw DiskError() }
    epoch.withLock { $0 = nil }
  }
}

// MARK: - Repositories

/// The user repository of one phone: whether setup completed, and the profile `saveOnboardingProfile`
/// was given.
final class KitUserRepository: UserRepository, @unchecked Sendable {
  struct SavedProfile: Equatable {
    var displayName: String
    var avatar: String?
    var biometricsEnabled: Bool
  }

  struct SaveRefused: Error {}

  private struct State {
    var setupComplete = false
    var saved: SavedProfile?
    var failSave = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var setupComplete: Bool {
    get { state.withLock { $0.setupComplete } }
    set { state.withLock { $0.setupComplete = newValue } }
  }

  var saved: SavedProfile? { state.withLock { $0.saved } }

  /// When set, `saveOnboardingProfile` throws and saves nothing: the setup flag is not written.
  var failSave: Bool {
    get { state.withLock { $0.failSave } }
    set { state.withLock { $0.failSave = newValue } }
  }

  func isSetupComplete() async throws -> Bool { setupComplete }

  func repairSetupFlag() async throws { setupComplete = true }

  func saveOnboardingProfile(
    displayName: String, avatar: String?, biometricsEnabled: Bool
  ) async throws {
    try state.withLock { state in
      if state.failSave { throw SaveRefused() }
      state.saved = SavedProfile(
        displayName: displayName, avatar: avatar, biometricsEnabled: biometricsEnabled)
      state.setupComplete = true
    }
  }

  func getCurrentUser() async throws -> User? { nil }

  func getLockScreenProfile() async throws -> LockScreenProfile? { nil }

  func updateAvatar(_ avatarUrl: String) async throws {}

  func clearUserData() async throws {}
}

/// The onboarding data of one phone: the PIN record the PIN setup held, and how often `clearAll`
/// ran, which also forgets the PIN as the real one does.
final class KitOnboarding: OnboardingRepository, @unchecked Sendable {
  struct ClearRefused: Error {}

  private struct State {
    var pin: String? = "pin-record"
    var clearAllCalls = 0
    var failClearAll = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var pin: String? {
    get { state.withLock { $0.pin } }
    set { state.withLock { $0.pin = newValue } }
  }

  var clearAllCalls: Int { state.withLock { $0.clearAllCalls } }

  /// When set, `clearAll` throws after it is counted.
  var failClearAll: Bool {
    get { state.withLock { $0.failClearAll } }
    set { state.withLock { $0.failClearAll = newValue } }
  }

  func getPin() async throws -> String? { pin }

  func clearAll() async throws {
    let refused = state.withLock { state in
      state.clearAllCalls += 1
      state.pin = nil
      return state.failClearAll
    }
    if refused { throw ClearRefused() }
  }

  func setPin(_ pin: String) async throws { self.pin = pin }

  func setBiometricsEnabled(_ enabled: Bool) async throws {}

  func isBiometricsEnabled() async throws -> Bool { false }

  func setDisplayName(_ displayName: String) async throws {}

  func getDisplayName() async throws -> String? { nil }

  func setAvatar(_ avatar: String) async throws {}

  func getAvatar() async throws -> String? { nil }

  func setUserInfo(displayName: String, avatar: String) async throws {}

  func clearData() async throws {}
}

// MARK: - Files

/// The attachments directory of one phone, with the one rule of `AttachmentFileStore.fileFor`
/// that matters here: a name is a single path segment.
final class DirectoryFileStore: BackupFileStore {
  let directory: URL

  init(directory: URL) {
    self.directory = directory
  }

  func fileFor(_ localFile: String) throws -> URL {
    guard !localFile.isEmpty, localFile != ".", localFile != "..", !localFile.contains("/") else {
      throw LocalFileNameError()
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appending(path: localFile, directoryHint: .notDirectory)
  }

  func hold(_ localFile: String) {}

  func release(_ localFile: String) {}
}

// MARK: - Streams

/// A source over bytes in memory.
final class MemorySource: ArchiveByteSource {
  private let bytes: [UInt8]
  private let offset = OSAllocatedUnfairLock(initialState: 0)

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    offset.withLockUnchecked { offset in
      let count = min(buffer.count, bytes.count - offset)
      if count > 0 {
        UnsafeMutableRawBufferPointer(rebasing: buffer[..<count]).copyBytes(
          from: bytes[offset..<(offset + count)])
      }
      offset += count
      return count
    }
  }
}

/// A sink that keeps the bytes and counts its closes and cancels.
final class MemorySink: ArchiveByteSink {
  private struct State {
    var bytes: [UInt8] = []
    var closes = 0
    var cancels = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var bytes: [UInt8] { state.withLock { $0.bytes } }
  var closes: Int { state.withLock { $0.closes } }
  var cancels: Int { state.withLock { $0.cancels } }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    state.withLockUnchecked { $0.bytes.append(contentsOf: bytes) }
  }

  func close() throws { state.withLock { $0.closes += 1 } }

  func cancel() { state.withLock { $0.cancels += 1 } }
}

/// A source that serves `served` bytes of `bytes` and then fails: a connection that dropped.
final class FailingSource: ArchiveByteSource {
  struct SocketClosed: Error {}

  private let bytes: [UInt8]
  private let served: Int
  private let offset = OSAllocatedUnfairLock(initialState: 0)

  init(_ bytes: [UInt8], failingAfter served: Int) {
    self.bytes = bytes
    self.served = served
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    try offset.withLockUnchecked { offset in
      if offset >= served { throw SocketClosed() }
      let count = min(buffer.count, served - offset)
      UnsafeMutableRawBufferPointer(rebasing: buffer[..<count]).copyBytes(
        from: bytes[offset..<(offset + count)])
      offset += count
      return count
    }
  }
}

/// A source that serves `bytes` up to `blockingAt` and then blocks the reading thread until
/// `cancel()`, which wakes it with an error: a socket with no data yet.
final class BlockingSource: ArchiveByteSource {
  struct Cancelled: Error {}

  private let bytes: [UInt8]
  private let blockingAt: Int
  private let offset = OSAllocatedUnfairLock(initialState: 0)
  private let gate = DispatchSemaphore(value: 0)
  private let blocked = DispatchSemaphore(value: 0)
  private let cancelled = OSAllocatedUnfairLock(initialState: false)

  init(_ bytes: [UInt8], blockingAt: Int) {
    self.bytes = bytes
    self.blockingAt = blockingAt
  }

  /// Waits until a read is blocked, for up to `seconds`.
  func waitUntilBlocked(seconds: Double = 30) -> Bool {
    blocked.wait(timeout: .now() + seconds) == .success
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let position = offset.withLock { $0 }
    if position >= blockingAt {
      blocked.signal()
      gate.wait()
      throw Cancelled()
    }
    let count = min(buffer.count, blockingAt - position)
    UnsafeMutableRawBufferPointer(rebasing: buffer[..<count]).copyBytes(
      from: bytes[position..<(position + count)])
    offset.withLock { $0 += count }
    return count
  }

  func cancel() {
    let first = cancelled.withLock { state in
      defer { state = true }
      return !state
    }
    if first { gate.signal() }
  }
}

// MARK: - Keychain

/// A Keychain in memory, for the encrypted preferences.
final class MemoryKeychain: KeychainStoring, @unchecked Sendable {
  private struct State {
    var items: [String: Data] = [:]
    var failReads = false
  }

  struct Refused: Error {}

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Makes every read throw, as a Keychain does while the device is locked.
  var failReads: Bool {
    get { state.withLock { $0.failReads } }
    set { state.withLock { $0.failReads = newValue } }
  }

  func read(account: String) throws -> Data? {
    try state.withLock { state in
      if state.failReads { throw Refused() }
      return state.items[account]
    }
  }

  func add(_ value: Data, account: String) throws -> Bool {
    state.withLock { state in
      if state.items[account] != nil { return false }
      state.items[account] = value
      return true
    }
  }

  func write(_ value: Data, account: String) throws {
    state.withLock { $0.items[account] = value }
  }

  func delete(account: String) throws {
    state.withLock { _ = $0.items.removeValue(forKey: account) }
  }

  func deleteAll() throws {
    state.withLock { $0.items = [:] }
  }
}
