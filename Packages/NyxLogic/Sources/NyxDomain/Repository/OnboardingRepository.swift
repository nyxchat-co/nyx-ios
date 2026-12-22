/// The onboarding flow's data while it is set up, held here so nothing sensitive passes through
/// navigation arguments.
public protocol OnboardingRepository: Sendable {
  /// Holds the stored PIN record from `PinProtector`, never the PIN itself.
  func setPin(_ pin: String) async throws
  /// The PIN record held, if any.
  func getPin() async throws -> String?

  func setBiometricsEnabled(_ enabled: Bool) async throws
  func isBiometricsEnabled() async throws -> Bool

  func setDisplayName(_ displayName: String) async throws
  func getDisplayName() async throws -> String?
  func setAvatar(_ avatar: String) async throws
  func getAvatar() async throws -> String?
  func setUserInfo(displayName: String, avatar: String) async throws

  /// Clears every piece of onboarding data held.
  func clearAll() async throws
  func clearData() async throws
}
