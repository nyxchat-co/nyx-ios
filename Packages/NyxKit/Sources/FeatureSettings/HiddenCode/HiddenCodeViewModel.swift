import NyxDesignSystem
import NyxDomain
import Observation

/// What the secret code screen shows: nyx-android's `HiddenCodeUiState`. `unlocked` is false until
/// the PIN step-up has passed, and the screen draws nothing else until then. The code itself is
/// never part of it.
public struct HiddenCodeUiState: Sendable, Hashable {
  public var unlocked: Bool
  /// A code is set already; saving replaces it.
  public var isSet: Bool
  public var error: SecretCodeError?
  public var isSaving: Bool

  public init(
    unlocked: Bool = false, isSet: Bool = false, error: SecretCodeError? = nil,
    isSaving: Bool = false
  ) {
    self.unlocked = unlocked
    self.isSet = isSet
    self.error = error
    self.isSaving = isSaving
  }
}

/// The one-shot outcomes of the secret code screen.
public enum HiddenCodeEvent: Sendable, Hashable {
  /// Leave the screen: the PIN prompt was closed, or the code was saved.
  case close
}

/// Settings, Security, Secret code.
///
/// Opens on the PIN step-up (`stepUp`): the PIN is the authority to set or replace the code. Then
/// it takes the code twice and saves it; hiding a conversation with no code set sets one through
/// the same use case. A code that is set can be removed, which unhides every hidden chat.
@MainActor
@Observable
public final class HiddenCodeViewModel: BaseViewModel {
  public private(set) var state = HiddenCodeUiState()

  /// The PIN prompt this screen opens on.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  private let isHiddenCodeSet: any NoParamsUseCase<Bool>
  private let setHiddenCode: any UseCase<SetHiddenCodeUseCase.Params, Void>
  private let removeHiddenCode: any NoParamsUseCase<Void>
  private let eventSource = ViewModelEvents<HiddenCodeEvent>()
  @ObservationIgnored private var hasAppeared = false

  public init(
    pinStepUp: PinStepUp,
    isHiddenCodeSet: any NoParamsUseCase<Bool>,
    setHiddenCode: any UseCase<SetHiddenCodeUseCase.Params, Void>,
    removeHiddenCode: any NoParamsUseCase<Void>,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    stepUp = pinStepUp.prompt()
    self.isHiddenCodeSet = isHiddenCodeSet
    self.setHiddenCode = setHiddenCode
    self.removeHiddenCode = removeHiddenCode
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot outcomes. Each read subscribes anew; an event sent with no subscriber is
  /// dropped.
  public var events: AsyncStream<HiddenCodeEvent> { eventSource.stream }

  /// The screen has appeared: asks the PIN, the first time.
  public func onScreenAppeared() {
    guard !hasAppeared else { return }
    hasAppeared = true
    stepUp.require(
      onDismissed: { [self] in eventSource.send(.close) },
      action: { [self] in
        launchWithErrorHandling { [self] in
          let isSet: Bool
          do {
            isSet = try await isHiddenCodeSet()
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            isSet = false
          }
          state.unlocked = true
          state.isSet = isSet
        }
      })
  }

  /// Saves the two entries as the secret code, or says why not.
  public func onSubmit(_ code: String, repeat repeated: String) {
    guard state.unlocked, !state.isSaving else { return }
    guard HiddenCodePolicy.isValid(code) else { return fail(.invalid) }
    guard KotlinText.equals(code, repeated) else { return fail(.mismatch) }
    state.isSaving = true
    state.error = nil
    launchWithErrorHandling { [self] in
      do {
        try await setHiddenCode(.init(code: code))
        eventSource.send(.close)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("The secret code was not saved: \(errorTypeName(error))")
        fail(.failed)
      }
    }
  }

  /// The removal was confirmed: the code goes and every hidden chat comes back to the list.
  public func onRemoveConfirmed() {
    guard state.unlocked, state.isSet, !state.isSaving else { return }
    state.isSaving = true
    state.error = nil
    launchWithErrorHandling { [self] in
      do {
        try await removeHiddenCode()
        eventSource.send(.close)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("The secret code was not removed: \(errorTypeName(error))")
        fail(.removeFailed)
      }
    }
  }

  private func fail(_ error: SecretCodeError) {
    state.error = error
    state.isSaving = false
  }
}
