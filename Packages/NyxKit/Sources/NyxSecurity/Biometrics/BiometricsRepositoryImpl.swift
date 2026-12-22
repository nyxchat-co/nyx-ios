import Foundation
import LocalAuthentication
import NyxDomain
import UIKit

/// The biometric state of the device, in the codes of Android's `BiometricManager.canAuthenticate`,
/// which nyx-android's `BiometricsRepositoryImpl` reads.
enum BiometricStatus: Sendable, Hashable, CaseIterable {
  /// `BIOMETRIC_SUCCESS`: a sensor and at least one enrolled biometric.
  case success
  /// `BIOMETRIC_ERROR_NO_HARDWARE`: no biometric sensor.
  case noHardware
  /// `BIOMETRIC_ERROR_HW_UNAVAILABLE`: a sensor this app cannot use now.
  case hardwareUnavailable
  /// `BIOMETRIC_ERROR_NONE_ENROLLED`: a sensor and nothing enrolled.
  case noneEnrolled
  /// `BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED`, which iOS never reports.
  case securityUpdateRequired
  /// `BIOMETRIC_ERROR_UNSUPPORTED`, which iOS never reports.
  case unsupported
  /// `BIOMETRIC_STATUS_UNKNOWN`: an answer the mapping does not know.
  case unknown
}

/// What `LAContext.canEvaluatePolicy(_:error:)` answers for biometrics, behind a protocol so the
/// tests can describe any device.
protocol BiometricPolicyEvaluating: Sendable {
  /// Whether a new context can evaluate `deviceOwnerAuthenticationWithBiometrics`: nil when it
  /// can, otherwise the `LAError` code it reports, with the biometry type the context reports
  /// either way.
  func evaluateBiometricPolicy() -> (error: LAError.Code?, biometryType: LABiometryType)
}

/// `BiometricPolicyEvaluating` over a new `LAContext` per call, so each answer is the device's
/// state at the time.
struct LocalAuthenticationPolicy: BiometricPolicyEvaluating {
  func evaluateBiometricPolicy() -> (error: LAError.Code?, biometryType: LABiometryType) {
    let context = LAContext()
    var error: NSError?
    let canEvaluate = context.canEvaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics, error: &error)
    guard !canEvaluate else { return (nil, context.biometryType) }
    let code = error.flatMap { $0.domain == LAErrorDomain ? LAError.Code(rawValue: $0.code) : nil }
    return (code ?? .biometryNotAvailable, context.biometryType)
  }
}

/// `BiometricsRepository` over LocalAuthentication: the port of nyx-android's
/// `data/repository/BiometricsRepositoryImpl.kt`, which reads `BiometricManager` for
/// `BIOMETRIC_WEAK`.
///
/// Every answer comes from `LAContext.canEvaluatePolicy` for
/// `deviceOwnerAuthenticationWithBiometrics`, mapped onto Android's codes (`BiometricStatus`):
///
/// | `LAContext` | Android |
/// |---|---|
/// | can evaluate | `BIOMETRIC_SUCCESS` |
/// | `biometryLockout` | `BIOMETRIC_SUCCESS`, as Android reports a locked-out sensor |
/// | `biometryNotEnrolled` | `BIOMETRIC_ERROR_NONE_ENROLLED` |
/// | `passcodeNotSet` with a sensor | `BIOMETRIC_ERROR_NONE_ENROLLED`, as Android reports no device credential |
/// | `passcodeNotSet` or `biometryNotAvailable` without a sensor (`biometryType` `.none`) | `BIOMETRIC_ERROR_NO_HARDWARE` |
/// | `biometryNotAvailable` with a sensor (the user refused Face ID to the app) | `BIOMETRIC_ERROR_HW_UNAVAILABLE` |
/// | any other code | `BIOMETRIC_STATUS_UNKNOWN` |
///
/// Biometrics are a convenience over the PIN here, as on Android: nothing here authenticates, opens
/// the `KeyGate` or touches a key. The login screen's biometric prompt leads to the same login
/// success a PIN does, which is what opens the gate.
public final class BiometricsRepositoryImpl: BiometricsRepository {
  private let policy: any BiometricPolicyEvaluating
  private let openSettings: @Sendable () async -> Bool

  /// The repository over this device, which opens the app's page in the Settings app for
  /// enrollment.
  public convenience init() {
    self.init(
      policy: LocalAuthenticationPolicy(),
      openSettings: { @MainActor in
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return false }
        return await UIApplication.shared.open(url)
      }
    )
  }

  /// The repository over `policy`, opening the Settings app with `openSettings`, for tests.
  init(policy: any BiometricPolicyEvaluating, openSettings: @escaping @Sendable () async -> Bool) {
    self.policy = policy
    self.openSettings = openSettings
  }

  public func isBiometricAvailable() async throws -> Bool {
    status() == .success
  }

  public func isBiometricEnrolled() async throws -> Bool {
    status() == .success
  }

  public func canEnrollBiometric() async throws -> Bool {
    status() == .noneEnrolled
  }

  /// Opens the app's page in the Settings app and returns whether it opened. iOS has no public way
  /// to open the Face ID or Touch ID enrollment itself, which Android's
  /// `ACTION_BIOMETRIC_ENROLL` opens.
  public func launchBiometricEnrollment() async throws -> Bool {
    await openSettings()
  }

  /// Android's English status lines, one per `BiometricManager` code.
  public func getBiometricStatusMessage() async throws -> String {
    switch status() {
    case .success: "Biometric authentication is available"
    case .noHardware: "No biometric hardware available"
    case .hardwareUnavailable: "Biometric hardware is unavailable"
    case .noneEnrolled: "No biometric credentials enrolled"
    case .securityUpdateRequired: "Security update required"
    case .unsupported: "Biometric authentication not supported"
    case .unknown: "Biometric status unknown"
    }
  }

  /// The device's state now, in Android's codes.
  func status() -> BiometricStatus {
    let (error, biometryType) = policy.evaluateBiometricPolicy()
    guard let error else { return .success }
    switch error {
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
}
