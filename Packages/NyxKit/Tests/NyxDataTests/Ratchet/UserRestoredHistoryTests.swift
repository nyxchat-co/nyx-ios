import NyxSecurity
import Testing

@testable import NyxData

/// `UserRestoredHistory` over real `SecurePreferences` on an in-memory Keychain: the key and the
/// values of nyx-android's `UserRestoredHistory`.
@Suite
struct UserRestoredHistoryTests {
  private let keychain = PreferencesKeychain()

  private func history() -> UserRestoredHistory {
    UserRestoredHistory(preferences: securePreferences(keychain))
  }

  @Test("a device that never restored holds none")
  func noneBeforeARestore() throws {
    #expect(try history().get() == nil)
  }

  @Test("a stored time is read back by a repository of another process, under Android's key")
  func roundTrip() throws {
    try history().set(1_700_000_000_123)

    #expect(try history().get() == 1_700_000_000_123)
    #expect(keychain.values["restored_have_until"] == .integer(1_700_000_000_123))
  }

  @Test("zero is a time: an archive with no message, not a device that never restored")
  func zeroIsATime() throws {
    try history().set(0)

    #expect(try history().get() == 0)
  }

  @Test("clear forgets the time")
  func clearForgets() throws {
    try history().set(5)

    try history().clear()

    #expect(try history().get() == nil)
    #expect(keychain.values["restored_have_until"] == nil)
  }

  @Test("the time goes with the user's data, as a device wipe takes it")
  func clearUserDataTakesIt() throws {
    try history().set(5)

    try securePreferences(keychain).clearUserData()

    #expect(try history().get() == nil)
  }

  @Test("a time that cannot be read throws and is never none")
  func unreadableTimeThrows() throws {
    try history().set(5)
    keychain.refuseEverything(true)

    let repository = history()
    #expect(throws: (any Error).self) { try repository.get() }
  }

  @Test("a time that cannot be written throws, so a restore does not go on without it")
  func unwritableTimeThrows() throws {
    keychain.refuseEverything(true)

    let repository = history()
    #expect(throws: (any Error).self) { try repository.set(5) }
  }
}
