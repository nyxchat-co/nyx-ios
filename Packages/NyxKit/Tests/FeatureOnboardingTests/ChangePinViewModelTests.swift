import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureOnboarding

/// The Settings change-PIN flow: nyx-android's `ChangePinViewModelTest`.
///
/// The invariant worth guarding is that no path reaches `ChangePinUseCase` without the current
/// PIN having been verified first, and that a wrong current PIN never advances the flow.
@MainActor
struct ChangePinViewModelTests {
  private static let current = "111111"
  private static let new = "222222"

  private let validatePinUseCase = StubUseCase<
    ValidatePinUseCase.Params, ValidatePinUseCase.Result
  >(.invalidPin)
  private let changePinUseCase = StubUseCase<ChangePinUseCase.Params, ChangePinUseCase.Result>(
    .success(duressPinCleared: false))
  private let clock = TestClock()

  private func viewModel() -> ChangePinViewModel {
    ChangePinViewModel(
      validatePinUseCase: validatePinUseCase, changePinUseCase: changePinUseCase, clock: clock)
  }

  /// Accepts `current` and refuses any other PIN, as Android's stub matches its parameters.
  private func givenCurrentPinAccepted() {
    let current = Self.current
    validatePinUseCase.stub(answer: { params in
      params.enteredPin == current ? .success : .invalidPin
    })
  }

  private func type(_ pin: String, into vm: ChangePinViewModel) {
    for digit in pin {
      vm.onDigitPressed(String(digit))
    }
  }

  private func advanceUntilIdle(_ vm: ChangePinViewModel) async {
    #expect(await NyxTestSupport.advanceUntilIdle(vm, clock: clock))
  }

