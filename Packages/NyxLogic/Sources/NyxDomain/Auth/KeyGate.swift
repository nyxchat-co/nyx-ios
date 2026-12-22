import NyxFoundation
import os

/// The process-wide holder of the two data keys, and the gate in front of them: the SQLCipher
/// passphrase and the Navia store seed (`docs/protocols/push.md`, "What a woken app does"). A PIN
/// or a biometric unlock `load(_:)`s them from the key vault, `open()` lets the session use them,
/// and `close()` zeroes them when the session closes, both in `AuthenticationStateManager`. A
/// process the user has not unlocked therefore holds no key at all, whatever started it: a closed
/// gate holds nothing.
///
/// The two places that read a key or open a store check the gate first (`requireOpen(_:)`):
/// - `Site.databasePassphrase`: `dbPassphrase()`, which the database's open takes the passphrase
///   from (`DatabasePassphraseProvider`);
/// - `Site.naviaOpen`: `naviaSeed()`, and the Navia open, before it constructs the native
///   interface.
///
/// A refusal is a thrown `KeyGateClosedError` in every build, logged first as one fixed line at
/// the error level, which release builds keep. A debug build therefore fails the same way a
/// release build does, and shows it in the log and in the counters. A refusal never traps: a
/// message handler that outlasts the session close's wait for it, and then needs the Navia the
/// close has shut, meets the gate legitimately, and a trap there would end the process. A refusal
/// never hands back a value either, since an empty passphrase would have SQLCipher open the file
/// unencrypted.
///
/// The getters hand out copies and the caller wipes them. What a copy was handed to is not the
/// gate's to take back: an open Navia stays usable until the session close shuts it, and the
/// database keeps the copy it was opened with until the lock closes it (`DatabaseLock`).
///
/// Every check and every refusal is counted per site, in every build, so a test can tell that a
/// path read nothing (`checkCount(_:)`, `refusalCount(_:)`). Safe from any thread: the state sits
/// behind one lock.
public final class KeyGate: Sendable {
  /// Where a key is read or a store opened. The raw value is the Android `Site`'s name, which the
  /// refusal and its log line carry.
  public enum Site: String, CaseIterable, Sendable {
    case databasePassphrase = "DATABASE_PASSPHRASE"
    case naviaOpen = "NAVIA_OPEN"
  }

  private struct State: Sendable {
    var isOpen = false
    var keys: UnwrappedKeys?
    var checks: [Site: Int] = [:]
    var refusals: [Site: Int] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let log: NyxLog
  private let duringSnapshotCopy: @Sendable () -> Void

  /// A closed gate holding nothing, as in a process that has seen no PIN, that logs its refusals
  /// to `log`.
  public convenience init(log: NyxLog = NyxLog(.keys)) {
    self.init(log: log, duringSnapshotCopy: {})
  }

  /// A gate that runs `duringSnapshotCopy` inside `snapshot()`, between the copy of the two
  /// buffers: a seam for the tests of a `close()` racing the snapshot.
  init(log: NyxLog, duringSnapshotCopy: @escaping @Sendable () -> Void) {
    self.log = log
    self.duringSnapshotCopy = duringSnapshotCopy
  }

  /// True from a PIN until the session closes.
  public var isOpen: Bool {
    state.withLock { $0.isOpen }
  }

  /// True when no key is held: nothing loaded, or the keys wiped by `close()`. For the tests of
  /// the lock's promise that a closed gate holds nothing.
  public var isCleared: Bool {
    state.withLock { $0.keys == nil }
  }

  /// True when keys are held, open or not; the vault's re-wrap reads this.
  public var holdsKeys: Bool {
    state.withLock { $0.keys != nil }
  }

  /// Stores `keys`, replacing and wiping any held before. Does not open the gate. The gate owns
  /// the buffers from here on and wipes them at `close()`; the caller keeps no use of them.
  public func load(_ keys: UnwrappedKeys) {
    let previous = state.withLock { state -> UnwrappedKeys? in
      defer { state.keys = keys }
      return state.keys
    }
    if let previous, previous !== keys { previous.zero() }
  }

  /// Opens the gate. Called at a PIN, before the session turns authenticated. Idempotent.
  ///
  /// - Throws: `KeyGateNoKeysError` when no keys are loaded; the gate stays closed.
  public func open() throws(KeyGateNoKeysError) {
    let hasKeys = state.withLock { state in
      if state.keys != nil { state.isOpen = true }
      return state.keys != nil
    }
    if !hasKeys { throw .opened }
  }

