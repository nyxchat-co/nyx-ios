import Foundation

/// The stored PIN attempts: nyx-android's `PinAttemptManager.AttemptInfo` without the lockout
/// arithmetic, which the PIN attempt manager does with its clock.
///
/// The lockout is stored on the monotonic clock (`MonotonicClock`): `lockoutEndElapsedMs` is a
/// time on the elapsed time of the boot `bootId` names, so the date and time settings cannot move
/// it.
public struct PinAttemptRecord: Sendable, Hashable {
  /// Wrong PINs in the current cycle.
  public var failedAttempts: Int
  /// Wrong PINs over every cycle, which picks the next lockout's length.
  public var totalFailedAttempts: Int
  /// When the current lockout ends, on the elapsed time of the boot `bootId` names, in
  /// milliseconds; meaningless while `lockoutDurationMs` is 0.
  public var lockoutEndElapsedMs: Int64
  /// How long the current lockout is, in milliseconds; 0 when there is none.
  public var lockoutDurationMs: Int64
  /// The boot the lockout was set or last re-anchored in; empty when none was.
  public var bootId: String

  public init(
    failedAttempts: Int = 0,
    totalFailedAttempts: Int = 0,
    lockoutEndElapsedMs: Int64 = 0,
    lockoutDurationMs: Int64 = 0,
    bootId: String = ""
  ) {
    self.failedAttempts = failedAttempts
    self.totalFailedAttempts = totalFailedAttempts
    self.lockoutEndElapsedMs = lockoutEndElapsedMs
    self.lockoutDurationMs = lockoutDurationMs
    self.bootId = bootId
  }
}

/// The user's preferences that Android keeps encrypted: the port of nyx-android's
/// `data/local/preferences/UserPreferences.kt` (the EncryptedSharedPreferences file `user_prefs`),
/// with its keys, defaults and methods.
///
/// Every value sits in one Keychain item, the JSON object of every key (`KeychainPreferenceFile`):
/// the account `user_prefs` of the service `keychainService`. Every instance reads and changes
/// that one item, as every Android `UserPreferences` shares the one `user_prefs` file, so no
/// instance writes back a value another has since changed, a PIN lockout included. The values last
/// read are kept in memory and answer while the device is locked, as Android keeps the file, and
/// each change is written before this returns, where Android's `apply()` writes in the background.
///
/// The Keychain item opens before the PIN, so it holds only what the lock screen and the app lock
/// need: the PIN attempts, the setup and biometrics flags, the lock timeout and
/// the language. The display name, avatar and mediator DID, which Android keeps here too, are in
/// the encrypted database (`AccountStore`), which only the PIN opens.
///
/// Android's getters that return a one-shot `Flow` are plain throwing reads here. A read that
/// fails throws, never a default that could read as safe (no PIN, not set up). The PIN attempts
/// are a hot stream, as Android's `StateFlow`.
public final class SecurePreferences: Sendable {
  public static let keychainService = "com.nyx.nyxchat.user_prefs"

  /// The account of the item: the Android file's name.
  public static let account = "user_prefs"

  /// The key of the highest organisation directory `version` this device has ever verified
  /// (`getLong` and `saveLong`). Kept here rather than only beside the cached document: clearing
  /// that cache would otherwise reopen the rollback window `docs/protocols/whistles.md`, "Signed
  /// directory" closes.
  public static let keyDirectoryMinVersion = "directory_min_version"

  enum Key {
    static let biometricsEnabled = "biometrics_enabled"
    static let setupCompleted = "setup_completed"
    static let pinFailedAttempts = "pin_failed_attempts"
    static let pinLockoutEndElapsed = "pin_lockout_end_elapsed"
    static let pinLockoutDuration = "pin_lockout_duration"
    static let pinBootId = "pin_boot_id"
    static let pinTotalFailedAttempts = "pin_total_failed_attempts"
    static let languageCode = "language_code"
    static let appLockTimeoutMs = "app_lock_timeout_ms"
  }

  private let file: KeychainPreferenceFile
  private let attempts: PinAttemptBroadcast

  /// The preferences in the Keychain's `keychainService` of `accessGroup`.
  public convenience init(accessGroup: String) {
    self.init(keychain: KeychainStore(service: Self.keychainService, accessGroup: accessGroup))
  }

  /// The preferences in `keychain`.
  public init(keychain: any KeychainStoring) {
    file = KeychainPreferenceFile(keychain: keychain, account: Self.account)
    attempts = PinAttemptBroadcast()
  }

  // MARK: Biometrics

  public func saveBiometricsEnabled(_ enabled: Bool) throws {
    try put(Key.biometricsEnabled, .bool(enabled))
  }

  public func getBiometricsEnabled() throws -> Bool {
    try file.value(Key.biometricsEnabled)?.bool ?? false
  }

