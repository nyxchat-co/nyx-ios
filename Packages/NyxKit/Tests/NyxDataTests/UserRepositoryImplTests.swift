import NyxDomain
import NyxFoundation
import NyxSecurity
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `UserRepositoryImpl` over real `SecurePreferences` on an in-memory Keychain and a real
/// encrypted database for the account, ported from nyx-android's `UserRepositoryImplTest`, which
/// mocks `UserPreferences`: each write the mock verifies is a write of the item here, read back by
/// the keys it changed, except the display name and avatar, which are the account's. The reads and
/// the user mapping, which Android leaves untested, follow.
@Suite(.timeLimit(.minutes(1)))
struct UserRepositoryImplTests {
  private let keychain = PreferencesKeychain()
  private let userPreferences: SecurePreferences
  private let db: TestDatabase
  private let account: AccountStore
  private let pinProtector = FakePinProtector()
  private let logSink = RecordingLogSink()
  private let repository: UserRepositoryImpl

  init() throws {
    userPreferences = securePreferences(keychain)
    let db = try TestDatabase()
    self.db = db
    let account = db.account
    self.account = account
    let database = db.database
    repository = UserRepositoryImpl(
      userPreferences: userPreferences, accountStore: { account },
      openDatabase: { try await database.openForSession() }, pinProtector: pinProtector,
      log: NyxLog(.keys, sink: logSink, debugLevelsEnabled: true))
  }

  // MARK: Ported from UserRepositoryImplTest

