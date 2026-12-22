import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxSecurity

/// `UserRepository` over the encrypted preferences and the account table.
///
/// What the lock screen needs (the setup and biometrics flags) is read from and written to
/// `SecurePreferences` (Android's `UserPreferences`), each write stored before it returns. The
/// display name and avatar are in the encrypted database (`AccountStore`), so they can be read only
/// while the session's data keys are open. A read or a write either store refuses throws, never a
/// default that could read as safe (setup complete).
public final class UserRepositoryImpl: UserRepository {
  private let userPreferences: SecurePreferences
  private let accountStore: @Sendable () -> AccountStore
  private let openDatabase: @Sendable () async throws -> Void
  private let pinProtector: any PinProtector
  private let log: NyxLog

  /// The repository over `userPreferences` and the `accountStore` of the session's database, which
  /// `openDatabase` opens for the onboarding that saves the profile before the session starts. It
  /// commits the key vault of `pinProtector` once the setup is saved.
  public init(
    userPreferences: SecurePreferences,
    accountStore: @escaping @Sendable () -> AccountStore,
    openDatabase: @escaping @Sendable () async throws -> Void,
    pinProtector: any PinProtector,
    log: NyxLog = NyxLog(.keys)
  ) {
    self.userPreferences = userPreferences
    self.accountStore = accountStore
    self.openDatabase = openDatabase
    self.pinProtector = pinProtector
    self.log = log
  }

  /// The current user if setup is complete, else nil.
  ///
  /// - Throws: `NyxDatabaseError.closed` while the data keys are not open.
  public func getCurrentUser() async throws -> User? {
    guard try userPreferences.isSetupComplete() else { return nil }
    let store = accountStore()
    let account = try await store.get()
    return User(
      displayName: account?.displayName ?? "User",
      avatar: account?.avatar,
      biometricsEnabled: try userPreferences.getBiometricsEnabled(),
      hasPicture: try await store.hasAvatar(), pictureRev: account?.avatarRev ?? 0)
  }

  /// The profile the lock screen is drawn from: only what the Keychain holds, so the database
  /// stays closed.
  public func getLockScreenProfile() async throws -> LockScreenProfile? {
    guard try userPreferences.isSetupComplete() else { return nil }
    return LockScreenProfile(biometricsEnabled: try userPreferences.getBiometricsEnabled())
  }

  public func updateAvatar(_ avatarUrl: String) async throws {
    try await accountStore().setAvatar(avatarUrl)
  }

  /// Persists the onboarding profile. The setup-complete flag gates the unlock screen and is written
  /// last, so a write that fails part-way through, or the app stopping, leaves setup incomplete and
  /// the next launch routes back to onboarding instead of to a login screen with no PIN. No user id
  /// or account timestamp is written: the app identifies itself per conversation, by DID.
  ///
  /// The key vault is committed after the flag (`commitVault()`).
  ///
  /// The name and avatar go first, into the database that the keys of the PIN setup open. A cut-off
  /// before the flag leaves that database behind, which the next PIN setup deletes as a stray
  /// store (`KeyVault.create(pin:)`).
  ///
  /// - Throws: the first write's error, a `KeychainError` or the database's; the writes after it
  ///   are not made. `CancellationError` when the task is cancelled while the vault is committed.
  public func saveOnboardingProfile(
    displayName: String,
    avatar: String?,
    biometricsEnabled: Bool
  ) async throws {
    try await openDatabase()
    let account = accountStore()
    try await account.setDisplayName(displayName)
    if let avatar {
      try await account.setAvatar(avatar)
    }
    try userPreferences.saveBiometricsEnabled(biometricsEnabled)
    try userPreferences.markSetupComplete()
    try await commitVault()
  }

  /// Marks the key vault as belonging to a finished setup, after the flag: a cut-off between the
  /// two leaves a finished setup with an uncommitted vault, which the next launch commits
  /// (`GetStartDestinationUseCase`), and never a committed vault with an unfinished setup, which
  /// would lock onboarding out of PIN setup. A failure is logged and left for that next launch.
  private func commitVault() async throws {
    do {
      try await pinProtector.commit()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("The key vault was not committed: \(errorTypeName(error))")
    }
  }

  /// The setup-complete flag `saveOnboardingProfile` writes.
  public func isSetupComplete() async throws -> Bool {
    try userPreferences.isSetupComplete()
  }

  public func repairSetupFlag() async throws {
    try userPreferences.markSetupComplete()
  }

  /// Removes every value of the preferences: the PIN attempts, the flags, the app lock's timeout
  /// and the language. The profile in the database is not touched. Called at logout.
  public func clearUserData() async throws {
    try userPreferences.clearUserData()
  }
}