  // MARK: App lock and setup

  /// How long the app may stay in the background before it locks again, in milliseconds, or
  /// `defaultValue` when the user never picked one.
  ///
  /// Synchronous, as on Android: the app lock decides inside a lifecycle callback and cannot
  /// wait. Once this instance has read the preferences, it answers from memory when the Keychain
  /// refuses, so it answers while the device is locked too.
  public func getAppLockTimeoutMs(defaultValue: Int64) throws -> Int64 {
    try file.value(Key.appLockTimeoutMs)?.integer ?? defaultValue
  }

  public func saveAppLockTimeoutMs(_ timeoutMs: Int64) throws {
    try put(Key.appLockTimeoutMs, .integer(timeoutMs))
  }

  public func markSetupComplete() throws {
    try put(Key.setupCompleted, .bool(true))
  }

  public func isSetupComplete() throws -> Bool {
    try file.value(Key.setupCompleted)?.bool ?? false
  }

  /// Removes every value. The PIN attempts stream keeps what it last yielded, as Android's
  /// `StateFlow` keeps its value through `clear()`.
  public func clearUserData() throws {
    try file.clear()
  }

  // MARK: Language

  /// The language picked in the app, or nil to follow the system's.
  public func getLanguageCode() throws -> String? {
    try file.value(Key.languageCode)?.string
  }

  public func saveLanguageCode(_ languageCode: String) throws {
    try put(Key.languageCode, .string(languageCode))
  }

  // MARK: PIN attempts

  /// The stored PIN attempts and every change to them: nil when no PIN was ever wrong and no
  /// lockout set, as Android loads them.
  ///
  /// Hot, as Android's `StateFlow`: each stream starts with the current record, then yields each
  /// record `setPinAttemptInfo(_:)` stores that differs from the one before, the latest only when
  /// the caller falls behind. A failed first read ends the stream with its error.
  public func getPinAttemptInfo() -> AsyncThrowingStream<PinAttemptRecord?, any Error> {
    attempts.stream { try self.storedPinAttempts() }
  }

  /// The PIN attempts as they stand, at once rather than through a stream: nil when none are
  /// stored. Nyx-android's `currentPinAttemptInfo`.
  ///
  /// - Throws: `KeychainError` when the attempts cannot be read.
  public func currentPinAttemptInfo() throws -> PinAttemptRecord? {
    try attempts.current { try self.storedPinAttempts() }
  }

  /// Reads the PIN attempts from the Keychain again and makes them the current record, yielding
  /// them to every stream when they differ from the one before. The wipe of a phone calls it once
  /// the Keychain is emptied: Android restarts the process and loads the attempts afresh, where
  /// this process goes on, and the next account must not inherit the counts or the lockout of the
  /// erased one.
  ///
  /// - Throws: `KeychainError` when the attempts cannot be read; the record in memory is dropped
  ///   then, and the next read loads it.
  public func reloadPinAttemptInfo() throws {
    try attempts.reload { try self.storedPinAttempts() }
  }

  /// Stores `info` and yields it to every PIN attempts stream when it differs from the current
  /// record.
  ///
  /// - Throws: `KeychainError` when the write fails; the streams then see no change.
  public func setPinAttemptInfo(_ info: PinAttemptRecord) throws {
    try attempts.update(
      to: info,
      loading: { try self.storedPinAttempts() },
      store: {
        try file.edit { values in
          values[Key.pinFailedAttempts] = .integer(Int64(info.failedAttempts))
          values[Key.pinLockoutEndElapsed] = .integer(info.lockoutEndElapsedMs)
          values[Key.pinLockoutDuration] = .integer(info.lockoutDurationMs)
          values[Key.pinBootId] = .string(info.bootId)
          values[Key.pinTotalFailedAttempts] = .integer(Int64(info.totalFailedAttempts))
        }
      }
    )
  }

  /// The PIN attempts as stored: Android's `storedPinAttemptInfo`. A record with only a total left
  /// (a lockout the login countdown ended) is kept, so the next lockout after a relaunch is still
  /// the next step of the ladder.
  private func storedPinAttempts() throws -> PinAttemptRecord? {
    let values = try file.values()
    let failedAttempts = values[Key.pinFailedAttempts]?.integer ?? 0
    let lockoutEndElapsedMs = values[Key.pinLockoutEndElapsed]?.integer ?? 0
    let lockoutDurationMs = values[Key.pinLockoutDuration]?.integer ?? 0
    let bootId = values[Key.pinBootId]?.string ?? ""
    let totalFailedAttempts = values[Key.pinTotalFailedAttempts]?.integer ?? 0
    guard failedAttempts > 0 || lockoutDurationMs > 0 || totalFailedAttempts > 0 else { return nil }
    return PinAttemptRecord(
      failedAttempts: Int(clamping: failedAttempts),
      totalFailedAttempts: Int(clamping: totalFailedAttempts),
      lockoutEndElapsedMs: lockoutEndElapsedMs,
      lockoutDurationMs: lockoutDurationMs,
      bootId: bootId
    )
  }

