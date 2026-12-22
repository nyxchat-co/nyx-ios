/// The app's user and their profile.
public protocol UserRepository: Sendable {
  /// The current user, if there is one. The display name and avatar sit behind the data keys, so
  /// this fails while they are not open.
  func getCurrentUser() async throws -> User?

  /// What the lock screen shows and decides on before the PIN: nil when setup is not complete.
  /// It reads only what the Keychain holds, so it works with the data keys closed.
  func getLockScreenProfile() async throws -> LockScreenProfile?

  func updateAvatar(_ avatarUrl: String) async throws

  /// Persists the profile collected during onboarding and marks setup complete.
  ///
  /// Writes these values, in this order: display name, avatar (only when `avatar` is not nil),
  /// biometrics preference, and finally the setup-complete flag. The flag goes last so an
  /// interrupted write leaves setup incomplete and the user back on onboarding. The name and avatar
  /// go into the encrypted database, which is opened for them; the rest go into the Keychain, which
  /// the lock screen reads. Nothing else is written. In particular there is no user id: identity in
  /// this app is the DID each conversation was set up with. The PIN is not stored here: the key
  /// vault holds its record.
  func saveOnboardingProfile(
    displayName: String,
    avatar: String?,
    biometricsEnabled: Bool
  ) async throws

  /// Whether onboarding has been completed on this device.
  func isSetupComplete() async throws -> Bool

  /// Writes the setup-complete flag again, for a device whose key vault a PIN has just opened
  /// while the flag was gone: the vault is committed only once a setup has finished, so the setup
  /// is finished whatever the preferences say. Nothing else is written.
  func repairSetupFlag() async throws

  /// Clears all user data.
  func clearUserData() async throws
}
