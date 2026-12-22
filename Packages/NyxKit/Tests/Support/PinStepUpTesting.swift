import NyxDesignSystem
import NyxDomain

/// The PIN step-up in front of a backup, a transfer, biometrics and the duress PIN screen, for the
/// view models' tests: a step-up whose PIN check accepts what is typed, and the typing of it.
@MainActor
public enum PinStepUpTesting {
  /// The PIN `pass(_:)` types.
  public static let pin = "123456"

  /// A step-up over `validate`, which accepts every PIN.
  public static func stepUp(
    validate: StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result> =
      StubUseCase(.success)
  ) -> PinStepUp {
    PinStepUp(validatePin: validate)
  }

  /// Waits for the prompt to open, types `pin` into it and waits for it to close, as the user
  /// would. Returns whether it opened and closed within a second each.
  @discardableResult
  public static func pass(_ prompt: PinStepUpPrompt) async -> Bool {
    guard await wait(until: { prompt.state != nil }) else { return false }
    for digit in pin { prompt.onDigitPressed(String(digit)) }
    return await wait(until: { prompt.state == nil })
  }

  /// Waits for `condition`, in 5 ms steps up to a second.
  public static func wait(until condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }
}
