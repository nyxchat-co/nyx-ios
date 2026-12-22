import NyxDesignSystem
import NyxDomain
import Observation

/// The three keypad passes that make up a PIN change.
public enum ChangePinStep: String, Sendable, Hashable, CaseIterable {
  /// Prove you are the current owner.
  case verifyCurrent = "VERIFY_CURRENT"
  /// Pick the replacement.
  case enterNew = "ENTER_NEW"
  /// Type the replacement again.
  case confirmNew = "CONFIRM_NEW"
}

/// Why the last attempt was rejected, which the screen says in its own string: nyx-android's
/// `ChangePinError`.
public enum ChangePinError: String, Sendable, Hashable, CaseIterable {
  case incorrectCurrent = "INCORRECT_CURRENT"
  case mismatch = "MISMATCH"
  case sameAsCurrent = "SAME_AS_CURRENT"
  case invalid = "INVALID"
  case lockedOut = "LOCKED_OUT"
  case failed = "FAILED"
}

/// What the change-PIN screen shows: nyx-android's `ChangePinUiState`. The descriptions leave
/// the digits typed out.
public struct ChangePinUiState: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var step: ChangePinStep
  public var enteredPin: String
  public var isLoading: Bool
  public var error: ChangePinError?
  public var shouldShake: Bool
  public var shouldVibrate: Bool

  public init(
    step: ChangePinStep = .verifyCurrent,
    enteredPin: String = "",
    isLoading: Bool = false,
    error: ChangePinError? = nil,
    shouldShake: Bool = false,
    shouldVibrate: Bool = false
  ) {
    self.step = step
    self.enteredPin = enteredPin
    self.isLoading = isLoading
    self.error = error
    self.shouldShake = shouldShake
    self.shouldVibrate = shouldVibrate
  }

  public var isError: Bool { error != nil }

  /// The state with the digits typed as their count only.
  public var description: String {
    "ChangePinUiState(step: \(step.rawValue), enteredPin: \(enteredPin.utf16.count) digits, "
      + "isLoading: \(isLoading), error: \(error?.rawValue ?? "nil"))"
  }

  public var debugDescription: String { description }
}

/// The one-shot outcomes of the change-PIN flow.
public enum ChangePinEvent: Sendable, Hashable {
  /// The new PIN is stored; leave the screen. `duressPinCleared` is true when a duress PIN was set:
  /// a PIN change always turns it off, and the screen says so before it leaves.
  case completed(duressPinCleared: Bool)
}

/// The Settings "Change PIN" flow.
///
/// Three passes over the same keypad: verify the current PIN, enter a new one, confirm it.
///
/// The current PIN is checked twice on purpose. `ValidatePinUseCase` runs first, so the flow
/// cannot be entered without the current secret, and because it is the path that counts failed
/// attempts: guessing the current PIN here meets the same lockout as the login screen.
/// `ChangePinUseCase` checks it again as it writes, closing the gap between "verified" and
/// "written", which lasts as long as the user takes to type.
///
/// The current PIN and the pending new one are held in private properties, never in
/// `ChangePinUiState`, which the screen reads and a state dump could capture. `clearSecrets()`
/// drops them as soon as the flow ends or the view model is cleared. A Swift string cannot be
/// zeroed either, so dropping it shortens how long it is reachable, as on Android.
///
/// Android launches each job on `Dispatchers.Main.immediate`, which runs it up to its first
/// suspension inside the key press that started it, so `isLoading` is set before the next press
/// is read. A `Task` starts a main-actor turn later, so each job's part before its first wait
/// (`isLoading`, the rejection's flags) runs here before the job is launched; a key pressed right
/// after the sixth digit then meets the same guard as on Android.
@MainActor
@Observable
public final class ChangePinViewModel: BaseViewModel {
  /// Long enough for the shake to read before the digits reset.
  static let errorResetDelay = Duration.milliseconds(500)

  public private(set) var state = ChangePinUiState()

  private let validatePinUseCase: any UseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>
  private let changePinUseCase: any UseCase<ChangePinUseCase.Params, ChangePinUseCase.Result>
  private let clock: any Clock<Duration>
  private let eventSource = ViewModelEvents<ChangePinEvent>()

  /// The verified current PIN, kept out of `state` on purpose.
  @ObservationIgnored private var currentPin: String?

  /// The new PIN between the enter and confirm passes.
  @ObservationIgnored private var pendingNewPin: String?

