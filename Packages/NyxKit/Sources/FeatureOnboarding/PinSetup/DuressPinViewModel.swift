import NyxDesignSystem
import NyxDomain
import Observation

/// The two passes over the keypad that set a duress PIN.
public enum DuressPinStep: String, Sendable, Hashable, CaseIterable {
  /// Pick the duress PIN.
  case enter = "ENTER"
  /// Type it again.
  case confirm = "CONFIRM"
}

/// Why the last attempt was rejected, which the screen says in its own string: nyx-android's
/// `DuressPinError`.
public enum DuressPinError: String, Sendable, Hashable, CaseIterable {
  case mismatch = "MISMATCH"
  case sameAsPin = "SAME_AS_PIN"
  case invalid = "INVALID"
  case failed = "FAILED"
}

/// What the duress PIN screen shows: nyx-android's `DuressPinUiState`. `unlocked` is false until
/// the PIN step-up has passed, and the screen offers nothing before it. The PINs stay out of it:
/// the descriptions carry lengths only.
public struct DuressPinUiState: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var unlocked: Bool
  /// A duress PIN is set, as the vault says after the step-up.
  public var isSet: Bool
  public var step: DuressPinStep
  public var enteredPin: String
  public var isLoading: Bool
  public var error: DuressPinError?
  public var shouldShake: Bool
  public var shouldVibrate: Bool

  public init(
    unlocked: Bool = false,
    isSet: Bool = false,
    step: DuressPinStep = .enter,
    enteredPin: String = "",
    isLoading: Bool = false,
    error: DuressPinError? = nil,
    shouldShake: Bool = false,
    shouldVibrate: Bool = false
  ) {
    self.unlocked = unlocked
    self.isSet = isSet
    self.step = step
    self.enteredPin = enteredPin
    self.isLoading = isLoading
    self.error = error
    self.shouldShake = shouldShake
    self.shouldVibrate = shouldVibrate
  }

  public var isError: Bool { error != nil }

  public var description: String {
    "DuressPinUiState(unlocked: \(unlocked), isSet: \(isSet), step: \(step.rawValue), "
      + "pinLength: \(enteredPin.utf16.count), isLoading: \(isLoading), "
      + "error: \(error?.rawValue ?? "nil"))"
  }

  public var debugDescription: String { description }
}

/// The one-shot outcomes of the duress PIN screen.
public enum DuressPinEvent: Sendable, Hashable {
  /// The PIN step-up was dismissed: leave the screen.
  case close
}

/// Settings, Security, Duress PIN.
///
/// The screen opens on the PIN step-up (`stepUp`) and offers nothing until it passes. The PIN it
/// checked is kept in a private property, never in `DuressPinUiState`, and presented again at each
/// write (`SetDuressPinUseCase`, `ClearDuressPinUseCase`), where the vault checks it once more. A
/// write the vault refuses for the PIN (it stopped matching, or the attempts are locked out) starts
/// over at the step-up.
///
/// Nothing here knows what a duress PIN does when it is typed: that is the one PIN check's job, on
/// every screen alike.
@MainActor
@Observable
public final class DuressPinViewModel: BaseViewModel {
  /// Long enough for the shake to read before the digits reset.
  static let errorResetDelay = Duration.milliseconds(500)

  public private(set) var state = DuressPinUiState()

  /// The PIN prompt this screen opens on.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  private let getDuressPinStatus: any NoParamsUseCase<Bool>
  private let setDuressPin: any UseCase<SetDuressPinUseCase.Params, SetDuressPinUseCase.Result>
  private let clearDuressPin:
    any UseCase<ClearDuressPinUseCase.Params, ClearDuressPinUseCase.Result>
  private let clock: any Clock<Duration>
  private let eventSource = ViewModelEvents<DuressPinEvent>()

  /// The PIN the step-up checked, kept out of `state` on purpose.
  @ObservationIgnored private var currentPin: String?

  /// The duress PIN between the enter and confirm passes.
  @ObservationIgnored private var pendingPin: String?

