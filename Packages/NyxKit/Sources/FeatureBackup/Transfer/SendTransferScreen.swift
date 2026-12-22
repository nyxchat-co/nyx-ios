import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// Settings, Backup and transfer, Transfer to a new phone: the old phone's side, as nyx-android's
/// `SendTransferScreen`.
///
/// "Back" is the arrow of the explainer and of a failure; while the code is shown or asked for it
/// cancels the transfer, and once data moves the screen cannot be left. A failure that is not the erase offers the
/// backup file instead: `onUseFile` opens Create backup in place of this screen.
public struct SendTransferScreen: View {
  /// The six digits the new phone shows.
  static let digitsLength = 6
  /// The QR's side, 260 dp.
  static let qrSide: CGFloat = .ui(260)

  @State private var viewModel: SendTransferViewModel
  @State private var digits = ""
  private let onBack: () -> Void
  private let onUseFile: () -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase

  public init(
    viewModel: SendTransferViewModel,
    onBack: @escaping () -> Void,
    onUseFile: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
    self.onUseFile = onUseFile
  }

  public var body: some View {
    let phase = viewModel.state.phase
    BackupScaffold(
      title: L10n.string(.transferSendTitle),
      onBack: Self.back(from: phase, leave: onBack, cancel: viewModel.onCancelClicked)
    ) {
      content(phase)
    }
    .floatingBottomAction(isVisible: hasBottomAction(phase)) {
      bottomAction(phase)
    }
    .keepScreenOn(phase.isBusy)
    .maxScreenBrightness(isShowingQr(phase))
    .pinStepUp(viewModel.stepUp)
    .onChange(of: isFailureShown(phase), initial: true) { _, shown in
      if shown { viewModel.onOutcomeShown() }
    }
  }

  private func isShowingQr(_ phase: SendTransferPhase) -> Bool {
    if case .showingQr = phase { true } else { false }
  }

  /// A failure is on a screen the user can see: the one a lock cleared first stays for the next
  /// visit.
  private func isFailureShown(_ phase: SendTransferPhase) -> Bool {
    if case .failed = phase { scenePhase == .active } else { false }
  }

  /// The arrow's action: leave from the explainer and a failure, cancel while the code is shown or
  /// asked for, none once data moves or the transfer is done.
  static func back(
    from phase: SendTransferPhase, leave: @escaping () -> Void, cancel: @escaping () -> Void
  )
    -> (() -> Void)?
  {
    switch phase {
    case .explainer, .failed: leave
    case .showingQr, .enterDigits: cancel
    default: nil
    }
  }

  @ViewBuilder
  private func content(_ phase: SendTransferPhase) -> some View {
    switch phase {
    case .explainer:
      BodyText(L10n.string(.transferSendExplainerWifi))
      BodyText(L10n.string(.transferSendExplainerWhistles))
      BodyText(L10n.string(.transferSendExplainerErase))
    case .starting:
      ProgressPanel(message: L10n.string(.transferSendStarting))
    case .showingQr(let qr, let secondsLeft):
      BodyText(L10n.string(.transferSendQrTitle), style: NyxTypography.titleLarge)
      if let qr {
        Image(uiImage: UIImage(cgImage: qr))
          .interpolation(.none)
          .resizable()
          .accessibilityLabel(L10n.string(.transferSendQrContentDesc))
          .frame(width: Self.qrSide, height: Self.qrSide)
          .padding(NyxDimensions.spacingSmall)
          .background(theme.colors.paper.color)
          .clipShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge))
          .frame(maxWidth: .infinity)
      }
      Text(L10n.plural(.transferSendCountdown, count: secondsLeft))
        .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha)
        )
        .frame(maxWidth: .infinity)
    case .enterDigits(let wrongEntries):
      BodyText(L10n.string(.transferSendDigitsTitle), style: NyxTypography.titleLarge)
      GlassTextField(
        placeholder: L10n.string(.transferSendDigitsLabel),
        text: $digits,
        error: wrongEntries > 0 ? L10n.string(.transferSendDigitsWrong) : nil,
        keyboardType: .numberPad,
        contentType: .oneTimeCode,
        autocorrects: false
      )
      .onChange(of: digits) { _, new in
        let kept = String(new.filter(\.isNumber).prefix(Self.digitsLength))
        if kept != new { digits = kept }
      }
    case .sending(let bytes):
      ProgressPanel(message: L10n.string(.transferSendSending), bytes: bytes)
      keepOpenNote
    case .waitingForNewPhone:
      ProgressPanel(message: L10n.string(.transferSendWaiting))
      keepOpenNote
    case .closingWhistles:
      ProgressPanel(message: L10n.string(.transferSendClosingWhistles))
    case .erasing:
      ProgressPanel(message: L10n.string(.transferSendErasing))
    case .done:
      BodyText(L10n.string(.transferSendDoneTitle), style: NyxTypography.titleLarge)
      SecondaryText(L10n.string(.transferSendDoneMessage), style: NyxTypography.bodyLarge)
    case .failed(let failure):
      ErrorLine(L10n.string(failure.textKey))
    }
  }

  private func hasBottomAction(_ phase: SendTransferPhase) -> Bool {
    switch phase {
    case .explainer, .enterDigits, .failed: true
    default: false
    }
  }

  @ViewBuilder
  private func bottomAction(_ phase: SendTransferPhase) -> some View {
    switch phase {
    case .explainer:
      GlassButton(
        L10n.string(.transferSendStart), size: .large, fillsWidth: true,
        action: viewModel.onStartClicked)
    case .enterDigits:
      VStack(spacing: .ui(20)) {
        GlassButton(
          L10n.string(.transferSendDigitsConfirm), size: .large, fillsWidth: true,
          enabled: digits.count == Self.digitsLength
        ) {
          viewModel.onDigitsEntered(digits)
          digits = ""
        }
        FlatButton(
          L10n.string(.transferSendDigitsMismatch), size: .medium, fillsWidth: true,
          action: viewModel.onCancelClicked)
      }
    case .failed(let failure):
      let retireFailed = failure == .retireFailed
      VStack(spacing: .ui(20)) {
        GlassButton(
          L10n.string(.backupActionTryAgain), size: .large, fillsWidth: true,
          action: retireFailed ? viewModel.onRetryErase : viewModel.onTryAgain)
        if !retireFailed {
          FlatButton(
            L10n.string(.backupActionUseFile), size: .medium, fillsWidth: true, action: onUseFile)
        }
      }
    default:
      EmptyView()
    }
  }

  private var keepOpenNote: some View {
    SecondaryText(L10n.string(.transferSendKeepOpen))
  }
}
