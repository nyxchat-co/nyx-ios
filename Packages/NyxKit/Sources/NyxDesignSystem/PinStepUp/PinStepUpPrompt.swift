import NyxDomain
import Observation

/// Why the last PIN typed at a step-up prompt did not open it.
public enum PinStepUpError: String, Sendable, Hashable, CaseIterable {
  case incorrect = "INCORRECT"
  case lockedOut = "LOCKED_OUT"
  case failed = "FAILED"
}

/// What the step-up prompt shows: nyx-android's `PinStepUpUiState`. The PIN typed so far stays out
/// of the descriptions.
public struct PinStepUpUiState: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var enteredPin: String
  public var isLoading: Bool
  public var error: PinStepUpError?

  public init(
    enteredPin: String = "", isLoading: Bool = false, error: PinStepUpError? = nil
  ) {
    self.enteredPin = enteredPin
    self.isLoading = isLoading
    self.error = error
  }

  public var canSubmit: Bool { !isLoading && enteredPin.utf16.count >= PinPolicy.length }

  public var description: String {
    "PinStepUpUiState(length: \(enteredPin.utf16.count), "
      + "isLoading: \(isLoading), error: \(error?.rawValue ?? "nil"))"
  }

  public var debugDescription: String { description }
}

/// The PIN re-entry that stands in front of an action that hands the keys to someone else: a backup
/// file, a transfer to another phone, biometrics. Anyone who briefly holds an unlocked phone has
/// the session, so the session is not enough; the PIN has to be typed again for each action.
/// Nyx-android's `PinStepUp`.
///
/// Nothing about the unlock counts toward it: not a PIN typed a second ago at the login, not an
/// earlier step-up. Every `PinStepUpPrompt.require(onDismissed:action:)` asks, and the action runs
/// only when the PIN is checked right. The check is `ValidatePinUseCase`, the one the login and the
/// change-PIN flow use, so every wrong PIN counts toward the same attempt counter and lockout.
public struct PinStepUp: Sendable {
  private let validatePin: any UseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>

  public init(validatePin: any UseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>) {
    self.validatePin = validatePin
  }

  /// A prompt for one screen's view model.
  @MainActor
  public func prompt() -> PinStepUpPrompt {
    PinStepUpPrompt(validatePin: validatePin)
  }
}

/// The state of one step-up prompt: hidden (`state` nil) until `require(onDismissed:action:)` asks,
/// then the PIN pad until the PIN is right or the user dismisses it. Nyx-android's
/// `PinStepUpPrompt`.
@MainActor
@Observable
public final class PinStepUpPrompt {
  public private(set) var state: PinStepUpUiState?

  @ObservationIgnored private let validatePin:
    any UseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>
  @ObservationIgnored private var pending: (@MainActor (String) -> Void)?
  @ObservationIgnored private var onDismissed: (@MainActor () -> Void)?
  @ObservationIgnored private var job: Task<Void, Never>?

  public init(validatePin: any UseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>) {
    self.validatePin = validatePin
  }

  /// Shows the prompt. When the PIN typed in it is right, the prompt closes and `action` runs once;
  /// `onDismissed` runs when the user closes the prompt without it.
  public func require(
    onDismissed: @escaping @MainActor () -> Void = {}, action: @escaping @MainActor () -> Void
  ) {
    requirePin(onDismissed: onDismissed) { _ in action() }
  }

  /// Like `require(onDismissed:action:)`, and `action` is handed the PIN that was checked, for an
  /// action that has to present it again (the vault re-verifies the PIN at each write). The caller
  /// keeps it out of UI state, navigation arguments and logs, and drops it as soon as it can.
  public func requirePin(
    onDismissed: @escaping @MainActor () -> Void = {},
    action: @escaping @MainActor (String) -> Void
  ) {
    job?.cancel()
    pending = action
    self.onDismissed = onDismissed
    state = PinStepUpUiState()
  }

  public func onDigitPressed(_ digit: String) {
    guard var current = state, !current.isLoading, current.enteredPin.utf16.count < PinPolicy.length
    else { return }
    current.enteredPin += digit
    current.error = nil
    state = current
    if current.enteredPin.utf16.count == PinPolicy.length {
      onSubmit()
    }
  }

  public func onBackspacePressed() {
    guard var current = state, !current.isLoading, !current.enteredPin.isEmpty else { return }
    current.enteredPin = String(decoding: current.enteredPin.utf16.dropLast(), as: UTF16.self)
    current.error = nil
    state = current
  }

  /// Checks the PIN typed. A right one closes the prompt and runs the action, a wrong one clears
  /// the pad.
  public func onSubmit() {
    guard var current = state, current.canSubmit else { return }
    let entered = current.enteredPin
    current.isLoading = true
    current.error = nil
    state = current
    let validatePin = validatePin
    job = Task { [weak self] in
      let result: ValidatePinUseCase.Result
      do {
        result = try await validatePin(ValidatePinUseCase.Params(enteredPin: entered))
      } catch is CancellationError {
        return
      } catch {
        result = .error(.validationError)
      }
      guard !Task.isCancelled, let self else { return }
      switch result {
      case .success:
        let action = pending
        pending = nil
        onDismissed = nil
        state = nil
        action?(entered)
      case .invalidPin: reject(.incorrect)
      case .lockedOut: reject(.lockedOut)
      case .error: reject(.failed)
      }
    }
  }

  /// The user closed the prompt: the action is dropped.
  public func dismiss() {
    job?.cancel()
    pending = nil
    let dismissed = onDismissed
    onDismissed = nil
    state = nil
    dismissed?()
  }

  private func reject(_ error: PinStepUpError) {
    guard var current = state else { return }
    current.enteredPin = ""
    current.isLoading = false
    current.error = error
    state = current
  }
}