  @Test("should start by asking for the current PIN")
  func startsWithCurrentPin() async {
    // When
    let vm = viewModel()
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.state.step == .verifyCurrent)
    #expect(changePinUseCase.calls.isEmpty)
  }

  @Test("should advance to the new PIN once the current one is verified")
  func advancesOnceVerified() async {
    // Given
    givenCurrentPinAccepted()
    let vm = viewModel()

    // When
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.state.step == .enterNew)
    #expect(vm.state.enteredPin == "")
    #expect(validatePinUseCase.calls == [ValidatePinUseCase.Params(enteredPin: Self.current)])
  }

  @Test("should reject a wrong current PIN and stay on the first step")
  func rejectsWrongCurrentPin() async {
    // Given
    validatePinUseCase.stub(.invalidPin)
    let vm = viewModel()

    // When
    type("999999", into: vm)
    await advanceUntilIdle(vm)

    // Then the flow does not advance and nothing is written
    let state = vm.state
    #expect(state.step == .verifyCurrent)
    #expect(state.error == .incorrectCurrent)
    #expect(state.enteredPin == "")
    #expect(changePinUseCase.calls.isEmpty)
  }

  @Test("should report the lockout when too many current-PIN attempts have failed")
  func reportsLockout() async {
    // Given the shared PinAttemptManager ladder has kicked in
    validatePinUseCase.stub(.lockedOut(remainingSeconds: 42))
    let vm = viewModel()

    // When
    type("999999", into: vm)
    await advanceUntilIdle(vm)

    // Then
    let state = vm.state
    #expect(state.error == .lockedOut)
    #expect(state.step == .verifyCurrent)
    #expect(changePinUseCase.calls.isEmpty)
  }

  @Test("should write the new PIN and finish when both passes match", .timeLimit(.minutes(1)))
  func writesNewPin() async {
    // Given
    givenCurrentPinAccepted()
    changePinUseCase.stub(.success(duressPinCleared: false))
    var vm: ChangePinViewModel? = viewModel()

    // Every event to the end, as Android's `toList` collects them: the stream ends when the view
    // model goes, which finishes its events.
    let events = vm!.events
    let collector = Task { @MainActor in
      var received: [ChangePinEvent] = []
      for await event in events {
        received.append(event)
      }
      return received
    }

    // When
    type(Self.current, into: vm!)
    await advanceUntilIdle(vm!)
    type(Self.new, into: vm!)
    await advanceUntilIdle(vm!)
    type(Self.new, into: vm!)
    await advanceUntilIdle(vm!)
    vm = nil

    // Then
    #expect(
      changePinUseCase.calls == [
        ChangePinUseCase.Params(currentPin: Self.current, newPin: Self.new)
      ])
    #expect(await collector.value == [.completed(duressPinCleared: false)])
  }

  @Test("should ignore a key pressed right after the sixth digit of the current PIN")
  func ignoresKeysWhileVerifying() async {
    // Given
    givenCurrentPinAccepted()
    let vm = viewModel()

    // When a backspace and a digit follow the sixth digit inside the same main-actor turn, before
    // the check's job has run, as Android's immediate dispatch would see them
    type(Self.current, into: vm)
    vm.onBackspacePressed()
    vm.onDigitPressed("9")

    // Then both meet the loading guard
    #expect(vm.state.isLoading)
    #expect(vm.state.enteredPin == Self.current)
    #expect(validatePinUseCase.calls.isEmpty)

    await advanceUntilIdle(vm)
    #expect(vm.state.step == .enterNew)
    #expect(vm.state.enteredPin == "")
    #expect(validatePinUseCase.calls == [ValidatePinUseCase.Params(enteredPin: Self.current)])
  }

  @Test("should ignore a key pressed right after the sixth digit of the confirmation")
  func ignoresKeysWhileWriting() async {
    // Given
    givenCurrentPinAccepted()
    changePinUseCase.stub(.success(duressPinCleared: false))
    let vm = viewModel()
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)
    type(Self.new, into: vm)
    await advanceUntilIdle(vm)

    // When
    type(Self.new, into: vm)
    vm.onBackspacePressed()
    vm.onDigitPressed("9")

    // Then
    #expect(vm.state.isLoading)
    #expect(vm.state.enteredPin == Self.new)
    #expect(changePinUseCase.calls.isEmpty)

    await advanceUntilIdle(vm)
    #expect(
      changePinUseCase.calls == [
        ChangePinUseCase.Params(currentPin: Self.current, newPin: Self.new)
      ])
    #expect(!vm.state.isLoading)
  }

  @Test("should show a mismatch inside the press of the confirmation's sixth digit")
  func showsMismatchAtOnce() async {
    // Given
    givenCurrentPinAccepted()
    let vm = viewModel()
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)
    type(Self.new, into: vm)
    await advanceUntilIdle(vm)

    // When
    type("333333", into: vm)

    // Then
    #expect(vm.state.error == .mismatch)
    #expect(vm.state.shouldShake && vm.state.shouldVibrate)

    await advanceUntilIdle(vm)
    #expect(vm.state.step == .enterNew)
    #expect(vm.state.error == nil)
  }

  @Test("should send the user back one step when the two new PINs differ")
  func mismatchGoesBackOneStep() async {
    // Given
    givenCurrentPinAccepted()
    let vm = viewModel()

    // When
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)
    type(Self.new, into: vm)
    await advanceUntilIdle(vm)
    type("333333", into: vm)
    await advanceUntilIdle(vm)

    // Then back to ENTER_NEW, not all the way to VERIFY_CURRENT: the current PIN is still
    // verified, so re-typing it would be busywork.
    #expect(vm.state.step == .enterNew)
    #expect(vm.state.enteredPin == "")
    #expect(changePinUseCase.calls.isEmpty)
  }

  @Test("should refuse a new PIN identical to the current one")
  func refusesSamePin() async {
    // Given
    givenCurrentPinAccepted()
    changePinUseCase.stub(.sameAsCurrentPin)
    let vm = viewModel()

    // When
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)

    // Then the user is returned to the "choose a new PIN" pass, told why
    #expect(vm.state.step == .enterNew)
    #expect(vm.state.error == .sameAsCurrent)

    // and the message goes with the next digit
    type("1", into: vm)
    #expect(vm.state.error == nil)
  }

  @Test("should restart the whole flow when the current PIN stops matching at write time")
  func restartsWhenCurrentStopsMatching() async {
    // Given the stored PIN changed between verification and the write
    givenCurrentPinAccepted()
    changePinUseCase.stub(.incorrectCurrentPin)
    let vm = viewModel()

    // When
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)
    type(Self.new, into: vm)
    await advanceUntilIdle(vm)
    type(Self.new, into: vm)
    await advanceUntilIdle(vm)

    // Then everything is thrown away and the current PIN must be proven again
    let state = vm.state
    #expect(state.step == .verifyCurrent)
    #expect(state.error == .incorrectCurrent)
    #expect(state.enteredPin == "")
  }

  @Test("should trigger shake and haptic feedback on a rejected PIN")
  func shakesOnRejection() async {
    // Given
    validatePinUseCase.stub(.invalidPin)
    let vm = viewModel()

    // When the rejection is shown, before the pause that resets the entry
    type("999999", into: vm)
    #expect(await runCurrent(vm, clock: clock))

    // Then both cues fired
    #expect(vm.state.shouldShake)
    #expect(vm.state.shouldVibrate)
    await advanceUntilIdle(vm)
  }

  @Test("should drop the held PINs when the ViewModel is cleared")
  func dropsPinsWhenCleared() async {
    // Given a flow carried all the way to the final confirmation, so both the verified
    // current PIN and the pending new one are held in the ViewModel
    givenCurrentPinAccepted()
    changePinUseCase.stub(.success(duressPinCleared: false))
    let vm = viewModel()
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)
    type(Self.new, into: vm)
    await advanceUntilIdle(vm)
    #expect(vm.state.step == .confirmNew)

    // When the screen goes away
    vm.onCleared()

    // Then finishing the flow cannot write anything: with both secrets gone the guard
    // restarts from scratch rather than reaching storage with a half-known state.
    type(Self.new, into: vm)
    await advanceUntilIdle(vm)

    #expect(changePinUseCase.calls.isEmpty)
    #expect(vm.state.step == .verifyCurrent)
    #expect(vm.state.error == .failed)
  }

  @Test("should drop the last digit on backspace")
  func backspace() async {
    // Given
    let vm = viewModel()

    // When
    type("123", into: vm)
    vm.onBackspacePressed()
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.state.enteredPin == "12")
  }

  @Test("should ignore extra digits once the PIN is complete")
  func ignoresExtraDigits() async {
    // Given a verification that resolves
    givenCurrentPinAccepted()
    let vm = viewModel()

    // When more than six digits are pressed on the first pass
    type(Self.current, into: vm)
    await advanceUntilIdle(vm)
    // ENTER_NEW: seven digits
    type("1234567", into: vm)
    await advanceUntilIdle(vm)

    // Then only six were consumed, which moved the flow to CONFIRM_NEW; the seventh press, made
    // while the sixth mark filled, was dropped, so the confirmation starts empty
    #expect(vm.state.step == .confirmNew)
    #expect(vm.state.enteredPin == "")
  }

  @Test("should keep the digits out of the state's description")
  func descriptionHidesDigits() {
    // Given
    let vm = viewModel()

    // When
    type("987", into: vm)

    // Then
    let description = String(describing: vm.state)
    #expect(!description.contains("987"))
    #expect(description.contains("enteredPin: 3 digits"))
  }

  @Test("should say that the duress PIN was turned off when the change clears it")
  func reportsAClearedDuressPin() async {
    // Given
    givenCurrentPinAccepted()
    changePinUseCase.stub(.success(duressPinCleared: true))
    var vm: ChangePinViewModel? = viewModel()
    let events = vm!.events
    let collector = Task { @MainActor in
      var received: [ChangePinEvent] = []
      for await event in events { received.append(event) }
      return received
    }

    // When
    type(Self.current, into: vm!)
    await advanceUntilIdle(vm!)
    type(Self.new, into: vm!)
    await advanceUntilIdle(vm!)
    type(Self.new, into: vm!)
    await advanceUntilIdle(vm!)
    vm = nil

    // Then
    #expect(await collector.value == [.completed(duressPinCleared: true)])
  }
}
