import Foundation
import LocalAuthentication
import Testing

@testable import NyxDesignSystem

/// `LocalAuthenticationBiometricsDevice`'s tables: the `LAError` of `canEvaluatePolicy` mapped
/// onto Android's `BiometricManager` codes, the rows NyxSecurity's `BiometricsRepositoryImplTests`
/// pin for its copy of the table, and the `LAError` a prompt ended with mapped onto Android's
/// `BiometricPrompt` callbacks. The onboarding biometrics screen and the login screen share the
/// device.
struct LocalAuthenticationBiometricsDeviceTests {
  @Test(
    "should map LocalAuthentication's answer onto Android's code",
    arguments: [
      (LAError.Code.biometryLockout, LABiometryType.faceID, BiometricAuthenticationStatus.success),
      (.biometryLockout, .touchID, .success),
      (.biometryNotEnrolled, .faceID, .noneEnrolled),
      (.biometryNotEnrolled, .touchID, .noneEnrolled),
      (.passcodeNotSet, .touchID, .noneEnrolled),
      (.passcodeNotSet, .faceID, .noneEnrolled),
      (.passcodeNotSet, .none, .noHardware),
      (.biometryNotAvailable, .none, .noHardware),
      (.biometryNotAvailable, .faceID, .hardwareUnavailable),
      (.biometryNotAvailable, .touchID, .hardwareUnavailable),
      (.invalidContext, .faceID, .unknown),
      (.notInteractive, .faceID, .unknown),
      (.authenticationFailed, .touchID, .unknown),
    ] as [(LAError.Code, LABiometryType, BiometricAuthenticationStatus)])
  func status(
    code: LAError.Code, biometryType: LABiometryType, expected: BiometricAuthenticationStatus
  ) {
    #expect(
      LocalAuthenticationBiometricsDevice.status(for: code, biometryType: biometryType) == expected)
  }

  @Test(
    "should take a cancel by the user, the app or the system, or the fallback, as a cancellation",
    arguments: [LAError.Code.userCancel, .appCancel, .systemCancel, .userFallback])
  func cancellations(code: LAError.Code) {
    #expect(
      LocalAuthenticationBiometricsDevice.outcome(for: code, message: "Cancelled")
        == .error(message: "Cancelled", isCancellation: true))
  }

  @Test("should take a biometric that was not recognised as a failure")
  func failure() {
    #expect(
      LocalAuthenticationBiometricsDevice.outcome(for: .authenticationFailed, message: "No match")
        == .failed)
  }

  @Test(
    "should report any other end of the prompt as an error with the system's reason",
    arguments: [
      LAError.Code.biometryLockout, .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet,
      .invalidContext, .notInteractive,
    ])
  func errors(code: LAError.Code) {
    #expect(
      LocalAuthenticationBiometricsDevice.outcome(for: code, message: "Too many tries")
        == .error(message: "Too many tries", isCancellation: false))
  }
  @Test("should end the prompt of a locked-out sensor with the system's text, as Android does")
  @MainActor
  func lockedOutPrompt() async {
    // Given a sensor that reads as usable and refuses the prompt: locked out
    let device = LocalAuthenticationBiometricsDevice(makeContext: { LockedOutContext() })
    #expect(device.canAuthenticate() == .success)

    // When the prompt is asked for
    let outcome = await device.authenticate(reason: "Unlock", cancelTitle: "Cancel")

    // Then it ends as Android's ERROR_LOCKOUT does, an error that is no cancellation, which the
    // onboarding biometrics screen shows as it is (`BiometricsViewModelTests.promptErrors`)
    #expect(outcome == .error(message: LockedOutContext.message, isCancellation: false))
  }

  @Test("should report any other refusal before the prompt as a prompt that could not start")
  func otherStartRefusals() {
    let notAvailable = NSError(
      domain: LAErrorDomain, code: LAError.Code.biometryNotAvailable.rawValue)
    let otherDomain = NSError(
      domain: NSCocoaErrorDomain, code: LAError.Code.biometryLockout.rawValue)

    #expect(LocalAuthenticationBiometricsDevice.startOutcome(for: notAvailable) == .startFailed)
    #expect(LocalAuthenticationBiometricsDevice.startOutcome(for: otherDomain) == .startFailed)
    #expect(LocalAuthenticationBiometricsDevice.startOutcome(for: nil) == .startFailed)
  }
}

/// An `LAContext` of a locked-out sensor: every policy check fails with `biometryLockout`, as a
/// sensor that refused too many biometrics answers.
private final class LockedOutContext: LAContext {
  static let message = "Biometry is locked out."

  override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
    error?.pointee = NSError(
      domain: LAErrorDomain, code: LAError.Code.biometryLockout.rawValue,
      userInfo: [NSLocalizedDescriptionKey: Self.message])
    return false
  }
}
