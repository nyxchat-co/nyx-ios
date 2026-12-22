import Foundation
import LocalAuthentication
import NyxDomain
import NyxFoundation

/// What `LAContext.canEvaluatePolicy(_:error:)` answers for `deviceOwnerAuthentication`, behind a
/// protocol so the tests can describe any device.
protocol DevicePasscodePolicyEvaluating: Sendable {
  /// Whether a new context can evaluate `deviceOwnerAuthentication`, which a phone with a passcode
  /// can: nil when it can, otherwise the `LAError` code it reports, nil too for an error that is
  /// not LocalAuthentication's.
  func evaluate() -> LAError.Code?
}

/// `DevicePasscodePolicyEvaluating` over a new `LAContext` per call, so each answer is the
/// device's state at the time.
struct LocalAuthenticationPasscodePolicy: DevicePasscodePolicyEvaluating {
  func evaluate() -> LAError.Code? {
    let context = LAContext()
    var error: NSError?
    guard !context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return nil }
    return error.flatMap { $0.domain == LAErrorDomain ? LAError.Code(rawValue: $0.code) : nil }
  }
}

/// `DeviceLockState` over LocalAuthentication: the port of nyx-android's
/// `data/security/KeyguardDeviceLockState.kt`, which reads `KeyguardManager.isDeviceSecure`.
///
/// A phone has a passcode unless `deviceOwnerAuthentication` cannot be evaluated with
/// `LAError.passcodeNotSet`; any other answer reads as a passcode, as Android's unreadable state
/// does, so a failed read never raises a warning the user cannot clear.
public struct PasscodeDeviceLockState: DeviceLockState {
  private let policy: any DevicePasscodePolicyEvaluating

  /// The state of the running phone.
  public init() {
    self.init(policy: LocalAuthenticationPasscodePolicy())
  }

  init(policy: any DevicePasscodePolicyEvaluating) {
    self.policy = policy
  }

  public func hasSecureLockScreen() -> Bool {
    policy.evaluate() != .passcodeNotSet
  }
}
