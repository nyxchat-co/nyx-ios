import Foundation
import Testing

@testable import NyxSecurity

/// The stored PIN attempts as `SecurePreferences` loads them: ported from nyx-android's
/// `StoredPinAttemptInfoTest`, each case under its name there. Android tests its decode,
/// `storedPinAttemptInfo`, on its own, as `UserPreferences` builds its EncryptedSharedPreferences
/// itself; here each record is stored in a Keychain item and read back by a new
/// `SecurePreferences`, through the load the app runs at start (`getPinAttemptInfo()`'s first
/// value).
@Suite(.timeLimit(.minutes(1)))
struct StoredPinAttemptInfoTests {
  private let keychain = InMemoryKeychainStore()

  /// What a new `SecurePreferences` loads after `record` is stored.
  private func stored(_ record: PinAttemptRecord) async throws -> PinAttemptRecord? {
    try SecurePreferences(keychain: keychain).setPinAttemptInfo(record)
    var loaded = SecurePreferences(keychain: keychain).getPinAttemptInfo().makeAsyncIterator()
    return try #require(try await loaded.next())
  }

  @Test("keeps a record that holds only its total, so the ladder survives a relaunch")
  func keepsOnlyATotal() async throws {
    let record = PinAttemptRecord(totalFailedAttempts: 5, bootId: "boot-1")

    #expect(try await stored(record) == record)
  }

  @Test("keeps a record with failed attempts or a lockout")
  func keepsFailedAttemptsOrALockout() async throws {
    #expect(
      try await stored(PinAttemptRecord(failedAttempts: 2, totalFailedAttempts: 2))?.failedAttempts
        == 2)
    let locked = PinAttemptRecord(
      totalFailedAttempts: 5, lockoutEndElapsedMs: 99, lockoutDurationMs: 60_000, bootId: "boot-1")
    #expect(try await stored(locked) == locked)
  }

  @Test("keeps the whole record, the monotonic end and the boot it belongs to")
  func keepsEveryField() async throws {
    let record = PinAttemptRecord(
      failedAttempts: 1, totalFailedAttempts: 11, lockoutEndElapsedMs: 123_456_789,
      lockoutDurationMs: 300_000, bootId: "6E1F0F0C-2D3B-4B61-8D55-1B8E1F5A1E11")

    #expect(try await stored(record) == record)
  }

  @Test("reads nothing when no count is held")
  func readsNothingWithoutACount() async throws {
    #expect(try await stored(PinAttemptRecord(bootId: "boot-1")) == nil)
  }

  @Test("reads the current record at once, without a stream")
  func currentRecord() throws {
    let preferences = SecurePreferences(keychain: keychain)
    #expect(try preferences.currentPinAttemptInfo() == nil)

    let record = PinAttemptRecord(failedAttempts: 3, totalFailedAttempts: 3)
    try preferences.setPinAttemptInfo(record)

    #expect(try preferences.currentPinAttemptInfo() == record)
  }
}
