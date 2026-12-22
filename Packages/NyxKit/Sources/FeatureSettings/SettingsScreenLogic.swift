import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// When the Settings tab is back on screen.
///
/// The tab resumes as it appears, and when the app comes back to the front from the background
/// while the tab is on screen, as after a trip to the system's settings. A scene that is only
/// inactive and active again, as around a Face ID prompt or Control Center, does not resume it:
/// the read would race the write of the biometric switch the prompt has just allowed.
struct SettingsResumeTracker: Hashable {
  private(set) var isOnScreen = false
  private(set) var wentToBackground = false

  /// The tab appeared, so it resumes: always true.
  mutating func appeared() -> Bool {
    isOnScreen = true
    wentToBackground = false
    return true
  }

  /// The tab left the screen.
  mutating func disappeared() {
    isOnScreen = false
  }

  /// The scene's phase changed to `phase`: whether the tab resumes.
  mutating func scenePhaseChanged(to phase: ScenePhase) -> Bool {
    switch phase {
    case .background:
      wentToBackground = true
      return false
    case .active:
      defer { wentToBackground = false }
      return wentToBackground && isOnScreen
    default:
      return false
    }
  }
}

/// How a biometric prompt raised from Settings ended, for the view model: Android's
/// `BiometricPrompt.AuthenticationCallback` as `rememberSettingsBiometricPrompt` reads it.
enum SettingsPromptResult: Hashable {
  /// `onBiometricAuthenticationSucceeded()`.
  case succeeded
  /// `onBiometricAuthenticationCancelled()`: backing out is not a failure.
  case cancelled
  /// `onBiometricAuthenticationFailed()`.
  case failed

  /// The prompt's end: success; a cancel by the user or the prompt's cancel button
  /// (`ERROR_USER_CANCELED`, `ERROR_NEGATIVE_BUTTON`) is a cancellation; a biometric not recognised,
  /// any other error, and a prompt that could not start, as Android's screen reports a missing
  /// prompt, are failures.
  init(_ outcome: BiometricPromptOutcome) {
    switch outcome {
    case .succeeded: self = .succeeded
    case .error(_, isCancellation: true): self = .cancelled
    case .failed, .error, .startFailed: self = .failed
    }
  }
}

/// What the Settings screen does with each `SettingsEvent`: the `events.collect` of Android's
/// `SettingsScreen`.
///
/// iOS has no public way to open its notification settings for one app other than
/// `UIApplication.openNotificationSettingsURLString`, the app's notification page in the Settings
/// app, which takes the place of Android's `ACTION_APP_NOTIFICATION_SETTINGS`; where that does not
/// open, the app's own page (`openSettingsURLString`) is tried, as Android falls back to the app's
/// details screen. iOS has no full-screen intent setting, so that event opens the app's page, the
/// fallback Android takes where the setting is missing. A screen that did not open is reported
/// to the view model, which says so on the row.
@MainActor
struct SettingsEventRouter {
  let device: any BiometricsDevice
  let openURL: @MainActor (URL) async -> Bool
  let onChangePin: () -> Void
  let onDuressPin: () -> Void
  var onPresence: () -> Void = {}
  var onSubscription: () -> Void = {}
  let onSecretCode: () -> Void
  let onStorage: () -> Void
  let onTerms: () -> Void
  var onNameSaved: @MainActor () -> Void = {}

  /// The settings pages a notification row tries, in order.
  static var notificationSettingsURLs: [String] {
    [UIApplication.openNotificationSettingsURLString, UIApplication.openSettingsURLString]
  }

  /// The settings pages the full-screen call row tries, in order.
  static var fullScreenIntentSettingsURLs: [String] {
    [UIApplication.openSettingsURLString]
  }

