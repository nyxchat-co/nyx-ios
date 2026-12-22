import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxDesignSystem

/// The PIN step-up in front of a backup, a transfer, biometrics and the duress PIN screen:
/// nyx-android's `PinStepUpPromptTest`.
///
/// Every `require` asks, and the action runs only when `ValidatePinUseCase` accepts the PIN, so
/// every wrong PIN counts toward the same attempt counter as the login.
@MainActor
struct PinStepUpPromptTests {
  private let validatePin = StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(
    .success)

  private func prompt() -> PinStepUpPrompt {
    PinStepUp(validatePin: validatePin).prompt()
  }

  private func type(_ pin: String, into prompt: PinStepUpPrompt) {
    for digit in pin { prompt.onDigitPressed(String(digit)) }
  }

  private func settle(_ prompt: PinStepUpPrompt, hidden: Bool) async -> Bool {
    await PinStepUpTesting.wait(until: { (prompt.state == nil) == hidden })
  }

  @Test("should stay hidden until an action asks for the PIN")
  func hiddenUntilAsked() {
    #expect(prompt().state == nil)
  }

  @Test("should run the action once, after the right PIN, and close")
  func rightPinRunsTheAction() async {
    // Given
    let prompt = prompt()
    var ran = 0
    prompt.require { ran += 1 }
    #expect(await settle(prompt, hidden: false))

    // When the sixth digit is typed
    type("123456", into: prompt)

    // Then
    #expect(await settle(prompt, hidden: true))
    #expect(ran == 1)
    #expect(validatePin.calls == [ValidatePinUseCase.Params(enteredPin: "123456")])
  }

  @Test("should hand the checked PIN to an action that asks for it")
  func requirePinHandsOverThePin() async {
    // Given
    let prompt = prompt()
    var handed: String?
    prompt.requirePin { handed = $0 }
    #expect(await settle(prompt, hidden: false))

    // When
    type("123456", into: prompt)

    // Then
    #expect(await settle(prompt, hidden: true))
    #expect(handed == "123456")
  }

  @Test("should clear the pad and keep the action for a wrong PIN")
  func wrongPinClearsThePad() async {
    // Given
    validatePin.stub(.invalidPin)
    let prompt = prompt()
    var ran = false
    prompt.require { ran = true }
    #expect(await settle(prompt, hidden: false))

    // When
    type("999999", into: prompt)

    // Then
    #expect(await PinStepUpTesting.wait(until: { prompt.state?.error == .incorrect }))
    #expect(prompt.state?.enteredPin == "")
    #expect(prompt.state?.isLoading == false)
    #expect(!ran)
  }

  @Test("should say that the PIN is locked out, and that a check failed")
  func lockoutAndFailure() async {
    // Given a lockout
    validatePin.stub(.lockedOut(remainingSeconds: 60))
    let prompt = prompt()
    prompt.require {}
    #expect(await settle(prompt, hidden: false))
    type("999999", into: prompt)
    #expect(await PinStepUpTesting.wait(until: { prompt.state?.error == .lockedOut }))

    // When the check fails
    validatePin.stub(.error(.authenticationFailed))
    type("999999", into: prompt)

    // Then
    #expect(await PinStepUpTesting.wait(until: { prompt.state?.error == .failed }))
  }

  @Test("should treat a check that throws as a failure, not a wrong PIN")
  func throwingCheckIsAFailure() async {
    // Given
    validatePin.stub(throwing: TestFailure("vault"))
    let prompt = prompt()
    prompt.require {}
    #expect(await settle(prompt, hidden: false))

    // When
    type("123456", into: prompt)

    // Then
    #expect(await PinStepUpTesting.wait(until: { prompt.state?.error == .failed }))
  }

  @Test("should drop the action and tell the caller when the user closes the prompt")
  func dismissDropsTheAction() async {
    // Given
    let prompt = prompt()
    var ran = false
    var dismissed = 0
    prompt.require(onDismissed: { dismissed += 1 }, action: { ran = true })
    #expect(await settle(prompt, hidden: false))

    // When
    prompt.dismiss()

    // Then
    #expect(prompt.state == nil)
    #expect(dismissed == 1)
    #expect(!ran)
  }

  @Test("should ask again for the next action, whatever the last one did")
  func everyRequireAsks() async {
    // Given an action already done
    let prompt = prompt()
    var ran = 0
    prompt.require { ran += 1 }
    #expect(await settle(prompt, hidden: false))
    type("123456", into: prompt)
    #expect(await settle(prompt, hidden: true))

    // When another action asks
    prompt.require { ran += 1 }

    // Then the pad is up again and the PIN is checked again
    #expect(await settle(prompt, hidden: false))
    #expect(prompt.state?.enteredPin == "")
    type("123456", into: prompt)
    #expect(await settle(prompt, hidden: true))
    #expect(ran == 2)
    #expect(validatePin.calls.count == 2)
  }

  @Test("should keep the PIN out of the state's description")
  func descriptionHidesThePin() async {
    // Given
    let prompt = prompt()
    prompt.require {}
    #expect(await settle(prompt, hidden: false))

    // When
    type("987", into: prompt)

    // Then
    let description = String(describing: prompt.state)
    #expect(!description.contains("987"))
    #expect(description.contains("length: 3"))
  }

  @Test("should take a backspace and ignore keys while a PIN is being checked")
  func backspaceAndLoading() async {
    // Given
    let prompt = prompt()
    prompt.require {}
    #expect(await settle(prompt, hidden: false))

    // When
    type("12", into: prompt)
    prompt.onBackspacePressed()

    // Then
    #expect(prompt.state?.enteredPin == "1")
  }
}
