import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureOnboarding

/// The onboarding PIN entry: nyx-android's `PinSetupViewModelTest`. The view model's half-second
/// pauses run on a `TestClock`, so no test waits in real time.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PinSetupViewModelTests {
  private let setupPinUseCase = StubUseCase<SetupPinUseCase.Params, SetupPinUseCase.Result>(
    .success)
  private let recovery = FakeRestoreRecovery()
  private let errorHandler = RecordingErrorHandler()
  private let clock = TestClock()
  private let pinSetupViewModel: PinSetupViewModel

  init() {
    pinSetupViewModel = PinSetupViewModel(
      setupPinUseCase: setupPinUseCase,
      recoverInterruptedRestore: RecoverInterruptedRestoreUseCase(recovery: recovery),
      globalErrorHandler: errorHandler, clock: clock)
  }

  private func type(_ pin: String) {
    for digit in pin {
      pinSetupViewModel.onDigitPressed(String(digit))
    }
  }

  /// Android's `advanceTimeBy(500)` and `advanceUntilIdle()`.
  private func advanceUntilIdle() async {
    #expect(await NyxTestSupport.advanceUntilIdle(pinSetupViewModel, clock: clock))
  }

  @Test("back from the confirmation starts the entry over, and from the first PIN leaves the step")
  func backArrow() async {
    type("123")
    #expect(!pinSetupViewModel.onBackPressed(), "the first PIN leaves the step: the screen does it")

    type("456")
    await advanceUntilIdle()
    #expect(pinSetupViewModel.state.isConfirmationStep)
    #expect(pinSetupViewModel.onBackPressed())
    #expect(!pinSetupViewModel.state.isConfirmationStep)
    #expect(pinSetupViewModel.state.currentPin.isEmpty)
    #expect(pinSetupViewModel.state.confirmPin.isEmpty)
  }

  @Test("digit entry builds pin correctly up to 6 digits")
  func digitEntryBuildsPin() async {
    // Given - Initial state
    #expect(pinSetupViewModel.state.currentPin == "", "Should start with empty PIN")

    // When - User enters digits 1-6
    pinSetupViewModel.onDigitPressed("1")
    #expect(pinSetupViewModel.state.currentPin == "1", "Should have 1 digit")

    pinSetupViewModel.onDigitPressed("2")
    #expect(pinSetupViewModel.state.currentPin == "12", "Should have 2 digits")

    pinSetupViewModel.onDigitPressed("3")
    pinSetupViewModel.onDigitPressed("4")
    pinSetupViewModel.onDigitPressed("5")
    #expect(pinSetupViewModel.state.currentPin == "12345", "Should have 5 digits")

    // When - 6th digit entered
    pinSetupViewModel.onDigitPressed("6")
    // The sixth mark fills before the screen moves on to the confirmation
    #expect(!pinSetupViewModel.state.isConfirmationStep, "Should wait for the sixth dot to fill")
    await advanceUntilIdle()
    let state = pinSetupViewModel.state

    // Then - Should complete PIN and move to confirmation
    #expect(state.currentPin == "123456", "Should have complete 6-digit PIN")
    #expect(state.isConfirmationStep, "Should move to confirmation step")
  }

  @Test("pin entry stops at 6 digits maximum")
  func pinStopsAtSixDigits() async {
    // Given - Complete 6-digit PIN
    type("123456")
    await advanceUntilIdle()
    #expect(pinSetupViewModel.state.currentPin == "123456", "Should have 6-digit PIN")
    #expect(pinSetupViewModel.state.isConfirmationStep, "Should be in confirmation step")

    // When - User tries to enter 7th digit in PIN entry (shouldn't happen, but defensive)
    pinSetupViewModel.onDigitPressed("7")

    // Then - Should remain at 6 digits
    #expect(pinSetupViewModel.state.currentPin == "123456", "Should still have 6-digit PIN")
  }

  @Test("backspace removes digits correctly during entry")
  func backspaceDuringEntry() {
    // Given - PIN with 3 digits
    type("123")
    #expect(pinSetupViewModel.state.currentPin == "123", "Should have 3 digits")

    // When - User presses backspace
    pinSetupViewModel.onBackspacePressed()
    #expect(pinSetupViewModel.state.currentPin == "12", "Should remove last digit")

    // When - Multiple backspaces
    pinSetupViewModel.onBackspacePressed()
    pinSetupViewModel.onBackspacePressed()
    #expect(pinSetupViewModel.state.currentPin == "", "Should be empty after removing all")

    // When - Backspace on empty PIN
    pinSetupViewModel.onBackspacePressed()
    #expect(pinSetupViewModel.state.currentPin == "", "Should remain empty")
  }

  @Test("confirmation step accepts digits correctly")
  func confirmationAcceptsDigits() async {
    // Given - Completed PIN entry, now in confirmation
    type("123456")
    await advanceUntilIdle()
    #expect(pinSetupViewModel.state.isConfirmationStep, "Should be in confirmation step")

    // When - User enters confirmation digits
    type("123")
    let state = pinSetupViewModel.state

    // Then - Should build confirmation PIN
    #expect(state.currentPin == "123456", "Original PIN unchanged")
    #expect(state.confirmPin == "123", "Confirmation PIN building")
    #expect(state.isConfirmationStep, "Should remain in confirmation step")
  }

  @Test("backspace works correctly during confirmation step")
  func backspaceDuringConfirmation() async {
    // Given - In confirmation step with partial entry
    type("123456")
    await advanceUntilIdle()
    type("12")
    #expect(pinSetupViewModel.state.confirmPin == "12", "Should have partial confirmation")

    // When - User presses backspace in confirmation
    pinSetupViewModel.onBackspacePressed()
    let state = pinSetupViewModel.state

    // Then - Should remove from confirmation PIN only
    #expect(state.currentPin == "123456", "Original PIN unchanged")
    #expect(state.confirmPin == "1", "Should remove from confirmation")
    #expect(state.isConfirmationStep, "Should remain in confirmation step")
  }

  @Test("matching pins save successfully with proper feedback")
  func matchingPinsSave() async {
    // Given - Successful PIN save setup
    setupPinUseCase.stub(.success)

    // When - User enters matching PINs
    type("123456")
    await advanceUntilIdle()
    // Enter matching confirmation
    type("123456")

    // Wait for delay before save
    await advanceUntilIdle()

    // Then - Should save PIN successfully
    let state = pinSetupViewModel.state
    #expect(state.pinSaved, "PIN should be saved")
    #expect(!state.isLoading, "Should not be loading")
    #expect(!state.isError, "Should not be in error state")
    #expect(pinSetupViewModel.savePinState.isSuccess, "Save state should be success")
    #expect(setupPinUseCase.calls == [SetupPinUseCase.Params(pin: "123456")])
    // The PIN opened the key gate: what an interrupted restore left behind is recovered once
    #expect(recovery.recoveryCount == 1)
  }

  @Test("the PIN is saved only once the interrupted restore is recovered")
  func pinIsSavedAfterTheRecovery() async {
    // Given - a recovery that waits
    let recoveryRuns = TestGate()
    recovery.gate = recoveryRuns
    type("123456")
    await advanceUntilIdle()
    type("123456")

    // When - the PIN is stored
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: PinSetupViewModel.feedbackDelay)
    let recovery = recovery
    #expect(await waitUntil { recovery.recoveryCount == 1 })
    await Task.yield()

    // Then - onboarding does not go on while the recovery runs
    #expect(!pinSetupViewModel.state.pinSaved)

    // When the recovery is done
    recoveryRuns.open()
    await advanceUntilIdle()

    // Then
    #expect(pinSetupViewModel.state.pinSaved)
  }

  @Test("a PIN that was not stored recovers nothing")
  func failedSaveRecoversNothing() async {
    setupPinUseCase.stub(.error(message: "Storage encryption failed"))

    type("123456")
    await advanceUntilIdle()
    type("123456")
    await advanceUntilIdle()

    #expect(recovery.recoveryCount == 0)
  }

  @Test("navigation handled resets pin saved and keeps the save")
  func navigationHandledResetsPinSaved() async {
    // Given - The PIN is saved
    type("123456")
    await advanceUntilIdle()
    type("123456")
    await advanceUntilIdle()
    #expect(pinSetupViewModel.state.pinSaved, "PIN should be saved")

    // When - The screen has moved on to biometrics
    pinSetupViewModel.onNavigationHandled()

    // Then - It does not move on again, and the save stands
    #expect(!pinSetupViewModel.state.pinSaved, "Should reset the move to biometrics")
    #expect(pinSetupViewModel.savePinState.isSuccess, "Save state should stay success")
    #expect(setupPinUseCase.calls == [SetupPinUseCase.Params(pin: "123456")])
  }

  @Test("matching pins wait half a second before the save")
  func matchingPinsWaitBeforeSave() async {
    // When
    type("123456")
    await advanceUntilIdle()
    type("123456")
    #expect(await runCurrent(pinSetupViewModel, clock: clock))

    // Then nothing is saved until the pause has passed
    #expect(setupPinUseCase.calls.isEmpty)
    #expect(clock.nextDeadline.map { clock.now.duration(to: $0) } == .milliseconds(500))
    await advanceUntilIdle()
    #expect(setupPinUseCase.calls.count == 1)
  }

  @Test("a backspace during the pause before the save keeps the PIN from being saved")
  func backspaceDuringThePauseSavesNothing() async {
    type("123456")
    await advanceUntilIdle()
    type("123456")
    #expect(await runCurrent(pinSetupViewModel, clock: clock))

    pinSetupViewModel.onBackspacePressed()
    await advanceUntilIdle()

    #expect(setupPinUseCase.calls.isEmpty)
    #expect(!pinSetupViewModel.state.isError)
  }

  @Test("mismatched pins reset to allow retry")
  func mismatchedPinsReset() async {
    // When - User enters mismatched PINs
    type("123456")
    await advanceUntilIdle()
    // Enter different confirmation PIN
    type("654321")

    // Advance time to complete reset
    await advanceUntilIdle()

    // Then - Should reset to allow retry (business outcome)
    let state = pinSetupViewModel.state
    #expect(state.currentPin == "", "Should reset current PIN")
    #expect(state.confirmPin == "", "Should reset confirmation PIN")
    #expect(!state.isConfirmationStep, "Should exit confirmation step")
    #expect(!state.isError, "Should clear error state")
    #expect(setupPinUseCase.calls.isEmpty)
  }

  @Test("mismatched pins shake and buzz until the reset")
  func mismatchedPinsSignal() async {
    // When
    type("123456")
    await advanceUntilIdle()
    type("654321")
    #expect(await runCurrent(pinSetupViewModel, clock: clock))

    // Then the cues are up while the view model waits to reset
    let state = pinSetupViewModel.state
    #expect(state.isError)
    #expect(state.shouldTriggerShakeAnimation)
    #expect(state.shouldTriggerHapticFeedback)
    await advanceUntilIdle()
  }

  @Test("pin save error is handled gracefully")
  func saveErrorHandled() async {
    // Given - PIN save fails
    setupPinUseCase.stub(.error(message: "Storage encryption failed"))

    // When - User completes PIN entry
    type("123456")
    await advanceUntilIdle()
    type("123456")
    await advanceUntilIdle()

    // Then - Should handle error gracefully
    let state = pinSetupViewModel.state
    #expect(!state.isLoading, "Should not be loading")
    #expect(!state.pinSaved, "Should not be saved")
    #expect(state.isError, "Should be in error state")
    #expect(state.saveFailed, "Should say the save failed, not that the PINs differ")
    #expect(state.confirmPin.isEmpty, "Should empty the confirmation")
    #expect(state.currentPin == "123456", "Should keep the first PIN")
    #expect(pinSetupViewModel.savePinState.errorMessage != nil, "Save state should be error")
    // Business outcome: PIN save failed with clear error message
  }

  @Test("use case exception is handled with proper error state")
  func useCaseExceptionHandled() async {
    // Given - Use case throws exception
    setupPinUseCase.stub(throwing: KotlinException("Network connection failed"))

    // When - User completes PIN entry
    type("123456")
    await advanceUntilIdle()
    type("123456")
    await advanceUntilIdle()

    // Then - Should handle exception gracefully
    let state = pinSetupViewModel.state
    #expect(!state.isLoading, "Should not be loading")
    #expect(!state.pinSaved, "Should not be saved")
    #expect(state.isError, "Should be in error state")
    #expect(state.saveFailed, "Should say the save failed")
    #expect(errorHandler.errors.count == 1, "Should tell the person in the banner")
    #expect(pinSetupViewModel.savePinState.errorMessage != nil, "Save state should be error")
  }

  @Test("a cancelled save leaves the state as it was, where Android records an error")
  func cancelledSaveIsQuiet() async {
    // Given
    setupPinUseCase.stub(throwing: CancellationError())

    // When
    type("123456")
    await advanceUntilIdle()
    type("123456")
    await advanceUntilIdle()

    // Then
    let state = pinSetupViewModel.state
    #expect(state.isLoading)
    #expect(!state.isError)
    #expect(!state.saveFailed)
    #expect(pinSetupViewModel.error == nil)
    #expect(errorHandler.errors.isEmpty)
  }

  @Test("typing the confirmation again after a failed save tries the save again")
  func typingAgainRetriesTheSave() async {
    setupPinUseCase.stub(.error(message: "Encryption failed"))
    type("123456")
    await advanceUntilIdle()
    type("123456")
    await advanceUntilIdle()
    #expect(pinSetupViewModel.state.saveFailed)

    setupPinUseCase.stub(.success)
    pinSetupViewModel.onDigitPressed("1")
    #expect(!pinSetupViewModel.state.saveFailed)
    #expect(!pinSetupViewModel.state.isError)
    type("23456")
    await advanceUntilIdle()

    #expect(pinSetupViewModel.state.pinSaved)
    #expect(setupPinUseCase.calls.count == 2)
  }

  @Test("error clearing works correctly")
  func errorClearing() async {
    // Given - PIN save error occurred
    setupPinUseCase.stub(.error(message: "Encryption failed"))
    type("123456")
    await advanceUntilIdle()
    type("123456")
    await advanceUntilIdle()

    // Verify error state
    #expect(pinSetupViewModel.state.isError, "Should have error state")
    #expect(pinSetupViewModel.state.saveFailed, "Should have error message")

    // When - UI clears error
    pinSetupViewModel.clearUiError()
    let state = pinSetupViewModel.state

    // Then - Should clear both UI and base error states
    #expect(!state.isError, "Should clear error state")
    #expect(!state.saveFailed, "Should clear error message")
    #expect(pinSetupViewModel.error == nil, "Should clear base error")
  }

  @Test("invalid pin validation prevents save attempt")
  func incompletePinStaysOnEntry() {
    // When - User enters only 5 digits
    type("12345")

    // Then - Should not be in confirmation step with incomplete PIN
    let state = pinSetupViewModel.state
    #expect(!state.isConfirmationStep, "Should not allow confirmation with incomplete PIN")
    #expect(state.currentPin == "12345", "Should have incomplete PIN")
  }

  @Test("business logic validates complete pin setup flow")
  func completeFlow() async {
    // Given - Successful end-to-end PIN setup
    setupPinUseCase.stub(.success)

    type("987654")
    await advanceUntilIdle()
    #expect(pinSetupViewModel.state.isConfirmationStep, "Should enter confirmation step")
    #expect(pinSetupViewModel.state.currentPin == "987654", "Should store original PIN")

    type("987654")

    await advanceUntilIdle()

    // Then - Should complete successfully
    let finalState = pinSetupViewModel.state
    #expect(finalState.pinSaved, "PIN should be successfully saved")
    #expect(!finalState.isLoading, "Should not be loading")
    #expect(!finalState.isError, "Should not be in error state")
    #expect(pinSetupViewModel.savePinState.isSuccess, "Save operation should succeed")

    // Verify secure storage was called
    #expect(setupPinUseCase.calls == [SetupPinUseCase.Params(pin: "987654")])
  }

  @Test("should keep the digits out of the state's description")
  func descriptionHidesDigits() async {
    // When
    type("987654")
    await advanceUntilIdle()
    type("98")

    // Then
    let description = String(describing: pinSetupViewModel.state)
    #expect(!description.contains("98"))
    #expect(description.contains("currentPin: 6 digits, confirmPin: 2 digits"))
  }
}
