/// What the app knows of the user before the PIN opens the data keys: the one fact the login
/// screen draws on. The name and avatar are behind the keys and never reach the lock screen.
public struct LockScreenProfile: Sendable, Hashable {
  /// Whether biometric authentication is enabled.
  public var biometricsEnabled: Bool

  public init(biometricsEnabled: Bool) {
    self.biometricsEnabled = biometricsEnabled
  }
}
