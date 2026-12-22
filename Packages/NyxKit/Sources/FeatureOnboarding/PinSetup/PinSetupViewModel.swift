import NyxDesignSystem
import NyxDomain
import Observation

/// What the onboarding PIN screen shows.
///
/// `currentPin` and `confirmPin` hold the digits typed, as on Android, until a mismatch resets the
/// entry or the screen goes away; the descriptions of the state leave them out, so a log or a
/// debugger summary never shows them.
public struct PinSetupUiState: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var isLoading: Bool
  /// True once the PIN is stored, until the screen has moved on to biometrics
  /// (`PinSetupViewModel.onNavigationHandled()`).
  public var pinSaved: Bool
  /// The PIN matched its confirmation and could not be stored. Set with `isError`, it tells that
  /// apart from a mismatch: the person typed the PIN right, and the screen says the save failed.
  public var saveFailed: Bool
  public var currentPin: String
  public var confirmPin: String
  public var isConfirmationStep: Bool
  public var isError: Bool
  public var shouldTriggerShakeAnimation: Bool
  public var shouldTriggerHapticFeedback: Bool

  public init(
    isLoading: Bool = false,
    pinSaved: Bool = false,
    saveFailed: Bool = false,
    currentPin: String = "",
    confirmPin: String = "",
    isConfirmationStep: Bool = false,
    isError: Bool = false,
    shouldTriggerShakeAnimation: Bool = false,
    shouldTriggerHapticFeedback: Bool = false
  ) {
    self.isLoading = isLoading
    self.pinSaved = pinSaved
    self.saveFailed = saveFailed
    self.currentPin = currentPin
    self.confirmPin = confirmPin
    self.isConfirmationStep = isConfirmationStep
    self.isError = isError
    self.shouldTriggerShakeAnimation = shouldTriggerShakeAnimation
    self.shouldTriggerHapticFeedback = shouldTriggerHapticFeedback
  }

  /// The PIN being typed on this pass: the first, or its confirmation.
  public var enteredPin: String { isConfirmationStep ? confirmPin : currentPin }

  /// The state with the PINs as their lengths only.
  public var description: String {
    "PinSetupUiState(isLoading: \(isLoading), pinSaved: \(pinSaved), "
      + "currentPin: \(currentPin.utf16.count) digits, confirmPin: \(confirmPin.utf16.count) digits, "
      + "isConfirmationStep: \(isConfirmationStep), isError: \(isError))"
  }

  public var debugDescription: String { description }
}

/// The onboarding PIN screen's logic.
///
/// The PIN is typed twice, as six digits. A second entry that matches is checked
/// (`ValidationRules.validatePin`) and stored through `SetupPinUseCase` after a pause of half a
/// second; one that does not shakes the dots and starts the entry over after the same pause.
@MainActor
@Observable
public final class PinSetupViewModel: BaseViewModel {
  /// The pause before the PIN is saved, and before a mismatch starts over.
  static let feedbackDelay = Duration.milliseconds(500)
  public private(set) var state = PinSetupUiState()
  /// The progress of storing the PIN.
  public private(set) var savePinState: OperationState<Void> = .idle

  private let setupPinUseCase: any UseCase<SetupPinUseCase.Params, SetupPinUseCase.Result>
  private let recoverInterruptedRestore: RecoverInterruptedRestoreUseCase
  private let clock: any Clock<Duration>

  /// `clock` times the half-second pauses.
  public init(
    setupPinUseCase: any UseCase<SetupPinUseCase.Params, SetupPinUseCase.Result>,
    recoverInterruptedRestore: RecoverInterruptedRestoreUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.setupPinUseCase = setupPinUseCase
    self.recoverInterruptedRestore = recoverInterruptedRestore
    self.clock = clock
    super.init(logCategory: .onboarding, globalErrorHandler: globalErrorHandler)
  }

  /// Adds `digit` to the PIN being typed. The first PIN moves on to its confirmation at its sixth
  /// digit, and the confirmation is compared at its sixth.
  public func onDigitPressed(_ digit: String) {
    clearSaveFailure()
    let currentState = state

    if currentState.isConfirmationStep {
      if currentState.confirmPin.utf16.count < PinPolicy.length {
        let newConfirmPin = currentState.confirmPin + digit
        state.confirmPin = newConfirmPin

        if newConfirmPin.utf16.count == PinPolicy.length {
          handleConfirmationComplete()
        }
      }
    } else {
      if currentState.currentPin.utf16.count < PinPolicy.length {
        let newPin = currentState.currentPin + digit
        state.currentPin = newPin

        if newPin.utf16.count == PinPolicy.length {
          launchWithErrorHandling { [self] in
            // Let the sixth mark finish filling before the screen moves on
            try await clock.sleep(for: pinMarkFillDuration)
            if !state.isConfirmationStep, state.currentPin == newPin {
              state.isConfirmationStep = true
            }
          }
        }
      }
    }
  }