  /// Closes the gate and wipes the keys it holds. Called when the session closes, before the
  /// socket and Navia are shut.
  public func close() {
    let keys = state.withLock { state -> UnwrappedKeys? in
      state.isOpen = false
      defer { state.keys = nil }
      return state.keys
    }
    keys?.zero()
  }

  /// A copy of the SQLCipher passphrase; the caller wipes it.
  ///
  /// - Throws: `KeyGateClosedError` when the gate is closed.
  public func dbPassphrase() throws(KeyGateClosedError) -> SecretBytes {
    try read(.databasePassphrase) { $0.dbPassphrase() }
  }

  /// A copy of the Navia store seed; the caller wipes it.
  ///
  /// - Throws: `KeyGateClosedError` when the gate is closed.
  public func naviaSeed() throws(KeyGateClosedError) -> SecretBytes {
    try read(.naviaOpen) { $0.naviaSeed() }
  }

  /// A copy of both keys, for the vault to wrap; the caller wipes it. Not behind a site: only the
  /// vault asks, after a PIN has loaded the keys, and it refuses when none is held.
  ///
  /// - Throws: `KeyGateNoKeysError` when no keys are held.
  public func snapshot() throws(KeyGateNoKeysError) -> UnwrappedKeys {
    // Unchecked: the copy leaves the lock as its caller's, the one owner of a new buffer. Copied
    // under the lock, so a close cannot zero the keys between the read and the copy.
    let between = duringSnapshotCopy
    guard let copied = state.withLockUnchecked({ $0.keys?.copy(between: between) }) else {
      throw .snapshot
    }
    return copied
  }

  /// Returns when the gate is open. When it is closed, logs one fixed line naming `site` and
  /// throws `KeyGateClosedError`. Each call is counted for `site`, and each refusal as well.
  ///
  /// - Throws: `KeyGateClosedError` when the gate is closed.
  public func requireOpen(_ site: Site) throws(KeyGateClosedError) {
    let isOpen = state.withLock { state in
      state.checks[site, default: 0] += 1
      if !state.isOpen {
        state.refusals[site, default: 0] += 1
      }
      return state.isOpen
    }
    if isOpen { return }
    log.error("Key gate closed - \(site.rawValue) refused")
    throw KeyGateClosedError(site: site)
  }

  /// How many times `requireOpen(_:)` was called for `site` in this process, refusals included.
  public func checkCount(_ site: Site) -> Int {
    state.withLock { $0.checks[site, default: 0] }
  }

  /// How many times `requireOpen(_:)` refused `site` in this process.
  public func refusalCount(_ site: Site) -> Int {
    state.withLock { $0.refusals[site, default: 0] }
  }

  /// How many times `requireOpen(_:)` refused, at any site, in this process.
  public func refusalCount() -> Int {
    state.withLock { $0.refusals.values.reduce(0, +) }
  }

  /// The check at `site` and the copy `copy` makes of the keys, in one hold of the lock: a close
  /// cannot land between them.
  private func read(
    _ site: Site, _ copy: (UnwrappedKeys) -> SecretBytes
  ) throws(KeyGateClosedError) -> SecretBytes {
    // Unchecked: the copy leaves the lock as its caller's, the one owner of a new buffer
    let copied = state.withLockUnchecked { state -> SecretBytes? in
      state.checks[site, default: 0] += 1
      guard state.isOpen, let keys = state.keys else {
        state.refusals[site, default: 0] += 1
        return nil
      }
      return copy(keys)
    }
    guard let copied else {
      log.error("Key gate closed - \(site.rawValue) refused")
      throw KeyGateClosedError(site: site)
    }
    return copied
  }
}

extension KeyGate: DatabasePassphraseProvider {
  /// `dbPassphrase()`: the passphrase the database opens with.
  public func getDatabasePassphrase() throws -> SecretBytes {
    try dbPassphrase()
  }
}

/// Thrown by `KeyGate.open()` and `KeyGate.snapshot()` when no keys are held: the port of the
/// `IllegalStateException` of nyx-android's `KeyGate`.
public struct KeyGateNoKeysError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The text of the Android exception.
  public let message: String

  /// `open()` with no keys loaded.
  static let opened = KeyGateNoKeysError(message: "KeyGate opened with no keys")

  /// `snapshot()` with no keys held.
  static let snapshot = KeyGateNoKeysError(message: "KeyGate holds no keys")

  public var description: String { message }
}
