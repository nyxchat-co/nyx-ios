import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Privacy, Privacy level: the level selector, Tor's status and, at Medium and Maximum,
/// the row to Advanced.
///
/// The screen keeps the first view model it is given and starts it as it first appears
/// (`TorSettingsViewModel.onAppear()`, Android's `init`). `onBack` is Android's `navigateUp()`.
public struct TorSettingsScreen: View {
  @State private var viewModel: TorSettingsViewModel
  private let onBack: () -> Void
  private let onOpenAdvanced: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(
    viewModel: TorSettingsViewModel, onBack: @escaping () -> Void,
    onOpenAdvanced: @escaping () -> Void = {}
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
    self.onOpenAdvanced = onOpenAdvanced
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      BackupScaffold(
        title: L10n.string(.torSettingsTitle), subtitle: L10n.string(.torSettingsSubtitle),
        onBack: onBack
      ) {
        if let notice = state.notice {
          TorNoticeText(notice: notice)
        }

        if state.torForAllAvailable {
          levelSection(state)
        }

        if let move = state.moveProgress?.shown(atMaximum: state.privacyLevel.maxAnonymity) {
          MoveProgressCard(
            progress: TorSettingsCopy.progress(move),
            fraction: Double(move.moved) / Double(move.total),
            note: TorSettingsCopy.progressNote(move))
        }

        Text(L10n.string(.torSettingsWhen))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(
            theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha)
          )
          .frame(maxWidth: .infinity, alignment: .leading)

        if state.privacyLevel.torForAll {
          StatusSection(state: state, onUseSnowflake: viewModel.onUseSnowflakeClicked)
        }
        if state.privacyLevel.torForAll {
          advancedRow
        }
      }
      .modalBlur(state.pendingLevel != nil || state.showLowerOnMain)

      if let level = state.pendingLevel {
        MaxAnonymitySheet(
          entering: level.maxAnonymity, relink: state.relink, onConfirm: viewModel.onLevelConfirmed,
          onCancel: viewModel.onLevelDismissed)
      }
      if state.showLowerOnMain {
        LowerOnMainSheet(onClose: viewModel.onLowerOnMainDismissed)
      }
    }
    .pinStepUp(viewModel.stepUp)
    .onAppear { viewModel.onAppear() }
  }

  /// The three levels as one single choice, each with what it gains and gives up.
  private func levelSection(_ state: TorSettingsUiState) -> some View {
    SettingsSection(title: L10n.string(.privacyLevelTitle)) {
      VStack(spacing: 0) {
        ForEach(PrivacyLevel.allCases, id: \.self) { level in
          ChoiceRow(
            label: TorSettingsCopy.label(level), description: TorSettingsCopy.description(level),
            isSelected: state.privacyLevel == level, isEnabled: !state.isSwitchingRoute
          ) { viewModel.onPrivacyLevelSelected(level) }
        }
      }
      .accessibilityElement(children: .contain)
    }
  }

  /// The row that opens the bridges and Reset.
  private var advancedRow: some View {
    SettingsCard {
      SettingsRow(
        label: L10n.string(.settingsAdvancedSection),
        onClick: onOpenAdvanced,
        onClickLabel: L10n.string(.settingsAdvancedSection)
      )
    }
  }
}

/// How far the move of the existing chats to mailboxes has got, until every chat moved: the count,
/// a line filled with the share moved, and why the rest has not moved yet. A change of the count is
/// announced.
private struct MoveProgressCard: View {
  let progress: String
  let fraction: Double
  let note: String

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    SettingsCard {
      VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
        Text(progress)
          .settingsTextStyle(NyxTypography.bodyLarge)
          .foregroundStyle(theme.colorScheme.onSurface)
        GeometryReader { geometry in
          ZStack(alignment: .leading) {
            Capsule().fill(theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.borderAlpha))
            Color.clear
              .glassRing(in: Capsule())
              .frame(width: geometry.size.width * fraction)
          }
        }
        .frame(height: NyxDimensions.settingsProgressTrackHeight)
        .animation(.default, value: fraction)
        Text(note)
          .settingsTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
      .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
      .accessibilityElement(children: .combine)
      .liveRegion(progress, .polite)
    }
  }
}