  func handle(_ event: SettingsEvent, viewModel: SettingsViewModel) async {
    switch event {
    case .navigateToChangePin:
      onChangePin()
    case .navigateToDuressPin:
      onDuressPin()
    case .navigateToPresence:
      onPresence()
    case .navigateToSubscription:
      onSubscription()
    case .navigateToSecretCode:
      onSecretCode()
    case .navigateToStorage:
      onStorage()
    case .navigateToTerms:
      onTerms()
    case .requestBiometricAuthentication:
      let outcome = await device.authenticate(
        reason: DeviceBiometry.currentText(
          named: .biometricsPromptReasonDevice, generic: .biometricsPromptSubtitle),
        cancelTitle: L10n.string(.biometricsPromptCancel)
      )
      switch SettingsPromptResult(outcome) {
      case .succeeded: viewModel.onBiometricAuthenticationSucceeded()
      case .cancelled: viewModel.onBiometricAuthenticationCancelled()
      case .failed: viewModel.onBiometricAuthenticationFailed()
      }
    case .openBiometricEnrollmentSettings:
      if !(await device.openBiometricSettings()) {
        viewModel.onBiometricEnrollmentLaunchFailed()
      }
    case .displayNameSaved:
      onNameSaved()
    case .openNotificationSettings:
      if !(await openFirst(of: Self.notificationSettingsURLs)) {
        viewModel.onSystemSettingsLaunchFailed()
      }
    case .openFullScreenIntentSettings:
      if !(await openFirst(of: Self.fullScreenIntentSettingsURLs)) {
        viewModel.onSystemSettingsLaunchFailed()
      }
    }
  }

  /// Opens the first of `urls` that opens, and returns whether one did.
  private func openFirst(of urls: [String]) async -> Bool {
    for text in urls {
      if let url = URL(string: text), await openURL(url) { return true }
    }
    return false
  }
}

/// The version row's value: Android's `BuildConfig.VERSION_NAME` and `VERSION_CODE`, which are the
/// bundle's `CFBundleShortVersionString` and `CFBundleVersion` on iOS.
enum SettingsAppVersion {
  /// "`name` (`code`)" from `info`, a bundle's Info.plist; an absent version reads as empty text,
  /// and a build number that is not a whole number as 0, since the string takes an integer.
  static func text(info: [String: Any]?) -> String {
    let name = info?["CFBundleShortVersionString"] as? String ?? ""
    let code = (info?["CFBundleVersion"] as? String).flatMap { Int64($0) } ?? 0
    return L10n.string(.settingsAboutVersionValue, name, code)
  }

  /// The app's version.
  static var current: String { text(info: Bundle.main.infoDictionary) }
}

/// Which of the three render paths the state takes: Android's `when` in `SettingsScreen`.
enum SettingsRenderPath: Hashable {
  case loading
  case error
  case content

  init(_ state: SettingsUiState) {
    if state.isLoading {
      self = .loading
    } else if state.loadFailed {
      self = .error
    } else {
      self = .content
    }
  }
}

enum SettingsSecurityRow: Hashable {
  case noScreenLock
  case changePin
  case duressPin
  case presence
  case secretCode
  case biometric
  case lockAfter

  /// The rows `state` shows, in order: the passcode warning first while the phone has none, and
  /// the biometric switch only on a device with the hardware.
  static func rows(for state: SettingsUiState) -> [SettingsSecurityRow] {
    var rows: [SettingsSecurityRow] = state.hasSecureLockScreen ? [] : [.noScreenLock]
    rows.append(.changePin)
    rows.append(.duressPin)
    rows.append(.presence)
    rows.append(.secretCode)
    if state.showBiometricRow { rows.append(.biometric) }
    rows.append(.lockAfter)
    return rows
  }
}

/// A row of the "Backup and transfer" section, in order: what it says and what it opens: a screen,
/// or for the reminder, the sheet that picks its interval.
enum SettingsBackupRow: Hashable, CaseIterable {
  case createBackup
  case transfer
  case linkedDevices
  case reminder

  var labelKey: L10nKey {
    switch self {
    case .createBackup: .backupSettingsCreate
    case .transfer: .backupSettingsTransfer
    case .linkedDevices: .linkedDevicesSettingsRow
    case .reminder: .backupReminderLabel
    }
  }

  var descriptionKey: L10nKey {
    switch self {
    case .createBackup: .backupSettingsCreateDescription
    case .transfer: .backupSettingsTransferDescription
    case .linkedDevices: .linkedDevicesSettingsDescription
    case .reminder: .backupReminderDescription
    }
  }
}

/// A row of the Privacy section (`docs/protocols/push.md`, "Registration").
enum SettingsPrivacyRow: Hashable {
  case privacyLevel
  case linkPreviews
  case newChatTimer
  case incognitoKeyboard
  case screenSecurity
  case allowNotifications
  case allowFullScreen