  public init(
    pinStepUp: PinStepUp,
    getDuressPinStatus: any NoParamsUseCase<Bool>,
    setDuressPin: any UseCase<SetDuressPinUseCase.Params, SetDuressPinUseCase.Result>,
    clearDuressPin: any UseCase<ClearDuressPinUseCase.Params, ClearDuressPinUseCase.Result>,
    globalErrorHandler: (any ErrorHandler)? = nil,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    stepUp = pinStepUp.prompt()
    self.getDuressPinStatus = getDuressPinStatus
    self.setDuressPin = setDuressPin
    self.clearDuressPin = clearDuressPin
    self.clock = clock
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot outcomes. Each read subscribes anew; an event sent with no subscriber is
  /// dropped.
  public var events: AsyncStream<DuressPinEvent> { eventSource.stream }

  /// The screen appeared: the step-up opens, once. A second call while the screen is open, or
  /// after the step-up passed, changes nothing.
  public func onScreenAppeared() {
    guard !hasAsked else { return }
    hasAsked = true
    askForPin()
  }

  @ObservationIgnored private var hasAsked = false

  private func askForPin() {
    clearSecrets()
    state = DuressPinUiState()
    stepUp.requirePin(
      onDismissed: { [weak self] in self?.eventSource.send(.close) },
      action: { [weak self] pin in
        guard let self else { return }
        currentPin = pin
        launchWithErrorHandling { [self] in
          let isSet = try await getDuressPinStatus()
          state = DuressPinUiState(unlocked: true, isSet: isSet)
        }
      })
  }

  /// A digit of the keypad. A PIN is final at its sixth digit.
  public func onDigitPressed(_ digit: String) {
    let current = state
    guard current.unlocked, !current.isLoading, current.enteredPin.utf16.count < PinPolicy.length
    else { return }

    let entered = current.enteredPin + digit
    state.enteredPin = entered
    state.error = nil

    if entered.utf16.count == PinPolicy.length {
      onPinComplete(entered)
    }
  }

  public func onBackspacePressed() {
    guard state.unlocked, !state.isLoading, !state.enteredPin.isEmpty else { return }
    state.enteredPin = String(decoding: state.enteredPin.utf16.dropLast(), as: UTF16.self)
    state.error = nil
  }

  public func onShakeHandled() {
    state.shouldShake = false
  }

  public func onVibrateHandled() {
    state.shouldVibrate = false
  }

  /// "Turn off": the duress PIN is removed, after the vault checks the PIN of the step-up once
  /// more.
  public func onTurnOffClicked() {
    guard state.unlocked, state.isSet, !state.isLoading, let existing = currentPin else { return }
    state.isLoading = true
    launchWithErrorHandling { [self] in
      switch try await clearDuressPin(ClearDuressPinUseCase.Params(currentPin: existing)) {
      case .success:
        state.isLoading = false
        state.isSet = false
      case .incorrectCurrentPin:
        askForPin()
      case .error:
        try await rejectAndReset(.failed)
      }
    }
  }

  /// Drops both PINs and the step-up when the screen leaves for good.
  override public func onCleared() {
    clearSecrets()
    stepUp.dismiss()
    super.onCleared()
  }

  private func onPinComplete(_ pin: String) {
    switch state.step {
    case .enter:
      pendingPin = pin
      launchWithErrorHandling { [self] in
        // Let the sixth mark finish filling before the screen moves on
        try await clock.sleep(for: pinMarkFillDuration)
        if state.step == .enter, state.enteredPin == pin {
          state.step = .confirm
          state.enteredPin = ""
          state.error = nil
        }
      }
    case .confirm:
      confirm(pin)
    }
  }

  private func confirm(_ pin: String) {
    guard let duressPin = pendingPin, let existing = currentPin else {
      // Cannot happen: both are set before the confirm pass is reachable. Start over rather than
      // write anything from a half-known state.
      askForPin()
      return
    }

    if !pin.utf16.elementsEqual(duressPin.utf16) {
      signalRejection(.mismatch)
      launchWithErrorHandling { [self] in
        try await clock.sleep(for: Self.errorResetDelay)
        backToEnter()
      }
      return
    }

    state.isLoading = true
    launchWithErrorHandling { [self] in
      switch try await setDuressPin(
        SetDuressPinUseCase.Params(currentPin: existing, duressPin: duressPin))
      {
      case .success:
        pendingPin = nil
        state.isLoading = false
        state.isSet = true
        state.step = .enter
        state.enteredPin = ""
        state.error = nil
      case .sameAsPin: try await rejectAndBackToEnter(.sameAsPin)
      case .invalidPin: try await rejectAndBackToEnter(.invalid)
      // The PIN of the step-up stopped matching, or the attempts are locked out: ask again.
      case .incorrectCurrentPin: askForPin()
      case .error: try await rejectAndBackToEnter(.failed)
      }
    }
  }

  private func rejectAndBackToEnter(_ error: DuressPinError) async throws {
    signalRejection(error)
    try await clock.sleep(for: Self.errorResetDelay)
    backToEnter()
  }

  private func backToEnter() {
    pendingPin = nil
    state.isLoading = false
    state.step = .enter
    state.enteredPin = ""
    state.error = nil
    state.shouldShake = false
  }

  private func rejectAndReset(_ error: DuressPinError) async throws {
    signalRejection(error)
    try await clock.sleep(for: Self.errorResetDelay)
    state.isLoading = false
    state.enteredPin = ""
    state.error = nil
    state.shouldShake = false
  }

  private func signalRejection(_ error: DuressPinError) {
    state.isLoading = false
    state.error = error
    state.shouldShake = true
    state.shouldVibrate = true
  }

  private func clearSecrets() {
    currentPin = nil
    pendingPin = nil
  }
}