/// A finished action's sentence: the failure in the error colour. A change of it is announced.
struct TorNoticeText: View {
  let notice: TorSettingsNotice

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let text = TorSettingsCopy.text(notice)
    Text(text)
      .settingsTextStyle(NyxTypography.bodyMedium)
      .foregroundStyle(
        TorSettingsCopy.isGood(notice) ? theme.colorScheme.onBackground : theme.colorScheme.error
      )
      .frame(maxWidth: .infinity, alignment: .leading)
      .liveRegion(text, .polite)
  }
}

/// Tor's state and the route it runs on, and the reason when it failed. A change is announced: it
/// comes while the person waits, not from a touch.
private struct StatusSection: View {
  let state: TorSettingsUiState
  let onUseSnowflake: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let status = TorSettingsCopy.status(state.torState, route: state.route)
    SettingsSection(title: L10n.string(.torStatusTitle)) {
      VStack(spacing: 0) {
        UsageLine(label: L10n.string(.torStatusLabel), size: status)
        if let reason {
          Text(reason)
            .settingsTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha)
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
            .padding(.vertical, NyxDimensions.spacingSmall)
        }
      }
      .liveRegion(status, .polite)
      if state.hasSavedLines, state.savedLinesUnreadable || state.route.unreachable,
        state.torState != .connected
      {
        GlassButton(
          L10n.string(.torBridgeUseSnowflake),
          size: .medium,
          fillsWidth: true,
          enabled: !state.isApplying,
          icon: nil,
          action: onUseSnowflake
        )
      }
    }
  }

  /// Under the status, while Tor is not connected: the phone has no network, or why Tor failed.
  private var reason: String? {
    if state.route.offline, state.torState != .connected, state.torState != .off {
      return L10n.string(.torFailureOffline)
    }
    if state.savedLinesUnreadable { return L10n.string(.torFailureBridge) }
    guard case .failed(let failure) = state.torState else { return nil }
    return TorSettingsCopy.reason(failure, route: state.route, hasLines: state.hasSavedLines)
  }
}

/// Why a linked device cannot take the level it picked, and the way out of the sheet.
private struct LowerOnMainSheet: View {
  let onClose: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    BottomSheetModal(title: L10n.string(.privacyLevelTitle), onDismiss: onClose) {
      VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
        Text(L10n.string(.privacyLowerOnMain))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha))
        GlassButton(
          L10n.string(.buttonClose), size: .medium, fillsWidth: true, icon: nil, action: onClose)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
    }
  }
}

/// What maximum anonymity costs when it is entered, what leaving it does, and the two ways out of
/// the sheet that asks.
private struct MaxAnonymitySheet: View {
  let entering: Bool
  let relink: RelinkNeed
  let onConfirm: () -> Void
  let onCancel: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    BottomSheetModal(title: L10n.string(.maxAnonTitle), onDismiss: onCancel) {
      VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
        VStack(alignment: .leading, spacing: NyxDimensions.paragraphGap) {
          if entering, let warning = TorSettingsCopy.relink(relink) {
            Text(warning)
              .settingsTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(theme.colorScheme.onSurface.color)
          }
          ForEach(
            TorSettingsCopy.anonymityLines(entering: entering, asksByChat: relink.asksByChat),
            id: \.self
          ) { line in
            Text(L10n.string(line))
              .settingsTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(
                theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha))
          }
        }
        ModalButtons(
          primary: L10n.string(entering ? .maxAnonTurnOn : .torForAllTurnOff), onPrimary: onConfirm,
          cancel: L10n.string(.torForAllCancel), onCancel: onCancel)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
    }
  }
}
