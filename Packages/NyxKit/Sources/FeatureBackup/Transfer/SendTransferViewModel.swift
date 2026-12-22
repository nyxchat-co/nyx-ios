import NyxDesignSystem
import NyxDomain
import Observation

/// The screen's side of "Transfer to a new phone": nyx-android's `SendTransferViewModel`. The
/// transfer itself is `SendTransferRun`, which the app container keeps; this view model shows its
/// state and forwards the taps, so clearing the screen (the app lock does) ends nothing.
@MainActor
@Observable
public final class SendTransferViewModel: BaseViewModel {
  /// The PIN prompt that stands in front of the start; the screen shows it.
  public let stepUp: PinStepUpPrompt

  @ObservationIgnored private let run: SendTransferRun
  @ObservationIgnored private let closeOpenWhistles: CloseOpenWhistlesUseCase

  public init(
    run: SendTransferRun,
    closeOpenWhistles: CloseOpenWhistlesUseCase,
    pinStepUp: PinStepUp,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.run = run
    self.closeOpenWhistles = closeOpenWhistles
    self.stepUp = pinStepUp.prompt()
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
  }

  public var state: SendTransferUiState { run.state }

  /// The user tapped Start. The transfer hands the new phone every key, so the PIN is asked again
  /// first (`stepUp`), however fresh the unlock is; the transfer starts on the right PIN.
  public func onStartClicked() {
    guard case .explainer = run.state.phase else { return }
    stepUp.require { [weak self] in
      guard let self else { return }
      run.start(closeOpenWhistles: closeOpenWhistles)
    }
  }

  public func onDigitsEntered(_ digits: String) { run.enterDigits(digits) }

  public func onCancelClicked() { run.cancel() }

  public func onTryAgain() { run.tryAgain() }

  public func onRetryErase() { run.retryErase() }

  /// The screen has shown how the transfer ended.
  public func onOutcomeShown() { run.markSeen() }

  public override func onCleared() {
    stepUp.dismiss()
    run.screenGone()
  }
}
