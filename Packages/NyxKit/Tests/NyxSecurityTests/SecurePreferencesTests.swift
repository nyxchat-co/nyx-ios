import Foundation
import Security
import Testing

@testable import NyxSecurity

/// `SecurePreferences`, the port of nyx-android's `UserPreferences`: its keys, defaults and
/// methods over one Keychain item. nyx-android has no unit test of its own for the class, which
/// needs a device's Keystore there.
@Suite(.timeLimit(.minutes(1)))
struct SecurePreferencesTests {
  private let keychain = InMemoryKeychainStore()

  private var preferences: SecurePreferences { SecurePreferences(keychain: keychain) }

  @Test("answers Android's defaults before anything is stored")
  func defaults() throws {
    let preferences = preferences

    #expect(try !preferences.getBiometricsEnabled())
    #expect(try !preferences.isSetupComplete())
    #expect(try preferences.getLanguageCode() == nil)
    #expect(try preferences.getAppLockTimeoutMs(defaultValue: 60_000) == 60_000)
    #expect(try preferences.getString("voice_playback_speed") == nil)
    #expect(
      try preferences.getString("voice_playback_speed", defaultValue: "fallback") == "fallback")
    #expect(try preferences.getLong("directory_min_version", defaultValue: 0) == 0)
  }

  @Test("getStringsWithPrefix lists the string values under the prefix, keys by code units")
  func stringsWithPrefix() throws {
    let preferences = preferences
    try preferences.saveString("auto_download_rule_direct_image", "ALWAYS")
    try preferences.saveString("auto_download_rule_group_video", "NEVER")
    try preferences.saveString("other", "x")
    try preferences.saveLong("auto_download_rule_number", 7)
    // A key that starts with the prefix's letters followed by a combining mark is not under it
    try preferences.saveString("caf\u{E9}_a", "precomposed")
    try preferences.saveString("cafe\u{301}_b", "decomposed")

    let rules = try preferences.getStringsWithPrefix("auto_download_rule_")
    #expect(
      rules == [
        "auto_download_rule_direct_image": "ALWAYS", "auto_download_rule_group_video": "NEVER",
      ])
    #expect(try preferences.getStringsWithPrefix("zzz").isEmpty)
    let precomposed = try preferences.getStringsWithPrefix("caf\u{E9}")
    #expect(precomposed.values.sorted() == ["precomposed"])
  }

  @Test("stores each value and reads it back, in this instance and a new one")
  func roundTrip() throws {
    let preferences = preferences
    try preferences.saveBiometricsEnabled(true)
    try preferences.saveAppLockTimeoutMs(300_000)
    try preferences.markSetupComplete()
    try preferences.saveLanguageCode("sr")
    try preferences.saveString("voice_playback_speed", "1.5")
    try preferences.saveLong(SecurePreferences.keyDirectoryMinVersion, 42)

    for reader in [preferences, SecurePreferences(keychain: keychain)] {
      #expect(try reader.getBiometricsEnabled())
      #expect(try reader.getAppLockTimeoutMs(defaultValue: 60_000) == 300_000)
      #expect(try reader.isSetupComplete())
      #expect(try reader.getLanguageCode() == "sr")
      #expect(try reader.getString("voice_playback_speed") == "1.5")
      #expect(try reader.getLong(SecurePreferences.keyDirectoryMinVersion, defaultValue: 0) == 42)
    }
  }

  @Test("keeps every value in one Keychain item, a JSON object under Android's key names")
  func oneJSONItem() throws {
    let preferences = preferences
    try preferences.saveLanguageCode("sr")
    try preferences.saveBiometricsEnabled(true)
    try preferences.saveAppLockTimeoutMs(30_000)

    #expect(Array(keychain.items.keys) == ["user_prefs"])
    let item = try #require(keychain.items["user_prefs"])
    let json = try #require(try JSONSerialization.jsonObject(with: item) as? [String: Any])
    #expect(json["language_code"] as? String == "sr")
    #expect(json["biometrics_enabled"] as? Bool == true)
    #expect(json["app_lock_timeout_ms"] as? Int64 == 30_000)
    #expect(SecurePreferences.keychainService == "com.nyx.nyxchat.user_prefs")
  }

  @Test("tells a stored true from a stored 1 and from the text \"true\"")
  func valueTypesKeepApart() throws {
    let preferences = preferences
    try preferences.saveString("text", "true")
    try preferences.saveLong("number", 1)
    try preferences.saveBiometricsEnabled(true)

    let reader = SecurePreferences(keychain: keychain)
    #expect(try reader.getString("text") == "true")
    #expect(try reader.getLong("number", defaultValue: 0) == 1)
    #expect(try reader.getBiometricsEnabled())
    #expect(try reader.getString("number") == nil)
    #expect(try reader.getLong("text", defaultValue: -1) == -1)
  }

  @Test("a failed read throws, never a default that could read as safe")
  func failedReadThrows() {
    keychain.fail(with: errSecInteractionNotAllowed)
    let preferences = preferences

    #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) {
      try preferences.getBiometricsEnabled()
    }
    #expect(throws: KeychainError.self) { try preferences.isSetupComplete() }
    #expect(throws: KeychainError.self) {
      try preferences.getAppLockTimeoutMs(defaultValue: 60_000)
    }
  }

  @Test("an item that is not the preferences' JSON throws on read")
  func unreadableItemThrows() {
    keychain.seed(Data("not json".utf8), account: "user_prefs")

    #expect(throws: KeychainError(status: errSecDecode)) { try preferences.getBiometricsEnabled() }
  }

  @Test("answers from memory once read, so a locked device still gets the app lock timeout")
  func answersFromMemoryWhenLocked() throws {
    let preferences = preferences
    try preferences.saveAppLockTimeoutMs(15_000)
    keychain.fail(with: errSecInteractionNotAllowed)

    #expect(try preferences.getAppLockTimeoutMs(defaultValue: 60_000) == 15_000)
  }

  @Test("a failed write throws and changes nothing")
  func failedWriteChangesNothing() throws {
    let preferences = preferences
    try preferences.saveLanguageCode("de")
    keychain.fail(with: errSecInteractionNotAllowed)

    #expect(throws: KeychainError.self) { try preferences.saveLanguageCode("fr") }
    keychain.fail(with: nil)
    #expect(try preferences.getLanguageCode() == "de")
    #expect(try SecurePreferences(keychain: keychain).getLanguageCode() == "de")
  }

  @Test("clearing removes every value and the item")
  func clearUserData() throws {
    let preferences = preferences
    try preferences.saveLanguageCode("sr")
    try preferences.saveString("voice_playback_speed", "1.5")

    try preferences.clearUserData()

    #expect(keychain.items.isEmpty)
    #expect(try preferences.getLanguageCode() == nil)
    #expect(try preferences.getString("voice_playback_speed") == nil)
  }

  @Test("concurrent writes of different keys all land")
  func concurrentWrites() async throws {
    let preferences = preferences

    try await withThrowingTaskGroup(of: Void.self) { group in
      for index in 0..<20 {
        group.addTask { try preferences.saveLong("key\(index)", Int64(index)) }
      }
      try await group.waitForAll()
    }

    let reader = SecurePreferences(keychain: keychain)
    for index in 0..<20 {
      #expect(try reader.getLong("key\(index)", defaultValue: -1) == Int64(index))
    }
  }

  // MARK: Instances over one item

  @Test("a change on one instance keeps the PIN lockout another instance stored since")
  func changeKeepsOtherInstancesLockout() async throws {
    // Given - the settings instance has read the item before the PIN flow's lockout
    let settings = preferences
    let pinFlow = SecurePreferences(keychain: keychain)
    #expect(try settings.getLanguageCode() == nil)
    let lockout = PinAttemptRecord(
      failedAttempts: 5, totalFailedAttempts: 5, lockoutEndElapsedMs: 99, lockoutDurationMs: 60_000,
      bootId: "boot-1")

    // When
    try pinFlow.setPinAttemptInfo(lockout)
    try settings.saveLanguageCode("de")

    // Then
    var attempts = SecurePreferences(keychain: keychain).getPinAttemptInfo().makeAsyncIterator()
    #expect(try await attempts.next() == lockout)
    var settingsAttempts = settings.getPinAttemptInfo().makeAsyncIterator()
    #expect(try await settingsAttempts.next() == lockout)
    #expect(try pinFlow.getLanguageCode() == "de")
  }

  @Test("a clear on one instance is not undone by a change on another")
  func clearHoldsAcrossInstances() throws {
    let session = preferences
    let logout = SecurePreferences(keychain: keychain)
    try session.saveLanguageCode("sr")
    try session.saveString("voice_playback_speed", "1.5")

    try logout.clearUserData()
    try session.saveAppLockTimeoutMs(30_000)

    #expect(try session.getLanguageCode() == nil)
    #expect(try session.getString("voice_playback_speed") == nil)
    let item = try #require(keychain.items["user_prefs"])
    let json = try #require(try JSONSerialization.jsonObject(with: item) as? [String: Any])
    #expect(Array(json.keys) == ["app_lock_timeout_ms"])
  }

  @Test("a read sees what another instance stored after this one first read")
  func readSeesOtherInstancesWrite() throws {
    let reader = preferences
    #expect(try reader.getLanguageCode() == nil)

    try SecurePreferences(keychain: keychain).saveLanguageCode("sr")

    #expect(try reader.getLanguageCode() == "sr")
  }

  @Test("concurrent writes from two instances all land")
  func concurrentWritesAcrossInstances() async throws {
    let first = preferences
    let second = SecurePreferences(keychain: keychain)

    try await withThrowingTaskGroup(of: Void.self) { group in
      for index in 0..<20 {
        let writer = index.isMultiple(of: 2) ? first : second
        group.addTask { try writer.saveLong("key\(index)", Int64(index)) }
      }
      try await group.waitForAll()
    }

    for index in 0..<20 {
      #expect(try first.getLong("key\(index)", defaultValue: -1) == Int64(index))
    }
  }

  // MARK: PIN attempts

  @Test("starts the PIN attempts with nil when no PIN was wrong and no lockout set")
  func attemptsStartNil() async throws {
    var iterator = preferences.getPinAttemptInfo().makeAsyncIterator()

    let first = try await iterator.next()
    #expect(first == .some(nil))
  }

  @Test("loads stored attempts as Android does: present when failed, lockout end or total > 0")
  func attemptsLoad() async throws {
    let writer = preferences
    try writer.setPinAttemptInfo(
      PinAttemptRecord(lockoutEndElapsedMs: 99, lockoutDurationMs: 60_000))
    let lockedOut = SecurePreferences(keychain: keychain)
    var iterator = lockedOut.getPinAttemptInfo().makeAsyncIterator()
    #expect(
      try await iterator.next()
        == PinAttemptRecord(lockoutEndElapsedMs: 99, lockoutDurationMs: 60_000))

    // A lockout the countdown ended leaves only the total, which picks the next lockout
    try writer.setPinAttemptInfo(PinAttemptRecord(totalFailedAttempts: 5, bootId: "boot-1"))
    var ended = SecurePreferences(keychain: keychain).getPinAttemptInfo().makeAsyncIterator()
    #expect(
      try await ended.next() == PinAttemptRecord(totalFailedAttempts: 5, bootId: "boot-1"))

    try writer.setPinAttemptInfo(PinAttemptRecord(bootId: "boot-1"))
    var cleared = SecurePreferences(keychain: keychain).getPinAttemptInfo().makeAsyncIterator()
    #expect(try await cleared.next() == .some(nil))
  }

  @Test("stores the attempts under their own keys, the lockout on the monotonic clock")
  func attemptsKeys() throws {
    try preferences.setPinAttemptInfo(
      PinAttemptRecord(
        failedAttempts: 2, totalFailedAttempts: 7, lockoutEndElapsedMs: 20,
        lockoutDurationMs: 60_000, bootId: "boot-1"))

    let item = try #require(keychain.items["user_prefs"])
    let json = try #require(try JSONSerialization.jsonObject(with: item) as? [String: Any])
    #expect(json["pin_failed_attempts"] as? Int == 2)
    #expect(json["pin_lockout_end_elapsed"] as? Int == 20)
    #expect(json["pin_lockout_duration"] as? Int == 60_000)
    #expect(json["pin_boot_id"] as? String == "boot-1")
    #expect(json["pin_total_failed_attempts"] as? Int == 7)
    // No wall-clock time of an attempt is kept
    #expect(json["pin_last_attempt"] == nil)
    #expect(json["pin_lockout_end"] == nil)
  }

  @Test("yields each new record to every stream, and not one equal to the current record")
  func attemptsStreamIsHot() async throws {
    let preferences = preferences
    var first = preferences.getPinAttemptInfo().makeAsyncIterator()
    var second = preferences.getPinAttemptInfo().makeAsyncIterator()
    #expect(try await first.next() == .some(nil))
    #expect(try await second.next() == .some(nil))

    let one = PinAttemptRecord(failedAttempts: 1, totalFailedAttempts: 1)
    let two = PinAttemptRecord(failedAttempts: 2, totalFailedAttempts: 2)
    try preferences.setPinAttemptInfo(one)
    try preferences.setPinAttemptInfo(one)
    #expect(try await first.next() == one)
    try preferences.setPinAttemptInfo(two)

    #expect(try await first.next() == two)
    #expect(try await second.next() == two)
  }

  @Test("a later stream starts with the latest record")
  func attemptsLaterStream() async throws {
    let preferences = preferences
    let record = PinAttemptRecord(failedAttempts: 3, totalFailedAttempts: 3)
    try preferences.setPinAttemptInfo(record)

    var iterator = preferences.getPinAttemptInfo().makeAsyncIterator()

    #expect(try await iterator.next() == record)
  }

  @Test("a failed write of the attempts throws and yields nothing")
  func attemptsFailedWrite() async throws {
    let preferences = preferences
    var iterator = preferences.getPinAttemptInfo().makeAsyncIterator()
    #expect(try await iterator.next() == .some(nil))

    keychain.fail(with: errSecInteractionNotAllowed)
    #expect(throws: KeychainError.self) {
      try preferences.setPinAttemptInfo(PinAttemptRecord(failedAttempts: 1))
    }
    keychain.fail(with: nil)
    let stored = PinAttemptRecord(failedAttempts: 4)
    try preferences.setPinAttemptInfo(stored)

    #expect(try await iterator.next() == stored)
  }

  @Test("a stream whose first read fails ends with the error")
  func attemptsFailedRead() async {
    keychain.fail(with: errSecInteractionNotAllowed)
    var iterator = preferences.getPinAttemptInfo().makeAsyncIterator()

    await #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) {
      _ = try await iterator.next()
    }
  }

  @Test("clearing keeps the stream's latest record, as Android's StateFlow keeps its value")
  func clearKeepsStreamValue() async throws {
    let preferences = preferences
    let record = PinAttemptRecord(failedAttempts: 1)
    try preferences.setPinAttemptInfo(record)

    try preferences.clearUserData()

    var iterator = preferences.getPinAttemptInfo().makeAsyncIterator()
    #expect(try await iterator.next() == record)
  }
}
