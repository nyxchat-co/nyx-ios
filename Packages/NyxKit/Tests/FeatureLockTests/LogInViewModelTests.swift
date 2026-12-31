import NyxDomain
import NyxTestSupport
import Observation
import Testing

@testable import FeatureLock

/// The login screen's hand-off to the chat list: `loginSuccess`, which navigates there, turns true
/// only once `AuthenticationStateManager.onLoginSuccess()` has opened the session, for a PIN and
/// for biometrics alike. A start held up by the close of a lock (`docs/protocols/push.md`, "What a
/// woken app does") holds up `loginSuccess` with it, so the chat list never shows with
/// `isAuthenticated` false or the key gate closed. Ported from nyx-android's `LogInViewModelTest`.
///
/// The manager is the real one over the `NyxTestSupport` fakes (`SessionFixture`), so the hold-up
/// is the manager's own: a lock whose close is still closing Navia keeps the session start
/// waiting.
///
/// The biometric block (`BiometricVault`, a `FakeBiometricVault` here) is ported from the same
/// file: the prompt only for a vault that has a block, the invalidation at the prompt and between
/// the prompt and the unlock, a vault that cannot be unlocked, the one enrolment after a PIN login,
/// and the prompt that opens by itself once. The prompt is the vault's (`prepareUnlock`), where
/// Android's screen shows it, so `showBiometricPrompt`, `onBiometricSuccess(cipher)` and the two
/// enrolment-prompt callbacks have no counterpart here; a missing cipher is `.unavailable`.
///
/// Not ported, with the reason: `should recover an interrupted restore after the PIN opened the
/// session, before HOME` and `should recover an interrupted restore after a biometric unlock too`
/// (the backup restore is not part of the iOS app); `should go straight to HOME when the enrolment
/// cipher cannot be made` and `should turn biometrics off and go on to HOME when the enrolment
/// prompt is cancelled` (iOS enrols with no prompt of its own, so there is no cipher to prepare
/// and no prompt to cancel; `enrolFailureTurnsBiometricsOff` covers the one failure there is).
///
/// The tests under "Not on Android" pin the rest of the view model: the user's data, the PIN's
/// messages, the lockout and its countdown on a `TestClock`, and the state's description.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class LogInViewModelTests {
  static let pin = String(repeating: "1", count: ValidationRules.pinLength)

  let session = SessionFixture()
  let getLockScreenProfileUseCase =
    StubNoParamsUseCase<GetLockScreenProfileUseCase.Result>(.noUser)
  let validatePinUseCase =
    StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(.success)
  let securityRepository = FakeSecurityRepository()
  let clearExpiredLockoutUseCase = StubNoParamsUseCase<Void>(())
  let repairSetupFlag = StubNoParamsUseCase<Void>(())
  let setBiometricsEnabled = StubUseCase<
    SetBiometricsEnabledUseCase.Params, SetBiometricsEnabledUseCase.Result
  >(.success)
  let vault = FakeBiometricVault()
  let recovery = FakeRestoreRecovery()
  let errorHandler = RecordingErrorHandler()
  let clock = TestClock()
  let pads = LoginPads()

  /// Opens once the lock's close has closed Navia.
  let naviaClosing = TestGate()

  init() {
    // Android's setUp: the attempts read as fresh, and Navia's close waits for the test
    securityRepository.stubPinAttemptInfo { TestStreams.of(PinAttemptInfo()) }
    let naviaClosing = naviaClosing
    session.naviaRepository.stub { $0.close = { try? await naviaClosing.wait() } }
    // A right PIN or biometric opens the vault, which loads the keys into the gate
    let keyGate = session.keyGate
    validatePinUseCase.stub(answer: { _ in
      keyGate.load(.testKeys())
      return .success
    })
    vault.stub {
      $0.unlock = {
        keyGate.load(.testKeys())
        return .success
      }
    }
  }

  @Test(
    "should report loginSuccess only once the session is open when the PIN is accepted while a lock's close is still running"
  )
  func pinLoginWaitsForTheClose() async throws {
    // Given - a session that locked, its close still closing Navia
    try await lockWithTheCloseRunning()
    let viewModel = makeViewModel()
    let authenticatedAtLoginSuccess = recordAuthenticatedAtLoginSuccess(viewModel)
    await letQueuedWorkRun()

    // When - the PIN is accepted
    viewModel.onPinChange(Self.pin)
    let validatePinUseCase = validatePinUseCase
    await letQueuedWorkRun()

    // Then - no unlock and no chat list while the start waits for the close: the unlock runs
    // under the session lock the close holds
    #expect(validatePinUseCase.calls.isEmpty)
    #expect(!viewModel.state.loginSuccess)

    // When the close has closed Navia
    naviaClosing.open()
    await advanceUntilIdle(viewModel)

    // Then - the chat list, with the session and the key gate open by the time it was asked for
    #expect(validatePinUseCase.calls == [ValidatePinUseCase.Params(enteredPin: Self.pin)])
    #expect(viewModel.state.loginSuccess)
    #expect(session.manager.isAuthenticated)
    #expect(!session.manager.isLocked)
    #expect(authenticatedAtLoginSuccess.value == [AuthenticatedAndGate(true, true)])
    expectNoErrors(viewModel)
  }

  @Test(
    "should report loginSuccess only once the session is open when biometrics pass while a lock's close is still running"
  )
  func biometricLoginWaitsForTheClose() async throws {
    // Given - a session that locked, its close still closing Navia, and a screen that opens the
    // biometric prompt by itself
    try await lockWithTheCloseRunning()
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    let authenticatedAtLoginSuccess = recordAuthenticatedAtLoginSuccess(viewModel)

    // When - biometrics pass
    viewModel.loadUserData()
    let vault = vault
    #expect(await waitUntil { vault.calls.contains(.hasBlock) })
    await letQueuedWorkRun()

    // Then - no unlock and no chat list while the start waits for the close
    #expect(!vault.calls.contains(.unlock))
    #expect(!viewModel.state.loginSuccess)

    // When the close has closed Navia
    naviaClosing.open()
    await advanceUntilIdle(viewModel)

    // Then - the chat list, with the session and the key gate open by the time it was asked for
    #expect(viewModel.state.loginSuccess)
    #expect(session.manager.isAuthenticated)
    #expect(!session.manager.isLocked)
    #expect(authenticatedAtLoginSuccess.value == [AuthenticatedAndGate(true, true)])
    expectNoErrors(viewModel)
  }

  @Test("should recover an interrupted restore after the PIN opened the session, before HOME")
  func recoversAfterThePinOpenedTheSession() async {
    // Given - a set-up phone with a restore that was cut off, whose recovery waits
    session.manager.setSetupCompletedState(true)
    let viewModel = makeViewModel()
    let authenticatedWhenRecovering = StateValue<Bool?>(nil)
    let manager = session.manager
    let recoveryRuns = TestGate()
    recovery.gate = recoveryRuns
    recovery.onRecover = { authenticatedWhenRecovering.value = manager.isAuthenticated }
    await letQueuedWorkRun()

    // When - the PIN is accepted
    viewModel.onPinChange(Self.pin)
    let recovery = recovery
    #expect(await waitUntil { recovery.recoveryCount == 1 })
    await letQueuedWorkRun()

    // Then - the gate is open and the chat list is not asked for until the recovery is done
    #expect(authenticatedWhenRecovering.value == true, "the gate is open when it runs")
    #expect(!viewModel.state.loginSuccess)

    // When the recovery is done
    recoveryRuns.open()
    await advanceUntilIdle(viewModel)

    // Then
    #expect(recovery.recoveryCount == 1)
    #expect(viewModel.state.loginSuccess)
    expectNoErrors(viewModel)
  }

  @Test("should not recover anything after a PIN that was refused")
  func noRecoveryAfterARefusedPin() async {
    // Given - a PIN that does not open the gate
    session.manager.setSetupCompletedState(true)
    validatePinUseCase.stub(answer: { _ in .invalidPin })
    let viewModel = makeViewModel()
    await letQueuedWorkRun()

    // When
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then
    #expect(recovery.recoveryCount == 0)
    #expect(!viewModel.state.loginSuccess)
  }

  @Test("should recover an interrupted restore after a biometric unlock too")
  func recoversAfterABiometricUnlock() async {
    // Given
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then
    #expect(recovery.recoveryCount == 1)
    #expect(viewModel.state.loginSuccess)
    expectNoErrors(viewModel)
  }
}