  // MARK: Other values

  /// The string under `key`, or `defaultValue` when there is none.
  public func getString(_ key: String, defaultValue: String? = nil) throws -> String? {
    try file.value(key)?.string ?? defaultValue
  }

  public func saveString(_ key: String, _ value: String) throws {
    try put(key, .string(value))
  }

  /// Every string value whose key starts with `prefix`, by key: Android's
  /// `getStringsWithPrefix`, which filters the preferences' `all` map by `key.startsWith(prefix)`
  /// and `value is String`. A key starts with the prefix when its UTF-8 begins with the prefix's,
  /// as Kotlin compares code units, where Swift's `hasPrefix` takes canonically equivalent text
  /// for the same. A value that is a number or a flag is left out.
  /// Stores every value in one write of the item: all of them or none.
  public func saveStrings(_ strings: [String: String]) throws {
    try file.edit { values in
      for (key, value) in strings { values[key] = .string(value) }
    }
  }

  public func getStringsWithPrefix(_ prefix: String) throws -> [String: String] {
    let prefixBytes = Array(prefix.utf8)
    var found: [String: String] = [:]
    for (key, value) in try file.values() {
      guard let text = value.string, Array(key.utf8).starts(with: prefixBytes) else { continue }
      found[key] = text
    }
    return found
  }

  /// The number under `key`, or `defaultValue` when there is none.
  public func getLong(_ key: String, defaultValue: Int64) throws -> Int64 {
    try file.value(key)?.integer ?? defaultValue
  }

  /// Stores `value` under `key` before it returns, as Android's `commit()` does for the one
  /// caller, the directory rollback floor.
  public func saveLong(_ key: String, _ value: Int64) throws {
    try put(key, .integer(value))
  }

  /// Removes the value under `key`, if there is one.
  public func removeValue(forKey key: String) throws {
    try file.edit { $0[key] = nil }
  }

  private func put(_ key: String, _ value: PreferenceValue) throws {
    try file.edit { $0[key] = value }
  }
}

/// The current PIN attempt record and the streams that follow it: Android's
/// `MutableStateFlow<AttemptInfo?>`, which yields a value only when it differs from the one before.
private final class PinAttemptBroadcast: @unchecked Sendable {
  typealias Stream = AsyncThrowingStream<PinAttemptRecord?, any Error>

  private let lock = NSLock()
  // Guarded by `lock`: the current record, once loaded, and the open streams.
  private var current: PinAttemptRecord??
  private var observers: [UUID: Stream.Continuation] = [:]

  /// A stream that starts with the current record, read by `load` on the first use.
  func stream(load: () throws -> PinAttemptRecord?) -> Stream {
    let (stream, continuation) = Stream.makeStream(bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    do {
      try lock.withLock {
        continuation.yield(try loaded(load))
        observers[id] = continuation
      }
    } catch {
      continuation.finish(throwing: error)
      return stream
    }
    continuation.onTermination = { [weak self] _ in
      guard let self else { return }
      _ = self.lock.withLock { self.observers.removeValue(forKey: id) }
    }
    return stream
  }

  /// The current record, read by `load` on the first call.
  func current(load: () throws -> PinAttemptRecord?) throws -> PinAttemptRecord? {
    try lock.withLock { try loaded(load) }
  }

  /// Drops the current record and makes what `load` reads the current one, yielded when it differs
  /// from the one before. When `load` throws nothing is current, and the next read loads it.
  func reload(load: () throws -> PinAttemptRecord?) throws {
    try lock.withLock {
      let previous = current
      current = nil
      let record = try load()
      current = .some(record)
      if case .some(let before) = previous, before == record { return }
      for observer in observers.values {
        observer.yield(record)
      }
    }
  }

  /// Runs `store`, then makes `record` the current record and yields it when it differs from the
  /// one before, which `load` reads when nothing has been loaded yet.
  func update(
    to record: PinAttemptRecord,
    loading load: () throws -> PinAttemptRecord?,
    store: () throws -> Void
  ) throws {
    try lock.withLock {
      let previous = try loaded(load)
      try store()
      current = .some(record)
      guard previous != record else { return }
      for observer in observers.values {
        observer.yield(record)
      }
    }
  }

  /// The current record, read by `load` on the first call. Called with `lock` held.
  private func loaded(_ load: () throws -> PinAttemptRecord?) throws -> PinAttemptRecord? {
    if let current { return current }
    let record = try load()
    current = .some(record)
    return record
  }
}
