import NyxDesignSystem
import NyxL10n
import Observation

/// The state nyx-android's `BiometricsScreen` keeps itself, apart from its view model: the
/// device's biometric state, the prompt's outcome and the settings modal.
///
/// The prompt's outcome, the "go to settings" modal and the error line come from here; storing
/// the choice is `BiometricsViewModel`'s.
///
/// Android reads the device in the screen's first composition (`remember`). Here the model reads
/// nothing as it is made, only when the screen appears (`onAppear()`): SwiftUI runs the screen's
/// initializer, which builds this model, on every evaluation of its parent and keeps only the
/// first `@State` value, so each discarded model would otherwise ask `LAContext` too.
@MainActor
@Observable
final class BiometricsScreenModel {
  /// Set while the prompt is up; nothing on screen shows it, as on Android.
  private(set) var loading = false
  /// The error line under the sensor card.
  private(set) var errorMessage: String?
  /// Whether the "set biometrics up in your device settings" modal shows.
  var showSettingsModal = false
  /// The device's biometric state, read as the screen appears and again each time it comes back;
  /// `unknown` until the screen first appears.
  private(set) var biometricStatus = BiometricAuthenticationStatus.unknown

  private let device: any BiometricsDevice

  /// A model over `device`, which it does not read until `onAppear()`.
  init(device: any BiometricsDevice) {
    self.device = device
  }

  /// Whether a biometric is enrolled, so the prompt can show; otherwise the button leads to the
  /// settings.
  var isEnrolled: Bool { biometricStatus == .success }

  /// Whether the device has no biometric sensor, so the screen is skipped.
  var hasNoHardware: Bool { biometricStatus == .noHardware }

  /// The screen has appeared: reads the device's biometric state.
  func onAppear() {
    refreshStatus()
  }

  /// Reads the device's state again, as the screen does each time it resumes (back from the
  /// settings, say).
  func refreshStatus() {
    biometricStatus = device.canAuthenticate()
  }

  /// "Allow" or "Go to Settings": shows the prompt when a biometric is enrolled, the settings
  /// modal otherwise. `onAuthenticated` runs once the prompt accepts a biometric.
  func handleBiometricsDialog(onAuthenticated: () -> Void) async {
    loading = true
    errorMessage = nil

    guard isEnrolled else {
      // The modal first, then the settings.
      loading = false
      showSettingsModal = true
      return
    }

    let outcome = await device.authenticate(
      reason: DeviceBiometry.currentText(
        named: .biometricsPromptReasonDevice, generic: .biometricsPromptSubtitle),
      cancelTitle: L10n.string(.biometricsPromptCancel)
    )
    loading = false
    switch outcome {
    case .succeeded:
      errorMessage = nil
      onAuthenticated()
    case .failed:
      errorMessage = L10n.string(.biometricErrorAuthenticationFailed)
    case .error(_, let isCancellation):
      // A cancel is the user's choice, not an error to show. The system's own text follows the
      // phone's language, not the one picked in Nyx.
      if !isCancellation { errorMessage = L10n.string(.biometricErrorAuthenticationFailed) }
    case .startFailed:
      errorMessage = L10n.string(.biometricErrorStartFailed)
    }
  }

  /// The modal's "Go to Settings": closes the modal and opens the device's settings.
  func onSettingsModalConfirmed() async {
    showSettingsModal = false
    await openDeviceSettings()
  }

  /// The modal's "Cancel", or a dismissal.
  func onSettingsModalDismissed() {
    showSettingsModal = false
  }

  /// Opens the device's settings, or says it could not.
  func openDeviceSettings() async {
    if !(await device.openBiometricSettings()) {
      errorMessage = L10n.string(.errorUnableToOpenSettings)
    }
  }
}
