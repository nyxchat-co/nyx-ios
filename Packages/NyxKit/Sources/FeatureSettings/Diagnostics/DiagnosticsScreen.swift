import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, About, Send diagnostics: one sentence on what a report holds, the button that sends
/// it, a link that opens the report as it is stored, and once it is sealed, its status and code.
/// The lines are shown as they are stored, so what is read here is what a report carries.
public struct DiagnosticsScreen: View {
  @State private var viewModel: DiagnosticsViewModel
  private let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(viewModel: DiagnosticsViewModel, onBack: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    BackupScaffold(title: L10n.string(.diagSheetTitle), onBack: onBack) {
      VStack(alignment: .leading, spacing: NyxDimensions.spacingLarge) {
        if state.phase.code == nil {
          report(state)
        } else {
          receipt(state.phase)
        }
        clearRow(state)
      }
      .padding(.top, NyxDimensions.spacingSmall)
    }
    .task { await viewModel.onAppear() }
    .onDisappear { viewModel.onDisappear() }
  }

  private func report(_ state: DiagnosticsUiState) -> some View {
    VStack(alignment: .leading, spacing: NyxDimensions.spacingLarge) {
      if state.phase == .failed {
        status(state.phase)
      }
      Text(L10n.diagnosticsSummary(count: state.lines.count, days: DiagnosticsLog.retentionDays))
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
      GlassButton(
        L10n.string(.diagSendButton), size: .medium, fillsWidth: true,
        enabled: !state.lines.isEmpty, icon: nil, action: viewModel.onSendClicked)
      if !state.lines.isEmpty {
        Button(action: viewModel.onRawToggled) {
          Text(L10n.string(state.rawShown ? .diagHideRaw : .diagShowRaw))
            .settingsTextStyle(NyxTypography.bodySmall)
            .underline()
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.supportingAlpha)
            )
            .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
        }
        .buttonStyle(.plain)
        if state.rawShown {
          rawReport(state.lines)
        }
      }
    }
  }

  private func rawReport(_ lines: [String]) -> some View {
    ScrollView {
      Text(verbatim: lines.joined(separator: "\n"))
        .nyxMonospacedFont(
          size: NyxTypography.bodySmall.fontSize,
          relativeTo: NyxTypography.bodySmall.dynamicTypeStyle
        )
        .foregroundStyle(theme.colorScheme.onBackground)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxHeight: Self.rawMaxHeight)
  }

  private func receipt(_ phase: DiagnosticsPhase) -> some View {
    VStack(alignment: .leading, spacing: NyxDimensions.spacingMedium) {
      status(phase)
      if let code = phase.code {
        Text(verbatim: code)
          .nyxMonospacedFont(
            size: NyxTypography.titleLarge.fontSize,
            relativeTo: NyxTypography.titleLarge.dynamicTypeStyle
          )
          .foregroundStyle(theme.colorScheme.onBackground)
          .textSelection(.enabled)
      }
      Text(L10n.string(.diagCodeNote))
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
      if case .kept = phase {
        GlassButton(
          L10n.string(.diagSendButton), size: .medium, fillsWidth: true, icon: nil,
          action: viewModel.onSendClicked)
      }
    }
  }

  @ViewBuilder
  private func status(_ phase: DiagnosticsPhase) -> some View {
    switch phase {
    case .review:
      EmptyView()
    case .sending:
      HStack(spacing: NyxDimensions.spacingSmall) {
        ProgressView().progressViewStyle(.circular)
        Text(L10n.string(.diagStatusSending))
      }
      .settingsTextStyle(NyxTypography.bodyMedium)
      .foregroundStyle(theme.colorScheme.onBackground)
    case .sent:
      statusText(.diagStatusSent)
    case .kept:
      statusText(.diagStatusWaiting)
    case .failed:
      statusText(.diagnosticsFailed)
    }
  }

  private func statusText(_ key: L10nKey) -> some View {
    Text(L10n.string(key))
      .settingsTextStyle(NyxTypography.bodyMedium)
      .foregroundStyle(theme.colorScheme.onBackground)
  }

  private func clearRow(_ state: DiagnosticsUiState) -> some View {
    SettingsCard {
      SettingsRow(
        label: L10n.string(.diagClearLabel),
        onClick: { Task { await viewModel.onClearClicked() } },
        onClickLabel: L10n.string(.diagClearLabel),
        enabled: !state.phase.isSending)
    }
  }

  private static let rawMaxHeight: CGFloat = .ui(240)
}

extension DiagnosticsPhase {
  fileprivate var isSending: Bool {
    if case .sending = self { return true }
    return false
  }

  fileprivate var isSent: Bool {
    if case .sent = self { return true }
    return false
  }
}