  /// Removes the last digit of the entry being typed.
  public func onBackspacePressed() {
    clearSaveFailure()
    if state.isConfirmationStep {
      if !state.confirmPin.isEmpty {
        state.confirmPin = Self.droppingLast(state.confirmPin)
      }
    } else {
      if !state.currentPin.isEmpty {
        state.currentPin = Self.droppingLast(state.currentPin)
      }
    }
  }

  /// The back arrow: from the confirmation the entry starts over on the first PIN; from the first
  /// PIN it leaves the step, which the caller does, so this returns false there.
  public func onBackPressed() -> Bool {
    guard state.isConfirmationStep else { return false }
    resetPinEntry()
    return true
  }

  /// The shake has played.
  public func onShakeAnimationHandled() {
    state.shouldTriggerShakeAnimation = false
  }

  /// The haptic has played.
  public func onHapticFeedbackHandled() {
    state.shouldTriggerHapticFeedback = false
  }

  /// Resets `pinSaved` once the screen has moved on to biometrics. The screen stays in the
  /// navigation stack under the onboarding steps after it, and draws again as they change, so a
  /// `pinSaved` left true would move it on a second time.
  public func onNavigationHandled() {
    state.pinSaved = false
  }

  /// Clears the error, the screen's and the base's.
  public func clearUiError() {
    clearError()
    state.saveFailed = false
    state.isError = false
  }

  /// Compares the two entries once the confirmation is complete.
  private func handleConfirmationComplete() {
    launchWithErrorHandling { [self] in
      let currentState = state

      if currentState.confirmPin.utf16.elementsEqual(currentState.currentPin.utf16) {
        // The entries match: save the PIN after a moment of feedback.
        state.isError = false
        try await clock.sleep(for: Self.feedbackDelay)
        // A backspace or the back arrow during the pause withdraws the confirmation
        guard state.isConfirmationStep,
          state.confirmPin.utf16.elementsEqual(currentState.confirmPin.utf16)
        else {
          state.isError = false
          return
        }
        savePin(currentState.currentPin)
      } else {
        // They do not: shake, then start over once the shake has played.
        state.isError = true
        state.shouldTriggerShakeAnimation = true
        state.shouldTriggerHapticFeedback = true

        try await clock.sleep(for: Self.feedbackDelay)
        resetPinEntry()
      }
    }
  }

  /// Starts the entry over after a mismatch, both PINs dropped.
  private func resetPinEntry() {
    state.currentPin = ""
    state.confirmPin = ""
    state.isConfirmationStep = false
    state.isError = false
    state.shouldTriggerShakeAnimation = false
    state.shouldTriggerHapticFeedback = false
  }

  /// Checks `pin` and stores it through the use case. A save that fails keeps the first PIN,
  /// empties the confirmation and says so (`PinSetupUiState.saveFailed`): typing the confirmation
  /// again tries the save again.
  private func savePin(_ pin: String) {
    if case .invalid(let error) = ValidationRules.validatePin(pin) {
      handleError(error)
      resetPinEntry()
      return
    }

    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      state.isLoading = true
      state.saveFailed = false
      savePinState = .loading

      do {
        switch try await setupPinUseCase(SetupPinUseCase.Params(pin: pin)) {
        case .success:
          // The PIN opened the key gate: wipe what an interrupted restore left behind before
          // onboarding goes on. It never throws and never blocks the PIN.
          try await recoverInterruptedRestore()
          state.isLoading = false
          state.pinSaved = true
          savePinState = .success(())
        case .error(let message):
          markSaveFailed(.error(message: message))
        }
      } catch let cancellation as CancellationError {
        // The screen went away; nothing to show.
        throw cancellation
      } catch {
        markSaveFailed(.error(message: throwableMessage(error) ?? "Failed to save PIN"))
        throw error
      }
    }
  }

  private func markSaveFailed(_ failure: OperationState<Void>) {
    state.isLoading = false
    state.isError = true
    state.saveFailed = true
    state.confirmPin = ""
    savePinState = failure
  }

  /// The next input after a failed save starts a new try: the message goes.
  private func clearSaveFailure() {
    guard state.saveFailed else { return }
    state.saveFailed = false
    state.isError = false
  }

  /// `text` without its last UTF-16 code unit, Kotlin's `dropLast(1)`; a digit is one code unit.
  private static func droppingLast(_ text: String) -> String {
    String(decoding: text.utf16.dropLast(), as: UTF16.self)
  }
}
