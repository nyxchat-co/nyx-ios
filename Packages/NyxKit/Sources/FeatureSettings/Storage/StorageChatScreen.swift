import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Storage, one chat: its usage and the two actions that act on it alone.
///
/// The screen leaves (`onBack`) once its chat is gone from the chats using storage, as Android's
/// `LaunchedEffect(state.isGone)` does.
public struct StorageChatScreen: View {
  @State private var viewModel: StorageChatViewModel
  @State private var isChoosingAge = false
  private let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(viewModel: StorageChatViewModel, onBack: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    let usage = state.usage
    ZStack {
      BackupScaffold(
        title: usage?.shownName ?? L10n.string(.storageTitle),
        subtitle: L10n.string(.storageChatSubtitle),
        onBack: onBack
      ) {
        if let usage {
          SettingsSection(title: L10n.string(.storageUsageTitle)) {
            UsageLine(
              label: L10n.string(.storageMessages),
              size: StorageCopy.messageCount(usage.messageCount))
            UsageLine(
              label: L10n.string(.storageMedia), size: formatShortFileSize(usage.mediaBytes))
          }
          SettingsSection(title: L10n.string(.storageActionsTitle)) {
            SettingsRow(
              label: L10n.string(.storageDeleteMedia),
              onClick: { isChoosingAge = true },
              onClickLabel: L10n.string(.storageDeleteMedia),
              supportingText: L10n.string(.storageDeleteMediaChatDescription),
              enabled: !state.isWorking
            )
            SettingsSectionDivider()
            SettingsRow(
              label: L10n.string(.storageClearChat),
              onClick: viewModel.onClearChatClicked,
              onClickLabel: L10n.string(.storageClearChat),
              supportingText: L10n.string(.storageClearChatDescription),
              enabled: !state.isWorking
            )
          }
          Text(L10n.string(.storageConfirmOnlyHere))
            .settingsTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.supportingAlpha))
        }
      }
      .modalBlur(isChoosingAge || state.confirmation != nil)

      if isChoosingAge {
        ChoiceSheet(
          title: L10n.string(.storageDeleteMedia),
          choices: MediaAge.allCases.map { Choice(value: $0, label: StorageCopy.label($0)) },
          selected: nil,
          onSelect: {
            isChoosingAge = false
            viewModel.onDeleteMediaAgeChosen($0)
          },
          onDismiss: { isChoosingAge = false }
        )
      }
      switch state.confirmation {
      case .deleteMedia(let age):
        StorageConfirmSheet(
          title: L10n.string(.storageConfirmMediaTitle),
          message: StorageCopy.mediaConfirmMessage(age),
          confirmLabel: L10n.string(.storageConfirmDelete),
          onConfirm: viewModel.onConfirmed,
          onDismiss: viewModel.onConfirmationDismissed
        )
      case .clearChat:
        StorageConfirmSheet(
          title: L10n.string(.storageConfirmClearTitle),
          message: L10n.string(.storageConfirmClearBody, usage?.shownName ?? ""),
          confirmLabel: L10n.string(.storageConfirmClearAction),
          onConfirm: viewModel.onConfirmed,
          onDismiss: viewModel.onConfirmationDismissed
        )
      case nil:
        EmptyView()
      }
    }
    .storageNotice(state.notice, onShown: viewModel.onNoticeShown)
    .onAppear { viewModel.onAppear() }
    .onChange(of: state.isGone, initial: true) { _, isGone in
      if isGone { onBack() }
    }
  }
}
