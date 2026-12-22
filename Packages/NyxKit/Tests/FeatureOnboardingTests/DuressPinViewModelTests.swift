import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureOnboarding

/// Settings, Security, Duress PIN: nyx-android's `DuressPinViewModelTest`.
///
/// The screen offers nothing before the PIN step-up passes, and presents the PIN it checked again
/// at every write.
@MainActor
struct DuressPinViewModelTests {
  private static let duress = "654321"

  private let validatePin = StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(
    .success)
  private let getStatus = StubNoParamsUseCase<Bool>(false)
  private let setDuressPin = StubUseCase<SetDuressPinUseCase.Params, SetDuressPinUseCase.Result>(
    .success)
  private let clearDuressPin = StubUseCase<
    ClearDuressPinUseCase.Params, ClearDuressPinUseCase.Result
  >(.success)
  private let clock = TestClock()

  private func viewModel() -> DuressPinViewModel {
    DuressPinViewModel(
      pinStepUp: PinStepUpTesting.stepUp(validate: validatePin),
      getDuressPinStatus: getStatus, setDuressPin: setDuressPin, clearDuressPin: clearDuressPin,
      clock: clock)
  }

  private func type(_ pin: String, into vm: DuressPinViewModel) {
    for digit in pin { vm.onDigitPressed(String(digit)) }
  }

  /// Types `first`, waits for the screen to move on to the confirmation, and types `second`.
  private func typeBoth(_ first: String, _ second: String, into vm: DuressPinViewModel) async {
    type(first, into: vm)
    await advanceUntilIdle(vm)
    #expect(vm.state.step == .confirm)
    type(second, into: vm)
  }

  private func advanceUntilIdle(_ vm: DuressPinViewModel) async {
    #expect(await NyxTestSupport.advanceUntilIdle(vm, clock: clock))
  }

  /// The screen opened and the step-up passed.
  private func unlocked() async -> DuressPinViewModel {
    let vm = viewModel()
    vm.onScreenAppeared()
    await PinStepUpTesting.pass(vm.stepUp)
    await advanceUntilIdle(vm)
    return vm
  }

  @Test("should offer nothing before the PIN step-up passes")
  func offersNothingBeforeTheStepUp() async {
    // Given
    let vm = viewModel()

    // When the screen opens and a key is pressed under the prompt
    vm.onScreenAppeared()
    #expect(await PinStepUpTesting.wait(until: { vm.stepUp.state != nil }))
    vm.onDigitPressed("1")

    // Then
    #expect(!vm.state.unlocked)
    #expect(vm.state.enteredPin == "")
    #expect(setDuressPin.calls.isEmpty)
  }

  @Test("should unlock with the vault's status after the step-up")
  func unlocksAfterTheStepUp() async {
    // Given a duress PIN already set
    getStatus.stub(true)

    // When
    let vm = await unlocked()

    // Then
    #expect(vm.state.unlocked)
    #expect(vm.state.isSet)
  }

  @Test("should close the screen when the step-up is dismissed")
  func closesWhenDismissed() async {
    // Given
    let vm = viewModel()
    let events = vm.events
    let collector = Task { @MainActor in
      var iterator = events.makeAsyncIterator()
      return await iterator.next()
    }
    vm.onScreenAppeared()
    #expect(await PinStepUpTesting.wait(until: { vm.stepUp.state != nil }))

    // When
    vm.stepUp.dismiss()

    // Then
    #expect(await collector.value == .close)
    #expect(!vm.state.unlocked)
  }

