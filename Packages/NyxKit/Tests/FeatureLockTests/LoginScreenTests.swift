import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureLock
@testable import NyxDesignSystem

/// The login screen read through its view tree, which `LockoutLadderUITests`, `AppLockUITests` and
/// the login steps of the other UI tests read on the simulator: the instruction, the inline message
/// after a wrong PIN, the warning before the last attempt, the lockout modal with the time of each
/// rung of the ladder, and the hand-off to Home. The screen is driven through the real
/// `LogInViewModel` over the fakes of `LogInViewModelTests`, its clock a `TestClock`; no test boots
/// the app. The PIN pad keeps its digits in a `@State` of the screen, which an unhosted tree
/// cannot hold, so a digit's key is read for what it hands on and the view model is fed the PINs.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LoginScreenTests {
  private static let pin = String(repeating: "1", count: ValidationRules.pinLength)

  private let session = SessionFixture()
  private let getLockScreenProfile = StubNoParamsUseCase<GetLockScreenProfileUseCase.Result>(
    .success(LockScreenProfile(biometricsEnabled: false)))
  private let validatePin = StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(
    .success)
  private let security = FakeSecurityRepository()
  private let clearExpiredLockout = StubNoParamsUseCase<Void>(())
  private let clock = TestClock()
  private let loggedIn = Recorder<Void>()
  private let vault = FakeBiometricVault()
  private let viewModel: LogInViewModel

  init() {
    security.stubPinAttemptInfo { TestStreams.of(PinAttemptInfo()) }
    let keyGate = session.keyGate
    validatePin.stub(answer: { _ in
      keyGate.load(.testKeys())
      return .success
    })
    viewModel = LogInViewModel(
      getLockScreenProfileUseCase: getLockScreenProfile, validatePinUseCase: validatePin,
      getPinAttemptInfoUseCase: GetPinAttemptInfoUseCase(securityRepository: security),
      clearExpiredLockoutUseCase: clearExpiredLockout,
      setBiometricsEnabledUseCase: StubUseCase<
        SetBiometricsEnabledUseCase.Params, SetBiometricsEnabledUseCase.Result
      >(.success),
      biometricVault: vault, authStateManager: session.manager,
      recoverInterruptedRestore: RecoverInterruptedRestoreUseCase(recovery: FakeRestoreRecovery()),
      repairSetupFlag: StubNoParamsUseCase<Void>(()), isJoinPending: { false },
      pads: LoginPads(), isOverCall: false,
      globalErrorHandler: nil, clock: clock, untilAppIsActive: {}, isAppActive: { true })
  }

  @Test("a PIN still being checked as the screen goes opens nothing")
  func screenGoesDuringTheCheck() async throws {
    let check = TestGate()
    let keyGate = session.keyGate
    validatePin.stub(answer: { _ in
      try await check.wait()
      keyGate.load(.testKeys())
      return .success
    })
    let view = screen()
    try await appear(view)
    viewModel.onPinChange(Self.pin)

    try view.inspect().find(LoginContent.self).callOnDisappear()
    check.open()
    await settle()

    #expect(!viewModel.state.loginSuccess)
    #expect(!session.manager.isAuthenticated)
  }

  private func screen() -> LoginView {
    LoginView(
      viewModel: viewModel, onLoginSuccess: { loggedIn.append(()) })
  }

  /// The screen as it appears: the view model is started and has read the user.
  private func appear(_ view: LoginView) async throws {
    try view.inspect().find(LoginContent.self).callOnAppear()
    #expect(await runCurrent(viewModel, clock: clock))
    await session.settle()
  }

  private func settle() async {
    #expect(await NyxTestSupport.advanceUntilIdle(viewModel, clock: clock))
    await session.settle()
  }

  private func lockedOut(for seconds: Int64) {
    security.stubPinAttemptInfo {
      TestStreams.of(
        PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: seconds))
    }
  }

  @Test("should greet the user and ask for the passcode with the PIN pad under it")
  func asksForThePasscode() async throws {
    let view = screen()
    try await appear(view)

    let tree = try view.inspect()
    _ = try tree.find(text: L10n.string(.loginEnterPasscodeInstruction))
    for digit in "0123456789" {
      _ = try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.pinKey(String(digit)))
    }
    _ = try tree.find(PinIndicators.self)
    #expect(throws: (any Error).self) { try tree.find(text: L10n.string(.loginAccountLocked)) }
    #expect(try tree.find(LoginContent.self).navigationBarBackButtonHidden())
  }

  @Test(
    "should say how many attempts are left under the dots after a wrong PIN",
    arguments: [
      (3, "Wrong PIN · 3 tries left"), (0, "Wrong PIN. Try again."),
    ]
  )
  func wrongPinMessage(remaining: Int, message: String) async throws {
    validatePin.stub(.invalidPin)
    security.stubPinAttemptInfo { TestStreams.of(PinAttemptInfo(remainingAttempts: remaining)) }
    let view = screen()
    try await appear(view)

    viewModel.onPinChange(Self.pin)
    await settle()

    _ = try view.inspect().find(text: message)
    #expect(throws: (any Error).self) {
      try view.inspect().find(text: L10n.string(.modalWarningLastAttempt))
    }
  }

  @Test(
    "should warn in a modal, not inline, when one attempt is left, and close it with its button")
  func lastAttemptWarning() async throws {
    validatePin.stub(.invalidPin)
    security.stubPinAttemptInfo { TestStreams.of(PinAttemptInfo(remainingAttempts: 1)) }
    let view = screen()
    try await appear(view)

    viewModel.onPinChange(Self.pin)
    await settle()

    let tree = try view.inspect()
    _ = try tree.find(text: L10n.string(.securityWarningTitle))
    _ = try tree.find(text: L10n.string(.modalWarningLastAttempt))
    #expect(throws: (any Error).self) {
      try tree.find(text: "Wrong PIN · 1 try left")
    }

    try tree.find(button: L10n.string(.modalIUnderstand)).tap()

    #expect(!viewModel.state.showWrongPinModal)
    #expect(throws: (any Error).self) {
      try view.inspect().find(text: L10n.string(.securityWarningTitle))
    }
  }

  @Test("should lock the screen with the minute of the first rung and take the PIN pad away")
  func lockoutReplacesThePad() async throws {
    validatePin.stub(.lockedOut(remainingSeconds: 60))
    lockedOut(for: 59)
    let view = screen()
    try await appear(view)

    let tree = try view.inspect()
    _ = try tree.find(text: L10n.string(.loginLockoutMessage, "59 seconds"))
    // The instruction line gives way to the lockout line, and the pad and the dots are gone
    #expect(throws: (any Error).self) {
      try tree.find(text: L10n.string(.loginEnterPasscodeInstruction))
    }
    #expect(throws: (any Error).self) {
      try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.pinKey("1"))
    }
    #expect(throws: (any Error).self) { try tree.find(PinIndicators.self) }
  }

  @Test(
    "should read each rung of the lockout ladder in the unit it lasts",
    arguments: [
      (59, "59 seconds"), (299, "4 minutes"), (1_799, "29 minutes"), (3_599, "59 minutes"),
      (86_399, "23 hours"),
    ] as [(Int64, String)])
  func lockoutLadderReadings(secondsLeft: Int64, reading: String) async throws {
    lockedOut(for: secondsLeft)
    let view = screen()
    try await appear(view)

    let tree = try view.inspect()
    _ = try tree.find(text: L10n.string(.loginLockoutMessage, reading))
    #expect(viewModel.state.lockoutTimeOnly == reading)
  }

  @Test(
    "should close the lockout modal from its button, keep the lockout state, and free the pad at its end"
  )
  func lockoutButtonLeavesTheLockoutState() async throws {
    let secondsLeft = StateValue<Int64>(59)
    security.stubPinAttemptInfo {
      TestStreams.of(
        PinAttemptInfo(
          remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: secondsLeft.value))
    }
    validatePin.stub(.lockedOut(remainingSeconds: 59))
    let view = screen()
    try await appear(view)
    viewModel.onPinChange(Self.pin)
    // The countdown of a lockout that goes on never ends on its own: run what is due
    #expect(await runCurrent(viewModel, clock: clock))
    await session.settle()
    _ = try view.inspect().find(text: L10n.string(.loginAccountLocked))

    try view.inspect().find(button: L10n.string(.modalIUnderstand)).tap()

    #expect(!viewModel.state.showWrongPinModal)
    #expect(viewModel.state.isLockedOut)
    var tree = try view.inspect()
    #expect(throws: (any Error).self) { try tree.find(text: L10n.string(.loginAccountLocked)) }
    _ = try tree.find(text: viewModel.state.lockoutMessage)
    #expect(throws: (any Error).self) {
      try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.pinKey("1"))
    }
    #expect(throws: (any Error).self) { try tree.find(PinIndicators.self) }

    secondsLeft.value = 1
    clock.advance(by: FeatureConstants.countdownInterval)
    await settle()

    #expect(!viewModel.state.isLockedOut)
    tree = try view.inspect()
    _ = try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.pinKey("1"))
  }

  @Test("should show the lockout state, not the modal, when the app opens on a lockout")
  func openingOnALockoutShowsNoModal() async throws {
    lockedOut(for: 59)
    let view = screen()
    try await appear(view)

    #expect(viewModel.state.isLockedOut)
    #expect(!viewModel.state.showWrongPinModal)
    let tree = try view.inspect()
    _ = try tree.find(text: L10n.string(.loginLockoutMessage, "59 seconds"))
    #expect(throws: (any Error).self) { try tree.find(text: L10n.string(.loginAccountLocked)) }
  }

  @Test(
    "should show the lockout line, not the fingerprint button, while a biometric user is locked out"
  )
  func lockoutHidesTheFingerprintButton() async throws {
    getLockScreenProfile.stub(.success(LockScreenProfile(biometricsEnabled: true)))
    lockedOut(for: 59)
    let view = screen()
    try await appear(view)

    #expect(viewModel.state.isLockedOut)
    #expect(throws: (any Error).self) { try view.inspect().find(LoginFingerprint.self) }
    _ = try view.inspect().find(text: L10n.string(.loginLockoutMessage, "59 seconds"))
  }

  @Test("should put a key for the sensor on the PIN pad, which opens the prompt again")
  func biometricKeyOnThePad() async throws {
    getLockScreenProfile.stub(.success(LockScreenProfile(biometricsEnabled: true)))
    vault.stub { $0.prepareUnlock = { .unavailable(mayPass: false) } }
    let view = screen()
    try await appear(view)
    await settle()
    let prompts = vault.calls.count

    let key = try view.inspect().find(PinBiometryKeyView.self)
    #expect(try view.inspect().find(LoginPinEntry.self).actualView().biometry != nil)
    try key.find(ViewType.Button.self).tap()
    await settle()

    #expect(vault.calls.count == prompts + 1)
    #expect(viewModel.state.showError)
  }

  @Test("should leave the pad's empty slot empty when biometrics are off")
  func noBiometricKeyWithBiometricsOff() async throws {
    let view = screen()
    try await appear(view)

    #expect(throws: (any Error).self) { try view.inspect().find(PinBiometryKeyView.self) }
  }

  @Test("should tell the view model that the app went to the background, and not that it paused")
  func backgroundIsLeaving() async throws {
    getLockScreenProfile.stub(.success(LockScreenProfile(biometricsEnabled: true)))
    vault.stub { $0.prepareUnlock = { .unavailable(mayPass: true) } }
    let view = screen()
    try await appear(view)
    await settle()
    let prompts = vault.calls.count

    try view.inspect().find(LoginContent.self).callOnChange(
      oldValue: ScenePhase.active, newValue: ScenePhase.inactive)
    await settle()
    #expect(vault.calls.count == prompts)

    // Back again: the pad lost the front as the app was left, and takes it on the way back
    try view.inspect().find(LoginContent.self).callOnChange(
      oldValue: ScenePhase.inactive, newValue: ScenePhase.background)
    try view.inspect().find(LoginContent.self).callOnChange(
      oldValue: ScenePhase.background, newValue: ScenePhase.active)
    await settle()
    #expect(vault.calls.count > prompts)
  }

  @Test("should count the time down and bring the PIN pad back when the lockout runs out")
  func lockoutRunsOut() async throws {
    // The first reading starts the screen; the countdown reads again at once, then once a second
    let replies = Replies(
      PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 4),
      PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 3),
      PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 2),
      PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 1))
    security.stubPinAttemptInfo { TestStreams.of(replies.next()) }
    let view = screen()
    try await appear(view)
    _ = try view.inspect().find(text: L10n.string(.loginLockoutMessage, "3 seconds"))

    clock.advance(by: FeatureConstants.countdownInterval)
    #expect(await runCurrent(viewModel, clock: clock))
    _ = try view.inspect().find(text: L10n.string(.loginLockoutMessage, "2 seconds"))

    clock.advance(by: FeatureConstants.countdownInterval)
    await settle()

    let tree = try view.inspect()
    #expect(throws: (any Error).self) { try tree.find(text: L10n.string(.loginAccountLocked)) }
    _ = try tree.find(text: L10n.string(.loginEnterPasscodeInstruction))
    _ = try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.pinKey("1"))
  }

  @Test("should open Home once the right PIN has opened the session, and not before")
  func rightPinOpensHome() async throws {
    let view = screen()
    try await appear(view)
    #expect(loggedIn.values.isEmpty)

    viewModel.onPinChange(Self.pin)
    await settle()
    #expect(viewModel.state.loginSuccess)
    try view.inspect().find(LoginContent.self).callOnChange(
      oldValue: false, newValue: viewModel.state.loginSuccess)

    #expect(loggedIn.values.count == 1)
    #expect(!viewModel.state.loginSuccess)
    #expect(session.manager.isAuthenticated)
  }
}
