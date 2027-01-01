import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Onboarding, after the PIN: "This is a linked device". Shows the code the main device scans,
/// then the waiting states. Once the account is arriving, Back does nothing: leaving would abandon
/// a half-filed account.
public struct LinkJoinScreen: View {
  /// The QR's side, 260 dp.
  static let qrSide: CGFloat = .ui(260)

  @State private var viewModel: LinkJoinViewModel
  private let onHome: () -> Void
  private let onWelcome: () -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase

  public init(
    viewModel: LinkJoinViewModel, onHome: @escaping () -> Void, onWelcome: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onHome = onHome
    self.onWelcome = onWelcome
  }

  static func isBusy(_ step: JoinStep) -> Bool {
    switch step {
    case .receiving, .importing, .minting, .done, .startingOver: true
    case .idle, .showingCode, .paired, .failed, .blocked, .refused: false
    }
  }

  static func message(of problem: JoinProblem) -> L10nKey {
    switch problem {
    case .outdated: .linkJoinOutdated
    case .noSpace: .backupErrorNoSpace
    }
  }

  /// What the main device's refusal means for the device that showed the code.
  static func message(of reason: LinkRefusal) -> L10nKey {
    switch reason {
    case .noSubscription: .linkJoinRefusedNoSubscription
    case .levelBelow: .linkJoinRefusedLevel
    case .limit: .linkJoinRefusedLimit
    case .alreadyLinked: .linkedDevicesRefusalAlready
    case .notMain: .linkedDevicesRefusalNotMain
    }
  }

  public var body: some View {
    let state = viewModel.state
    let busy = Self.isBusy(state.step)
    let waiting = state.history == .waiting
    BackupScaffold(
      title: L10n.string(.linkJoinTitle),
      subtitle: state.step == .showingCode ? L10n.string(.linkJoinScanHint) : nil,
      onBack: busy ? nil : { viewModel.onCancelClicked() }
    ) {
      content(state)
      if state.step.arriving {
        Text(L10n.string(.linkJoinKeepOpen))
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(
            theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha)
          )
          .frame(maxWidth: .infinity)
      }
      if !busy {
        FlatButton(
          L10n.string(.backupActionCancel), size: .medium, fillsWidth: true,
          action: viewModel.onCancelClicked)
      }
    }
    // The main device can be away for hours, and the messages come without this screen too
    .keepScreenOn(!waiting)
    .onAppear { viewModel.start() }
    .onDisappear { viewModel.onScreenGone() }
    // Inactive still counts: the first ask for the local network covers the screen
    .onChange(of: scenePhase) { viewModel.onForegroundChanged(scenePhase != .background) }
    .task {
      for await event in viewModel.events.stream {
        switch event {
        case .goHome: onHome()
        case .goWelcome: onWelcome()
        }
      }
    }
  }

  @ViewBuilder
  private func content(_ state: LinkJoinUiState) -> some View {
    if state.startedOver, !Self.isBusy(state.step), !state.codeFailed, !isBlocked(state.step) {
      ErrorLine(L10n.string(.linkJoinUnfinishedScan))
    }
    if state.codeFailed {
      retry(L10n.string(.linkJoinCodeFailed))
    } else if case .blocked(let problem) = state.step {
      retry(L10n.string(Self.message(of: problem)))
    } else if case .refused(let reason) = state.step {
      retry(L10n.string(Self.message(of: reason)))
    } else {
      switch state.step {
      case .paired: ProgressPanel(message: L10n.string(.linkJoinWaitingMain))
      case .receiving: ProgressPanel(message: L10n.string(.linkJoinReceiving))
      case .importing: ProgressPanel(message: L10n.string(.linkJoinImporting))
      case .minting: ProgressPanel(message: L10n.string(.linkJoinMinting))
      case .done: waitingForMessages(state)
      case .startingOver: ProgressPanel(message: L10n.string(.linkJoinStartingOver))
      case .idle, .showingCode, .failed, .blocked, .refused:
        if let qr = state.qr {
          Image(uiImage: UIImage(cgImage: qr))
            .interpolation(.none)
            .resizable()
            .accessibilityLabel(L10n.string(.linkJoinQrContentDesc))
            .frame(width: Self.qrSide, height: Self.qrSide)
            .padding(NyxDimensions.spacingSmall)
            .background(theme.colors.paper.color)
            .clipShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge))
            .frame(maxWidth: .infinity)
          Text(L10n.string(.linkJoinWaitingMain))
            .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha)
            )
            .frame(maxWidth: .infinity)
        } else {
          ProgressPanel(message: L10n.string(.linkJoinWaitingMain))
        }
      }
    }
  }

  @ViewBuilder
  private func waitingForMessages(_ state: LinkJoinUiState) -> some View {
    let lines = Self.lines(for: state.history)
    if state.isLeftToPerson {
      ErrorLine(L10n.string(lines.stage))
    } else {
      ProgressPanel(message: L10n.string(lines.stage))
    }
    if let key = lines.hint {
      let hint = L10n.string(key)
      Text(hint)
        .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha)
        )
        .onAppear { PoliteAnnouncement.post(hint) }
        .id(key)
    }
    if state.isLeftToPerson {
      GlassButton(
        L10n.string(.linkJoinTryAgain), size: .medium, fillsWidth: true,
        action: viewModel.onMessagesClicked)
    }
    if state.canGoOn {
      FlatButton(
        L10n.string(.linkedHistoryLater), size: .medium, fillsWidth: true,
        action: viewModel.onLaterClicked)
    }
  }

  /// What the last stage of a join waits for, and what the person can do about it.
  static func lines(for history: HistoryState?) -> (stage: L10nKey, hint: L10nKey?) {
    switch history {
    case .asking: (.linkedHistoryWaiting, .linkedHistoryOpen)
    case .needsTap: (.linkedHistoryStillThere, .linkedHistoryHint)
    case .failed: (.linkedHistoryFailed, .linkedHistoryOpen)
    case .noSpace: (.linkedHistoryFailed, .backupErrorNoSpace)
    case .waiting: (.linkedHistoryReceiving, .linkedHistoryHint)
    case .trying, .receiving, .settled, nil: (.linkedHistoryReceiving, nil)
    }
  }

  private func isBlocked(_ step: JoinStep) -> Bool {
    if case .blocked = step { return true }
    return false
  }

  @ViewBuilder
  private func retry(_ message: String) -> some View {
    ErrorLine(message)
    GlassButton(
      L10n.string(.linkJoinTryAgain), size: .medium, fillsWidth: true,
      action: viewModel.showCode)
  }
}
