import NyxFoundation

/// The `AppConstants` the feature modules read, for the feature modules, which see NyxDomain but
/// not NyxFoundation (`featureDependencies` in `Package.swift`). Each is NyxFoundation's value
/// itself, never a copy; the PIN's length is `ValidationRules.pinLength`.
public enum FeatureConstants {
  /// The wrong PINs that start a lockout: `AppConstants.Security.maxPinAttempts`.
  public static let maxPinAttempts = AppConstants.Security.maxPinAttempts

  /// The tick of a countdown on screen, such as a PIN lockout's: `AppConstants.UI.countdownInterval`.
  public static let countdownInterval = AppConstants.UI.countdownInterval
  /// The wait before the login's one more biometric prompt:
  /// `AppConstants.UI.biometricSecondTryDelay`.
  public static let biometricSecondTryDelay = AppConstants.UI.biometricSecondTryDelay

  /// The longest the app lock's deadline timer waits before it reads the clock again:
  /// `AppConstants.Security.appLockDeadlineRecheck`.
  public static let appLockDeadlineRecheck = AppConstants.Security.appLockDeadlineRecheck
}
