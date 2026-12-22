import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The hidden chats: the port of nyx-android's `ui/hidden/HiddenChatsScreen.kt`. A list of the
/// conversations the secret code reveals, with the same selection as the chat list, "Unhide" in
/// place of hide. It closes itself the moment the reveal ends (`onClose`). A tap on a row opens its
/// chat (`onOpenChat`) unless the list is selecting.
public struct HiddenChatsScreen: View {
  @State private var viewModel: HiddenChatsViewModel
  private let onOpenChat: (String) -> Void
  private let onClose: () -> Void

  public init(
    viewModel: HiddenChatsViewModel,
    onOpenChat: @escaping (String) -> Void,
    onClose: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onOpenChat = onOpenChat
    self.onClose = onClose
  }

  public var body: some View {
    HiddenChatsStateView(
      state: viewModel.state,
      selection: viewModel.selection.state,
      onBack: viewModel.onBackClicked,
      onSelectionExit: viewModel.selection.exit,
      onSelectAll: viewModel.onSelectAllClicked,
      onSelectionAction: viewModel.selection.onAction,
      onConversationClick: viewModel.onConversationClicked,
      onConversationLongPress: viewModel.onConversationLongPressed
    )
    .conversationSelectionDialogs(viewModel.selection)
    .toolbar(.hidden, for: .navigationBar)
    // Back leaves selection mode first, then the list, which closes it for good
    .accessibilityAction(.escape) {
      if viewModel.selection.state.isSelecting {
        viewModel.selection.exit()
      } else {
        viewModel.onBackClicked()
      }
    }
    .onAppear { viewModel.onAppear() }
    .task {
      for await event in viewModel.events {
        switch event {
        case .openChat(let conversationId): onOpenChat(conversationId)
        case .close: onClose()
        }
      }
    }
  }
}

/// `HiddenChatsScreen` drawn from a state, so a preview can show any.
struct HiddenChatsStateView: View {
  @Environment(\.nyxTheme) private var theme
  /// The title, 24 sp in Bricolage Grotesque.
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  /// The empty text, Inter 16 sp.
  static let emptyStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))

  let state: HiddenChatsUiState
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
      Text(L10n.string(.hiddenChatsTitle))
        .nyxTextStyleInLineBox(Self.titleStyle)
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
      ProgressView()
        .progressViewStyle(.circular)
        .controlSize(.large)
        .tint(theme.colors.content.copy(alpha: ChatsLayout.spinnerAlpha).color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if state.conversations.isEmpty {
      Text(L10n.string(.hiddenChatsEmpty))
        .nyxTextStyleInLineBox(Self.emptyStyle)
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

#Preview("HiddenChatsScreen") {
  HiddenChatsStateView(
    state: HiddenChatsUiState(conversations: ChatsPreview.conversations, isLoading: false)
  )
  .nyxTheme()
}