  @Test("should set the duress PIN once it is typed twice, with the PIN of the step-up")
  func setsTheDuressPin() async {
    // Given
    let vm = await unlocked()

    // When
    type(Self.duress, into: vm)
    await advanceUntilIdle(vm)
    #expect(vm.state.step == .confirm)
    type(Self.duress, into: vm)
    await advanceUntilIdle(vm)

    // Then
    #expect(
      setDuressPin.calls == [
        SetDuressPinUseCase.Params(currentPin: PinStepUpTesting.pin, duressPin: Self.duress)
      ])
    #expect(vm.state.isSet)
    #expect(vm.state.step == .enter)
    #expect(vm.state.enteredPin == "")
  }

  @Test("should go back one pass on a mismatch and write nothing")
  func mismatchGoesBack() async {
    // Given
    let vm = await unlocked()

    // When
    await typeBoth(Self.duress, "111111", into: vm)
    #expect(vm.state.error == .mismatch)
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.state.step == .enter)
    #expect(vm.state.error == nil)
    #expect(setDuressPin.calls.isEmpty)
  }

  @Test("should refuse a duress PIN that is the PIN itself")
  func refusesTheSamePin() async {
    // Given
    setDuressPin.stub(.sameAsPin)
    let vm = await unlocked()

    // When
    await typeBoth(Self.duress, Self.duress, into: vm)
    #expect(await PinStepUpTesting.wait(until: { vm.state.error == .sameAsPin }))
    await advanceUntilIdle(vm)

    // Then the user is back at the first pass, still unlocked, and nothing is set
    #expect(vm.state.step == .enter)
    #expect(vm.state.unlocked)
    #expect(!vm.state.isSet)
  }

  @Test("should map an invalid duress PIN and a failed write to their own messages")
  func invalidAndFailed() async {
    // Given
    setDuressPin.stub(.invalidPin)
    let vm = await unlocked()

    // When
    await typeBoth(Self.duress, Self.duress, into: vm)

    // Then
    #expect(await PinStepUpTesting.wait(until: { vm.state.error == .invalid }))
    await advanceUntilIdle(vm)

    // When the vault fails
    setDuressPin.stub(.error(message: "x"))
    await typeBoth(Self.duress, Self.duress, into: vm)

    // Then
    #expect(await PinStepUpTesting.wait(until: { vm.state.error == .failed }))
    await advanceUntilIdle(vm)
  }

  @Test("should start over at the step-up when the vault no longer takes the PIN")
  func startsOverWhenThePinStopsMatching() async {
    // Given
    setDuressPin.stub(.incorrectCurrentPin)
    let vm = await unlocked()

    // When
    await typeBoth(Self.duress, Self.duress, into: vm)

    // Then the prompt is up again and the screen is locked
    #expect(await PinStepUpTesting.wait(until: { vm.stepUp.state != nil }))
    #expect(!vm.state.unlocked)
    #expect(vm.state.enteredPin == "")
  }

  @Test("should turn the duress PIN off with the PIN of the step-up")
  func turnsOff() async {
    // Given
    getStatus.stub(true)
    let vm = await unlocked()
    #expect(vm.state.isSet)

    // When
    vm.onTurnOffClicked()
    await advanceUntilIdle(vm)

    // Then
    #expect(
      clearDuressPin.calls == [ClearDuressPinUseCase.Params(currentPin: PinStepUpTesting.pin)])
    #expect(!vm.state.isSet)
  }

  @Test("should do nothing on Turn off while no duress PIN is set")
  func turnOffNeedsASetPin() async {
    // Given
    let vm = await unlocked()

    // When
    vm.onTurnOffClicked()
    await advanceUntilIdle(vm)

    // Then
    #expect(clearDuressPin.calls.isEmpty)
  }

  @Test("should drop the held PINs when the view model is cleared")
  func dropsPinsWhenCleared() async {
    // Given a flow at the confirmation, which holds both PINs
    let vm = await unlocked()
    type(Self.duress, into: vm)
    await advanceUntilIdle(vm)
    #expect(vm.state.step == .confirm)

    // When the screen goes away
    vm.onCleared()
    type(Self.duress, into: vm)

    // Then nothing can be written with a half-known state: the screen asks for the PIN again
    #expect(setDuressPin.calls.isEmpty)
    #expect(!vm.state.unlocked)
    #expect(await PinStepUpTesting.wait(until: { vm.stepUp.state != nil }))
  }

  @Test("should keep the digits out of the state's description")
  func descriptionHidesDigits() async {
    // Given
    let vm = await unlocked()

    // When
    type("987", into: vm)

    // Then
    let description = String(describing: vm.state)
    #expect(!description.contains("987"))
    #expect(description.contains("pinLength: 3"))
  }
}
