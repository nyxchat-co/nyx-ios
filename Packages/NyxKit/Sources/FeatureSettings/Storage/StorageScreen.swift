import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Storage: what Nyx uses on this phone, per chat, and how to free it.
///
/// The screen reads the usage each time it comes on screen and when the app comes back to the
/// front (Android's `LifecycleResumeEffect`), so what a chat's detail changed shows on return.
/// `onBack` is Android's `navigateUp()` and `onOpenChat` its `navigate(storageChatRoute(id))`.
public struct StorageScreen: View {
  @State private var viewModel: StorageViewModel
  @State private var isChoosingAge = false
  @State private var isChoosingAutoDelete = false
  private let onBack: () -> Void
  private let onOpenChat: (String) -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase

  public init(
    viewModel: StorageViewModel,
    onBack: @escaping () -> Void,
    onOpenChat: @escaping (_ conversationId: String) -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
    self.onOpenChat = onOpenChat
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      BackupScaffold(
        title: L10n.string(.storageTitle), subtitle: L10n.string(.storageSubtitle), onBack: onBack
      ) {
        if let usage = state.usage {
          totalsSection(usage.totals)
          actionsSection(state)
          Text(L10n.string(.storageAutoDeleteFootnote))
            .settingsTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.supportingAlpha))
          chatsSection(usage.chats)
        } else if state.isLoading {
          ProgressView()
            .progressViewStyle(.circular)
            .controlSize(.large)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(L10n.string(.storageLoading))
        }
      }
      .modalBlur(isModalShowing(state))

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
      if isChoosingAutoDelete {
        ChoiceSheet(
          title: L10n.string(.storageAutoDeleteSheetTitle),
          choices: AutoDeletePeriod.allCases.map {
            Choice(value: $0, label: StorageCopy.label($0))
          },
          selected: state.autoDelete,
          onSelect: {
            isChoosingAutoDelete = false
            viewModel.onAutoDeleteChosen($0)
          },
          onDismiss: { isChoosingAutoDelete = false }
        )
      }
      if let period = state.pendingAutoDelete {
        let label = StorageCopy.label(period)
        StorageConfirmSheet(
          title: L10n.string(.storageAutoDeleteConfirmTitle, label),
          message: L10n.string(.storageAutoDeleteConfirmBody, label),
          confirmLabel: L10n.string(.storageAutoDeleteConfirmAction),
          onConfirm: viewModel.onAutoDeleteConfirmed,
          onDismiss: viewModel.onAutoDeleteDismissed
        )
      }
      if let age = state.pendingMediaAge {
        StorageConfirmSheet(
          title: L10n.string(.storageConfirmMediaTitle),
          message: StorageCopy.mediaConfirmMessage(age),
          confirmLabel: L10n.string(.storageConfirmDelete),
          onConfirm: viewModel.onDeleteMediaConfirmed,
          onDismiss: viewModel.onDeleteMediaDismissed
        )
      }
    }
    .storageNotice(state.notice, onShown: viewModel.onNoticeShown)
    .onAppear { viewModel.refresh() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { viewModel.refresh() }
    }
  }

  private func isModalShowing(_ state: StorageUiState) -> Bool {
    isChoosingAge || isChoosingAutoDelete || state.pendingMediaAge != nil
      || state.pendingAutoDelete != nil
  }

  private func totalsSection(_ totals: StorageTotals) -> some View {
    SettingsSection(title: L10n.string(.storageUsageTitle)) {
      Text(L10n.string(.storageTotal, formatShortFileSize(totals.totalBytes)))
        .settingsTextStyle(StorageTextStyles.total)
        .foregroundStyle(theme.colorScheme.onSurface)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
        .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
      UsageLine(
        label: L10n.string(.storageMessages), size: formatShortFileSize(totals.messagesBytes))
      UsageLine(label: L10n.string(.storageMedia), size: formatShortFileSize(totals.mediaBytes))
      UsageLine(label: L10n.string(.storageCache), size: formatShortFileSize(totals.cacheBytes))
    }
  }

  private func actionsSection(_ state: StorageUiState) -> some View {
    SettingsSection(title: L10n.string(.storageActionsTitle)) {
      SettingsRow(
        label: L10n.string(.storageDeleteMedia),
        onClick: { isChoosingAge = true },
        onClickLabel: L10n.string(.storageDeleteMedia),
        supportingText: L10n.string(.storageDeleteMediaDescription),
        enabled: !state.isWorking
      )
      SettingsSectionDivider()
      SettingsRow(
        label: L10n.string(.storageAutoDeleteTitle),
        onClick: { isChoosingAutoDelete = true },
        onClickLabel: L10n.string(.storageAutoDeleteTitle),
        supportingText: L10n.string(.storageAutoDeleteDescription),
        value: StorageCopy.label(state.autoDelete)
      )
    }
  }

  private func chatsSection(_ chats: [ChatStorageUsage]) -> some View {
    SettingsSection(title: L10n.string(.storageChatsTitle)) {
      if chats.isEmpty {
        Text(L10n.string(.storageChatsEmpty))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha)
          )
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(NyxDimensions.settingsRowHorizontalPadding)
      }
      ForEach(Array(chats.enumerated()), id: \.element.conversationId) { index, chat in
        if index > 0 { SettingsSectionDivider() }
        SettingsRow(
          label: chat.shownName,
          onClick: { onOpenChat(chat.conversationId) },
          onClickLabel: L10n.string(.storageChatOpen, chat.shownName),
          supportingText: StorageCopy.messageCount(chat.messageCount),
          value: formatShortFileSize(chat.mediaBytes)
        )
      }
    }
  }
}

/// The text styles of the Storage screens that Android takes from Material's defaults.
enum StorageTextStyles {
  /// `MaterialTheme.typography.headlineSmall`: the system font at 24 sp on a 32 sp line.
  static let total = NyxTextStyle(
    fontFamily: .systemDefault, fontWeight: .normal, fontSize: .ui(24), lineHeight: .ui(32),
    letterSpacing: 0)
}
