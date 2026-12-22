import Foundation
import LocalAuthentication
import NyxDomain
import NyxL10n
import UIKit

/// The biometric state of the device, in the codes of Android's `BiometricManager.canAuthenticate`
/// for `BIOMETRIC_WEAK`, which nyx-android's `BiometricsScreen` reads.
public enum BiometricAuthenticationStatus: String, Sendable, Hashable, CaseIterable {
  /// `BIOMETRIC_SUCCESS`: a sensor and at least one enrolled biometric.
  case success = "BIOMETRIC_SUCCESS"
  /// `BIOMETRIC_ERROR_NO_HARDWARE`: no biometric sensor.
  case noHardware = "BIOMETRIC_ERROR_NO_HARDWARE"
  /// `BIOMETRIC_ERROR_HW_UNAVAILABLE`: a sensor this app cannot use now.
  case hardwareUnavailable = "BIOMETRIC_ERROR_HW_UNAVAILABLE"
  /// `BIOMETRIC_ERROR_NONE_ENROLLED`: a sensor and nothing enrolled.
  case noneEnrolled = "BIOMETRIC_ERROR_NONE_ENROLLED"
  /// `BIOMETRIC_STATUS_UNKNOWN`: an answer the mapping does not know.
  case unknown = "BIOMETRIC_STATUS_UNKNOWN"
}

/// How a biometric prompt ended: the callbacks of Android's `BiometricPrompt`.
public enum BiometricPromptOutcome: Sendable, Hashable {
  /// `onAuthenticationSucceeded`.
  case succeeded
  /// `onAuthenticationFailed`: a biometric was presented and not recognised.
  case failed
  /// `onAuthenticationError` with `errString`; `isCancellation` marks the user cancelling or
  /// pressing the prompt's cancel button (`ERROR_USER_CANCELED`, `ERROR_NEGATIVE_BUTTON`), which
  /// the screen does not report.
  case error(message: String, isCancellation: Bool)
  /// The prompt could not start: Android's `authenticate` throwing.
  case startFailed
}

/// What the onboarding biometrics screen and the login screen ask the device: Android's
/// `BiometricManager`, `BiometricPrompt` and the settings intent, which both screens read in the
/// UI layer, behind a protocol so the tests can describe any device. It lives here, in the design
/// system both feature modules see, so the two screens share one copy.
public protocol BiometricsDevice: Sendable {
  /// The device's biometric state now.
  func canAuthenticate() -> BiometricAuthenticationStatus

  /// Shows the system's biometric prompt with `reason` and `cancelTitle` and returns how it ended.
  @MainActor
  func authenticate(reason: String, cancelTitle: String) async -> BiometricPromptOutcome

  /// Opens the system's settings for biometrics and returns whether they opened.
  @MainActor
  func openBiometricSettings() async -> Bool
}

/// `BiometricsDevice` over LocalAuthentication, a new `LAContext` per question so each answer is
/// the device's state at the time.
///
/// `canAuthenticate()` maps `canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)` onto
/// Android's codes by the table of NyxSecurity's `BiometricsRepositoryImpl`: a locked-out sensor
/// is `success`, as Android reports it; `biometryNotEnrolled`, and `passcodeNotSet` with a sensor,
/// are `noneEnrolled`; `passcodeNotSet` or `biometryNotAvailable` with no sensor are `noHardware`;
/// `biometryNotAvailable` with a sensor (Face ID refused to the app) is `hardwareUnavailable`.
///
/// The prompt shows no title of the app's own: iOS names the app itself, and shows `reason` under
/// Touch ID and on a Face ID retry. Its fallback button is hidden, so the prompt asks for a
/// biometric only, as Android's `BIOMETRIC_WEAK` prompt does. iOS has no public way to open the
/// Face ID or Touch ID enrollment, which Android's `ACTION_BIOMETRIC_ENROLL` opens, so
/// `openBiometricSettings()` opens the app's page in the Settings app.
///
/// A locked-out sensor reads as `success`, so the screen shows the prompt, and the prompt's own
/// check then fails with `biometryLockout`. Android's prompt reports its lockout through
/// `onAuthenticationError` with the system's text ("Too many attempts"), which the biometrics
/// screen shows as it is, so `authenticate` reports that refusal as the same error with the
/// system's text, not as a prompt that could not start (`startOutcome(for:)`).
public struct LocalAuthenticationBiometricsDevice: BiometricsDevice {
  private let makeContext: @Sendable () -> LAContext

  public init() {
    self.init(makeContext: { LAContext() })
  }

