import LocalAuthentication
import NyxDomain
import Testing

@testable import NyxSecurity

/// `PasscodeDeviceLockState`: the iOS counterpart of nyx-android's `KeyguardDeviceLockStateTest`.
/// It reports a passcode when the device can evaluate `deviceOwnerAuthentication`, none only for
/// `passcodeNotSet`, and never raises a warning it cannot be sure of.
struct PasscodeDeviceLockStateTests {
  @Test("should report a lock screen when the device can evaluate its owner's authentication")
  func secure() {
    #expect(PasscodeDeviceLockState(policy: FakePasscodePolicy(error: nil)).hasSecureLockScreen())
  }

  @Test("should report none when the passcode is not set")
  func notSet() {
    let state = PasscodeDeviceLockState(policy: FakePasscodePolicy(error: .passcodeNotSet))

    #expect(!state.hasSecureLockScreen())
  }

  @Test(
    "should not warn when the system cannot say",
    arguments: [
      LAError.Code.biometryNotAvailable, .biometryNotEnrolled, .biometryLockout, .invalidContext,
      .notInteractive, .userCancel, .appCancel,
    ])
  func unreadable(error: LAError.Code) {
    #expect(PasscodeDeviceLockState(policy: FakePasscodePolicy(error: error)).hasSecureLockScreen())
  }

  @Test("should read the state of the device again on every call")
  func readsAgain() {
    let policy = FakePasscodePolicy(error: .passcodeNotSet)
    let state = PasscodeDeviceLockState(policy: policy)
    #expect(!state.hasSecureLockScreen())

    policy.error = nil

    #expect(state.hasSecureLockScreen())
  }

  @Test("should answer from the real LocalAuthentication policy without throwing")
  func realPolicy() {
    // The simulator may or may not have a passcode: the answer is the system's, the call must
    // return one, and the same one twice
    let state = PasscodeDeviceLockState()

    #expect(state.hasSecureLockScreen() == state.hasSecureLockScreen())
  }

  @Test("the use case reads the state it is given")
  func useCase() throws {
    let none = PasscodeDeviceLockState(policy: FakePasscodePolicy(error: .passcodeNotSet))
    let some = PasscodeDeviceLockState(policy: FakePasscodePolicy(error: nil))

    #expect(try !HasSecureLockScreenUseCase(deviceLockState: none)())
    #expect(try HasSecureLockScreenUseCase(deviceLockState: some)())
  }
}

/// A `DevicePasscodePolicyEvaluating` that answers with `error`, which a test may change.
private final class FakePasscodePolicy: DevicePasscodePolicyEvaluating, @unchecked Sendable {
  var error: LAError.Code?

  init(error: LAError.Code?) { self.error = error }

  func evaluate() -> LAError.Code? { error }
}
