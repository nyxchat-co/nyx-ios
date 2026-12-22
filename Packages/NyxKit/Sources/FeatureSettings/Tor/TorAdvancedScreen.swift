import NyxDesignSystem
import NyxL10n
import SwiftUI

/// Settings, Privacy, Privacy level, Advanced: the webtunnel lines and Reset Tor. It works on the
/// view model of the privacy level screen under it. Apply floats at the bottom while the lines
/// differ from the saved text.
public struct TorAdvancedScreen: View {
  @State private var viewModel: TorSettingsViewModel
  private let onBack: () -> Void

  public init(viewModel: TorSettingsViewModel, onBack: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      BackupScaffold(title: L10n.string(.settingsAdvancedSection), onBack: onBack) {
        if let notice = state.notice {
          TorNoticeText(notice: notice)
        }
        BridgeLinesField(
          text: state.webtunnelLines, isError: state.linesInvalid,
          onTextChange: viewModel.onLinesChanged)
        SettingsSection(title: L10n.string(.torResetSection)) {
          SettingsRow(
            label: L10n.string(.torResetTitle),
            onClick: viewModel.onResetClicked,
            onClickLabel: L10n.string(.torResetTitle),
            supportingText: L10n.string(.torResetDescription),
            enabled: !state.isResetting
          )
        }
      }
      .floatingBottomAction(isVisible: state.linesDirty) {
        GlassButton(
          L10n.string(.torApply),
          size: .large,
          fillsWidth: true,
          enabled: !state.isApplying,
          icon: nil,
          action: viewModel.onApplyClicked
        )
      }
      .modalBlur(state.showResetConfirm)

      if state.showResetConfirm {
        ResetTorSheet(
          onConfirm: viewModel.onResetConfirmed, onCancel: viewModel.onResetDismissed)
      }
    }
  }
}

/// The pasted webtunnel lines: a multiline box, with the reason under it when Apply refused the
/// text. The keyboard is asked to keep the text out of other apps' hands and not to correct it, as
/// the whistle's message box does: a bridge address says where the person is blocked.
private struct BridgeLinesField: View {
  let text: String
  let isError: Bool
  let onTextChange: (String) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let label = L10n.string(.torBridgeLinesLabel)
    VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
      Text(label)
        .nyxTextStyleInLineBox(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
      Text(L10n.string(.torBridgeLinesDescription))
        .settingsTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))

      GlassTextField(
        placeholder: L10n.string(.torBridgeLinesHint),
        text: Binding(get: { text }, set: { onTextChange($0) }),
        label: label,
        error: isError ? L10n.string(.torBridgeLinesError) : nil,
        axis: .vertical,
        lineLimit: 12,
        minHeight: NyxDimensions.torBridgeFieldMinHeight - 2 * NyxDimensions.paddingMedium,
        capitalization: .never,
        autocorrects: false,
        blocksKeyboards: true
      )
    }
  }
}

/// What the reset does, and the two ways out of the sheet that asks for it.
private struct ResetTorSheet: View {
  let onConfirm: () -> Void
  let onCancel: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    BottomSheetModal(title: L10n.string(.torResetConfirmTitle), onDismiss: onCancel) {
      VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
        VStack(alignment: .leading, spacing: NyxDimensions.paragraphGap) {
          Text(L10n.string(.torResetConfirmMessage))
            .settingsTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha))
        }
        ModalButtons(
          primary: L10n.string(.torResetConfirm), onPrimary: onConfirm,
          cancel: L10n.string(.torResetCancel), onCancel: onCancel)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
    }
  }
}
