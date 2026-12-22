import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The archive: a list of the archived conversations with the same selection as the chat list,
/// "Unarchive" in place of archive. A tap on a row opens its chat (`onOpenChat`) unless the list is
/// selecting.
public struct ArchivedChatsScreen: View {
  @State private var viewModel: ArchivedChatsViewModel
  private let onOpenChat: (String) -> Void
  private let onBack: () -> Void

  public init(
    viewModel: ArchivedChatsViewModel,
    onOpenChat: @escaping (String) -> Void,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onOpenChat = onOpenChat
    self.onBack = onBack
  }

  public var body: some View {
    ArchivedChatsStateView(
      state: viewModel.state,
      selection: viewModel.selection.state,
      onBack: onBack,
      onSelectionExit: viewModel.selection.exit,
      onSelectAll: viewModel.onSelectAllClicked,
      onSelectionAction: viewModel.selection.onAction,
      onConversationClick: viewModel.onConversationClicked,
      onConversationLongPress: viewModel.onConversationLongPressed
    )
    .conversationSelectionDialogs(viewModel.selection)
    .toolbar(.hidden, for: .navigationBar)
    // Back leaves selection mode first, then the list
    .accessibilityAction(.escape) {
      if viewModel.selection.state.isSelecting {
        viewModel.selection.exit()
      } else {
        onBack()
      }
    }
    .onAppear { viewModel.onAppear() }
    .task {
      for await event in viewModel.events {
        switch event {
        case .openChat(let conversationId): onOpenChat(conversationId)
        }
      }
    }
  }
}

/// `ArchivedChatsScreen` drawn from a state, so a preview can show any.
struct ArchivedChatsStateView: View {
  @Environment(\.nyxTheme) private var theme

  let state: ArchivedChatsUiState
  var selection = ConversationSelectionState()
  var onBack: () -> Void = {}
  var onSelectionExit: () -> Void = {}
  var onSelectAll: () -> Void = {}
  var onSelectionAction: (ConversationAction) -> Void = { _ in }
  var onConversationClick: (String) -> Void = { _ in }
  var onConversationLongPress: (Conversation) -> Void = { _ in }

  var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        if selection.isSelecting {
          SelectionTopBar(
            count: selection.count, onExit: onSelectionExit, onSelectAll: onSelectAll)
        } else {
          header
        }
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
      if selection.isSelecting {
        ConversationActionBar(actions: selection.actions, onAction: onSelectionAction)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.colors.background.color.ignoresSafeArea())
    .modalBlur(selection.hasDialog)
  }

  private var header: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      NyxIconButton(action: onBack) {
        NyxIconView(
          icon: .chevronLeft,
          size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.settingsContentDescBack)
        )
        .foregroundStyle(theme.colors.content)
      }
      Text(L10n.string(.archivedScreenTitle))
        .nyxTextStyleInLineBox(HiddenChatsStateView.titleStyle)
        .foregroundStyle(theme.colors.content)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, NyxDimensions.spacingSmall)
    .padding(.vertical, NyxDimensions.tabHeaderVerticalPaddingCompact)
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder
  private var content: some View {
    if state.isLoading {
      ChatsSpinner()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if state.conversations.isEmpty {
      Text(L10n.string(.archivedEmptyTitle))
        .nyxTextStyleInLineBox(HiddenChatsStateView.emptyStyle)
        .foregroundStyle(theme.colors.content.copy(alpha: ChatsLayout.emptySubtitleAlpha))
        .multilineTextAlignment(.center)
        .padding(NyxDimensions.emptyStatePadding)
        .frame(maxWidth: .infinity, alignment: .top)
    } else {
      ScrollView(.vertical) {
        LazyVStack(spacing: 0) {
          ForEach(state.conversations, id: \.id) { conversation in
            ChatItem(
              ChatItemModel(conversation: conversation),
              isSelected: selection.selectedIds.contains(conversation.id),
              onTap: { onConversationClick(conversation.id) },
              onLongPress: { onConversationLongPress(conversation) }
            )
          }
        }
        .padding(.top, NyxDimensions.tabListTopPadding)
        .padding(.bottom, NyxDimensions.bottomBarContentSpacing)
      }
    }
  }
}

#Preview("ArchivedChatsScreen") {
  ArchivedChatsStateView(
    state: ArchivedChatsUiState(conversations: ChatsPreview.conversations, isLoading: false)
  )
  .nyxTheme()
}