  /// A device whose questions go to the contexts `makeContext` makes: a test seam for a context
  /// that answers as a real device would.
  init(makeContext: @escaping @Sendable () -> LAContext) {
    self.makeContext = makeContext
  }

  public func canAuthenticate() -> BiometricAuthenticationStatus {
    let context = makeContext()
    var error: NSError?
    guard !context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    else { return .success }
    let code = error.flatMap { $0.domain == LAErrorDomain ? LAError.Code(rawValue: $0.code) : nil }
    return Self.status(for: code ?? .biometryNotAvailable, biometryType: context.biometryType)
  }

  @MainActor
  public func authenticate(reason: String, cancelTitle: String) async -> BiometricPromptOutcome {
    let context = makeContext()
    context.localizedCancelTitle = cancelTitle
    context.localizedFallbackTitle = ""
    var startError: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &startError)
    else { return Self.startOutcome(for: startError) }
    var userLeft = false
    OwnSystemUIPresence.shared.begin()
    defer { OwnSystemUIPresence.shared.end(userLeft: userLeft) }
    do {
      _ = try await context.evaluatePolicy(
        .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
      return .succeeded
    } catch let error as LAError {
      userLeft = error.code == .systemCancel || error.code == .appCancel
      return Self.outcome(for: error.code, message: error.localizedDescription)
    } catch {
      return .error(message: error.localizedDescription, isCancellation: false)
    }
  }

  @MainActor
  public func openBiometricSettings() async -> Bool {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return false }
    return await UIApplication.shared.open(url)
  }

  /// Android's code for the `LAError` `code` that `canEvaluatePolicy` reported, on a device whose
  /// sensor is `biometryType`.
  static func status(for code: LAError.Code, biometryType: LABiometryType)
    -> BiometricAuthenticationStatus
  {
    switch code {
    case .biometryLockout:
      return .success
    case .biometryNotEnrolled:
      return .noneEnrolled
    case .passcodeNotSet:
      return biometryType == .none ? .noHardware : .noneEnrolled
    case .biometryNotAvailable:
      return biometryType == .none ? .noHardware : .hardwareUnavailable
    default:
      return .unknown
    }
  }

  /// How a prompt that could not start because of `error` ended: a locked-out sensor ends it as
  /// Android's prompt ends on `ERROR_LOCKOUT`, an error with the system's text that the screen
  /// shows as it is; any other refusal is a prompt that could not start.
  static func startOutcome(for error: NSError?) -> BiometricPromptOutcome {
    if let error, error.domain == LAErrorDomain, error.code == LAError.Code.biometryLockout.rawValue
    {
      return outcome(for: .biometryLockout, message: error.localizedDescription)
    }
    return .startFailed
  }

  /// How a prompt that ended with `code` ended: a cancel by the user, the app or the system, or the
  /// fallback button, is a cancellation; a biometric that was not recognised is a failure.
  static func outcome(for code: LAError.Code, message: String) -> BiometricPromptOutcome {
    switch code {
    case .userCancel, .appCancel, .systemCancel, .userFallback:
      return .error(message: message, isCancellation: true)
    case .authenticationFailed:
      return .failed
    default:
      return .error(message: message, isCancellation: false)
    }
  }
}

/// The biometry the device has, by the name the user knows it by. Android's texts say "fingerprint
/// or face" because its prompt covers both; on iOS the text names the one sensor, and falls back to
/// the generic Android text when the device has none.
public enum DeviceBiometry: Sendable, Hashable, CaseIterable {
  case faceID
  case touchID
  case opticID

  public init?(_ type: LABiometryType) {
    switch type {
    case .faceID: self = .faceID
    case .touchID: self = .touchID
    case .opticID: self = .opticID
    default: return nil
    }
  }

  /// The brand name, which no locale translates.
  public var name: String {
    switch self {
    case .faceID: "Face ID"
    case .touchID: "Touch ID"
    case .opticID: "Optic ID"
    }
  }

  /// The device's biometry after `canEvaluatePolicy`, or nil when it has none.
  public static func current() -> DeviceBiometry? {
    let context = LAContext()
    var error: NSError?
    _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    return DeviceBiometry(context.biometryType)
  }

  /// `key` with the biometry's name filled in, or the generic `fallback` text when there is none.
  public static func text(
    _ biometry: DeviceBiometry?, named key: L10nKey, generic fallback: L10nKey
  )
    -> String
  {
    guard let biometry else { return L10n.string(fallback) }
    return L10n.string(key, biometry.name)
  }

  /// `text(_:named:generic:)` for the device's biometry now.
  public static func currentText(named key: L10nKey, generic fallback: L10nKey) -> String {
    text(current(), named: key, generic: fallback)
  }
}