  @Test("saveOnboardingProfile keeps the name and avatar in the account, the setup flag last")
  func writesTheProfileAndTwoPreferences() async throws {
    try await repository.saveOnboardingProfile(
      displayName: "John Doe",
      avatar: "avatar_url_123",
      biometricsEnabled: true
    )

    #expect(keychain.changedKeys == [["biometrics_enabled"], ["setup_completed"]])
    #expect(
      keychain.values == [
        "biometrics_enabled": .bool(true),
        "setup_completed": .bool(true),
      ])
    #expect(
      try await account.get()
        == AccountRecord(displayName: "John Doe", avatar: "avatar_url_123"))
  }

  @Test("saveOnboardingProfile commits the key vault only after the setup flag is written")
  func commitsAfterTheFlag() async throws {
    // Given - the commit records whether the flag was stored when it ran
    let timeline = Timeline()
    let keychain = keychain
    pinProtector.stub {
      $0.commit = {
        timeline.record(keychain.values["setup_completed"] == .bool(true) ? "flag first" : "commit")
      }
    }

    // When
    try await repository.saveOnboardingProfile(
      displayName: "John Doe", avatar: nil, biometricsEnabled: false)

    // Then
    #expect(timeline.events == ["flag first"])
    #expect(pinProtector.calls == [.commit])
  }

  @Test("saveOnboardingProfile succeeds when the vault cannot be committed, to be committed later")
  func vaultCommitFailureIsLogged() async throws {
    // Given
    pinProtector.stub { $0.commit = { throw TestFailure("disk") } }

    // When
    try await repository.saveOnboardingProfile(
      displayName: "John Doe", avatar: nil, biometricsEnabled: false)

    // Then - the flag is stored, and the log names the error's type only
    #expect(keychain.values["setup_completed"] == .bool(true))
    let warning = try #require(logSink.entries.last)
    #expect(warning.level == .warning)
    #expect(warning.message == "The key vault was not committed: TestFailure")
  }

  @Test("saveOnboardingProfile rethrows a cancelled commit, with the flag stored")
  func cancelledCommit() async {
    pinProtector.stub { $0.commit = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) {
      try await repository.saveOnboardingProfile(
        displayName: "John Doe", avatar: nil, biometricsEnabled: false)
    }
    #expect(keychain.values["setup_completed"] == .bool(true))
  }

  @Test("a failed preference write commits no vault")
  func failedWriteCommitsNothing() async {
    keychain.refuseWrites { $0.changedKeys.contains("biometrics_enabled") }

    _ = try? await repository.saveOnboardingProfile(
      displayName: "John Doe", avatar: nil, biometricsEnabled: false)

    #expect(pinProtector.calls.isEmpty)
  }

  @Test("saveOnboardingProfile opens the database for the profile, which is closed before the PIN")
  func opensTheDatabaseForTheProfile() async throws {
    await db.database.closeForLock()

    try await repository.saveOnboardingProfile(
      displayName: "John Doe", avatar: nil, biometricsEnabled: false)

    #expect(try await account.get() == AccountRecord(displayName: "John Doe"))
  }

  @Test("saveOnboardingProfile skips the avatar write when avatar is null")
  func skipsAvatarWhenNil() async throws {
    try await repository.saveOnboardingProfile(
      displayName: "Jane Smith",
      avatar: nil,
      biometricsEnabled: false
    )

    #expect(try await account.get() == AccountRecord(displayName: "Jane Smith"))
    #expect(keychain.values["biometrics_enabled"] == .bool(false))
  }

  @Test("failed preference write leaves setup incomplete and propagates the error")
  func failedPreferenceWriteLeavesSetupIncomplete() async throws {
    keychain.refuseWrites { $0.changedKeys.contains("biometrics_enabled") }

    let error = await #expect(throws: KeychainError.self) {
      try await repository.saveOnboardingProfile(
        displayName: "John Doe", avatar: nil, biometricsEnabled: true)
    }

    #expect(error == PreferencesKeychain.refusal)
    // The biometrics write was the one refused: the name before it is stored, nothing after it is.
    #expect(keychain.refusedWrites.map(\.changedKeys) == [["biometrics_enabled"]])
    #expect(keychain.changedKeys.isEmpty)
    #expect(try await account.get() == AccountRecord(displayName: "John Doe"))
    #expect(keychain.values["setup_completed"] == nil)
    #expect(try await !repository.isSetupComplete())
  }

  @Test("isSetupComplete returns true when the stored flag is set")
  func setupCompleteWhenFlagSet() async throws {
    try userPreferences.markSetupComplete()
    let readsBefore = keychain.reads

    #expect(try await repository.isSetupComplete())
    #expect(keychain.reads > readsBefore)
  }

  @Test("isSetupComplete returns false when the stored flag is clear")
  func setupIncompleteWhenFlagClear() async throws {
    let readsBefore = keychain.reads

    #expect(try await !repository.isSetupComplete())
    #expect(keychain.reads > readsBefore)
  }

  @Test("isSetupComplete performs no writes")
  func setupCheckWritesNothing() async throws {
    try userPreferences.markSetupComplete()
    let writesBefore = keychain.writes.count

    _ = try await repository.isSetupComplete()

    #expect(keychain.writes.count == writesBefore)
  }

  // MARK: The reads and the other writes

  @Test("isSetupComplete throws when the Keychain cannot be read, never a clear flag")
  func setupCheckThrowsOnUnreadableKeychain() async throws {
    keychain.refuseEverything(true)

    await #expect(throws: PreferencesKeychain.refusal) {
      try await repository.isSetupComplete()
    }
  }

  @Test("getCurrentUser is nil until setup is complete")
  func noCurrentUserBeforeSetup() async throws {
    try await account.setDisplayName("Ana")

    #expect(try await repository.getCurrentUser() == nil)
  }

  @Test("getCurrentUser maps the stored profile once setup is complete")
  func currentUserAfterSetup() async throws {
    try await repository.saveOnboardingProfile(
      displayName: "Ana", avatar: "avatar_1", biometricsEnabled: true)

    let user = try #require(try await repository.getCurrentUser())

    #expect(user == User(displayName: "Ana", avatar: "avatar_1", biometricsEnabled: true))
  }

  @Test("getCurrentUser throws when the Keychain cannot be read")
  func currentUserThrowsOnUnreadableKeychain() async throws {
    keychain.refuseEverything(true)

    await #expect(throws: PreferencesKeychain.refusal) {
      try await repository.getCurrentUser()
    }
  }

  @Test("updateAvatar stores its one value")
  func updateAvatar() async throws {
    try await repository.updateAvatar("avatar_3")

    #expect(keychain.changedKeys.isEmpty)
    #expect(try await account.get() == AccountRecord(avatar: "avatar_3"))
  }

  @Test("before the PIN the lock screen reads its profile and no account field is readable")
  func accountFieldsAreBehindTheKeys() async throws {
    try await repository.saveOnboardingProfile(
      displayName: "Ana", avatar: "avatar_1", biometricsEnabled: true)
    try await account.setMediatorDid("did:peer:2.Ez")
    await db.database.closeForLock()

    let profile = try await repository.getLockScreenProfile()
    #expect(profile == LockScreenProfile(biometricsEnabled: true))
    await #expect(throws: NyxDatabaseError.closed) { try await repository.getCurrentUser() }
    await #expect(throws: NyxDatabaseError.closed) { try await account.get() }
    let accountKeys: Set = ["display_name", "avatar", "my_did_for_mediator"]
    #expect(Set(keychain.values.keys).isDisjoint(with: accountKeys))

    try await db.database.openForSession()

    let user = try #require(try await repository.getCurrentUser())
    #expect(user.displayName == "Ana" && user.avatar == "avatar_1")
    #expect(try await account.get()?.mediatorDid == "did:peer:2.Ez")
  }

  @Test("the lock screen has no profile until setup is complete")
  func noLockScreenProfileBeforeSetup() async throws {
    try userPreferences.saveBiometricsEnabled(true)

    #expect(try await repository.getLockScreenProfile() == nil)
  }

  @Test("clearUserData removes every value")
  func clearUserDataRemovesEverything() async throws {
    try await repository.saveOnboardingProfile(
      displayName: "Ana", avatar: "avatar_1", biometricsEnabled: true)
    try userPreferences.saveLanguageCode("sr")

    try await repository.clearUserData()

    #expect(keychain.values.isEmpty)
    #expect(try await !repository.isSetupComplete())
    #expect(try await repository.getCurrentUser() == nil)
  }

  @Test("getCurrentUser names a user with no account row \"User\", with biometrics off")
  func currentUserDefaults() async throws {
    try userPreferences.markSetupComplete()

    #expect(
      try await repository.getCurrentUser()
        == User(displayName: "User", avatar: nil, biometricsEnabled: false))
  }
}