  /// The rows `state` shows, in order: the last two appear only when the system stops a
  /// notification or a full-screen call.
  static func rows(for state: SettingsUiState) -> [SettingsPrivacyRow] {
    var rows: [SettingsPrivacyRow] = [
      .privacyLevel, .linkPreviews, .newChatTimer, .incognitoKeyboard, .screenSecurity,
    ]
    if !state.notificationsEnabled { rows.append(.allowNotifications) }
    if state.showFullScreenIntentOffer { rows.append(.allowFullScreen) }
    return rows
  }
}

/// The texts the rows show for a state: the branches of Android's section composables.
enum SettingsCopy {
  /// The biometric switch's supporting text: the failed settings launch first, then the failed
  /// prompt or write, then the description.
  static func biometricSupportingText(_ state: SettingsUiState) -> String {
    if state.enrollmentLaunchFailed { return L10n.string(.errorUnableToOpenSettings) }
    if state.biometricError { return L10n.string(.settingsSecurityBiometricError) }
    return DeviceBiometry.currentText(
      named: .settingsSecurityBiometricDescriptionDevice,
      generic: .settingsSecurityBiometricDescription)
  }

  /// The privacy level row's second line; at the maximum level, which has no push, it also says
  /// when messages arrive.
  static func privacyLevelSupportingText(_ state: SettingsUiState) -> String {
    let description = L10n.string(.privacyLevelRowDescription)
    guard state.privacyLevel == .maximum else { return description }
    return description + "\n" + L10n.string(.settingsPrivacyMaximumArrival)
  }

  static func biometricStateDescription(_ state: SettingsUiState) -> String {
    state.isBiometricEnabled
      ? L10n.string(.settingsSecurityBiometricStateOn)
      : L10n.string(.settingsSecurityBiometricStateOff)
  }

  /// The presence row's second line: what it does while it is off, and after how long while it
  /// is on.
  static func presenceSupportingText(_ state: SettingsUiState) -> String {
    guard let interval = state.presenceInterval else {
      return L10n.string(.settingsSecurityPresenceOff)
    }
    return L10n.string(.settingsSecurityPresenceOn, interval.label)
  }

  static func lockAfterSupportingText(_ state: SettingsUiState) -> String {
    state.lockTimeoutError
      ? L10n.string(.settingsLockTimeoutError)
      : L10n.string(.settingsSecurityLockAfterDescription)
  }

  static func incognitoKeyboardStateDescription(_ state: SettingsUiState) -> String {
    state.isIncognitoKeyboardEnabled
      ? L10n.string(.settingsPrivacyIncognitoKeyboardStateOn)
      : L10n.string(.settingsPrivacyIncognitoKeyboardStateOff)
  }

  static func screenSecurityStateDescription(_ state: SettingsUiState) -> String {
    state.isScreenSecurityEnabled
      ? L10n.string(.settingsPrivacyScreenSecurityStateOn)
      : L10n.string(.settingsPrivacyScreenSecurityStateOff)
  }

  static func linkPreviewStateDescription(_ state: SettingsUiState) -> String {
    state.isLinkPreviewEnabled
      ? L10n.string(.settingsPrivacyLinkPreviewsStateOn)
      : L10n.string(.settingsPrivacyLinkPreviewsStateOff)
  }

  static func allowNotificationsSupportingText(_ state: SettingsUiState) -> String {
    state.systemSettingsLaunchFailed
      ? L10n.string(.errorUnableToOpenSettings)
      : L10n.string(.settingsPrivacyAllowNotificationsDescription)
  }

  static func allowFullScreenSupportingText(_ state: SettingsUiState) -> String {
    state.systemSettingsLaunchFailed
      ? L10n.string(.errorUnableToOpenSettings)
      : L10n.string(.settingsPrivacyAllowFullScreenDescription)
  }

  /// The message of a rejected rename.
  static func message(for error: DisplayNameError) -> String {
    switch error {
    case .empty: L10n.string(.settingsProfileErrorEmpty)
    case .tooLong: L10n.string(.settingsProfileErrorTooLong)
    case .saveFailed: L10n.string(.settingsProfileErrorFailed)
    }
  }
}