  /// `clock` times the pause before a rejected entry resets.
  public init(
    validatePinUseCase: any UseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>,
    changePinUseCase: any UseCase<ChangePinUseCase.Params, ChangePinUseCase.Result>,
    globalErrorHandler: (any ErrorHandler)? = nil,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.validatePinUseCase = validatePinUseCase
    self.changePinUseCase = changePinUseCase
    self.clock = clock
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// The flow's one-shot outcomes. Each read subscribes anew; an event sent with no subscriber is
  /// dropped, as Android's shared flow drops it.
  public var events: AsyncStream<ChangePinEvent> { eventSource.stream }

  /// A digit of the keypad. A PIN is final at its sixth digit.
  public func onDigitPressed(_ digit: String) {
    let current = state
    if current.isLoading || current.enteredPin.utf16.count >= PinPolicy.length { return }

    let entered = current.enteredPin + digit
    state.enteredPin = entered
    state.error = nil

    if entered.utf16.count == PinPolicy.length {
      onPinComplete(entered)
    }
  }

  public func onBackspacePressed() {
    if state.isLoading || state.enteredPin.isEmpty { return }
    state.enteredPin = String(decoding: state.enteredPin.utf16.dropLast(), as: UTF16.self)
    state.error = nil
  }

  public func onShakeHandled() {
    state.shouldShake = false
  }

  public func onVibrateHandled() {
    state.shouldVibrate = false
  }

  /// Drops the held PINs when the screen leaves for good: Android's `onCleared()`, which its test
  /// calls directly to see the secrets go.
  override public func onCleared() {
    clearSecrets()
    super.onCleared()
  }

  private func onPinComplete(_ pin: String) {
    switch state.step {
    case .verifyCurrent:
      verifyCurrentPin(pin)
    case .enterNew:
      pendingNewPin = pin
      launchWithErrorHandling { [self] in
        // Let the sixth mark finish filling before the screen moves on
        try await clock.sleep(for: pinMarkFillDuration)
        if state.step == .enterNew, state.enteredPin == pin {
          state.step = .confirmNew
          state.enteredPin = ""
          state.error = nil
        }
      }
    case .confirmNew:
      confirmNewPin(pin)
    }
  }

  private func verifyCurrentPin(_ pin: String) {
    // Before the job: Android sets it inside the press (`Dispatchers.Main.immediate`).
    state.isLoading = true
    launchWithErrorHandling { [self] in
      switch try await validatePinUseCase(ValidatePinUseCase.Params(enteredPin: pin)) {
      case .success:
        currentPin = pin
        state.isLoading = false
        state.step = .enterNew
        state.enteredPin = ""
        state.error = nil
      case .invalidPin:
        try await rejectAndReset(.incorrectCurrent)
      case .lockedOut:
        try await rejectAndReset(.lockedOut)
      case .error:
        // The use case keeps the cause to itself on purpose; say the generic failure rather than
        // invent a reason.
        try await rejectAndReset(.failed)
      }
    }
  }

  private func confirmNewPin(_ pin: String) {
    guard let newPin = pendingNewPin, let existing = currentPin else {
      // Cannot happen: both are set before the confirm pass is reachable. Start over rather than
      // write anything from a half-known state.
      launchWithErrorHandling { [self] in try await restart(.failed) }
      return
    }

    if !pin.utf16.elementsEqual(newPin.utf16) {
      // Back to the enter pass, not to the verify one: the current PIN is still verified, and
      // typing it again would be busywork.
      signalRejection(.mismatch)
      launchWithErrorHandling { [self] in
        try await clock.sleep(for: Self.errorResetDelay)
        pendingNewPin = nil
        state.step = .enterNew
        state.enteredPin = ""
        state.error = nil
        state.shouldShake = false
      }
      return
    }

    state.isLoading = true
    launchWithErrorHandling { [self] in
      switch try await changePinUseCase(
        ChangePinUseCase.Params(currentPin: existing, newPin: newPin))
      {
      case .success(let duressPinCleared):
        clearSecrets()
        state.isLoading = false
        state.enteredPin = ""
        state.error = nil
        eventSource.send(.completed(duressPinCleared: duressPinCleared))
      case .sameAsCurrentPin:
        pendingNewPin = nil
        try await backToEnterNew(.sameAsCurrent)
      case .invalidNewPin:
        pendingNewPin = nil
        try await backToEnterNew(.invalid)
      case .incorrectCurrentPin:
        // The current PIN stopped matching between the check and the write: start over.
        try await restart(.incorrectCurrent)
      case .error:
        try await restart(.failed)
      }
    }
  }

  /// Back to the new-PIN pass. The message stays up until the next digit, so a refused PIN does
  /// not return to an empty keypad with no word of why.
  private func backToEnterNew(_ error: ChangePinError) async throws {
    signalRejection(error)
    try await clock.sleep(for: Self.errorResetDelay)
    state.isLoading = false
    state.step = .enterNew
    state.enteredPin = ""
    state.shouldShake = false
  }

  private func restart(_ error: ChangePinError) async throws {
    clearSecrets()
    signalRejection(error)
    try await clock.sleep(for: Self.errorResetDelay)
    state = ChangePinUiState(step: .verifyCurrent, error: error)
  }

  private func rejectAndReset(_ error: ChangePinError) async throws {
    signalRejection(error)
    try await clock.sleep(for: Self.errorResetDelay)
    state.isLoading = false
    state.enteredPin = ""
    state.shouldShake = false
  }

  private func signalRejection(_ error: ChangePinError) {
    state.isLoading = false
    state.error = error
    state.shouldShake = true
    state.shouldVibrate = true
  }

  /// Drops both PINs.
  private func clearSecrets() {
    currentPin = nil
    pendingNewPin = nil
  }
}
