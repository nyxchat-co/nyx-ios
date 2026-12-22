/// One-shot things the Settings screen must do that the view model cannot do itself.
///
/// Events rather than flags on `SettingsUiState`: a flag stays set for the next screen that reads
/// the state, so a reused view model would navigate twice. `SettingsScreen` handles each one
/// (`SettingsEventRouter`).
public enum SettingsEvent: Sendable, Hashable {
  /// Open the change-PIN flow.
  case navigateToChangePin

  /// Open the read-only Terms viewer.
  case navigateToTerms

  /// Open the duress PIN screen, which asks for the PIN itself.
  case navigateToDuressPin

  /// Open the presence check screen, which asks for the PIN itself.
  case navigateToPresence

  /// Open the subscription screen.
  case navigateToSubscription

  /// Open the secret code screen, which asks for the PIN itself.
  case navigateToSecretCode

  /// Open Storage, what Nyx keeps on this phone and how to free it.
  case navigateToStorage

  /// Raise the system's biometric prompt. Only the screen can show it, so the view model asks and
  /// waits for the result to come back in.
  case requestBiometricAuthentication

  /// Send the user to the system's settings for biometrics.
  case openBiometricEnrollmentSettings

  /// The rename landed; the profile card announces it for accessibility.
  case displayNameSaved

  /// Send the user to the system's notification settings for Nyx, where notifications are
  /// allowed.
  case openNotificationSettings

  /// Send the user to the system's screen that lets Nyx show calls on the full screen: Android's
  /// API 34 setting, which iOS does not have.
  case openFullScreenIntentSettings
}
