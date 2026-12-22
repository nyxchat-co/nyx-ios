import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The title and the search button.
///
/// Android draws the tab edge to edge and pads the header from the top of the screen, so the
/// header's top padding is measured from the screen's edge (`EdgeToEdge`).
struct ChatsHeader: View {
  @Environment(\.nyxTheme) private var theme
  let isCompact: Bool
  let safeAreaTop: CGFloat
  let onSearchClick: () -> Void

  var body: some View {
    let verticalPadding = ChatsLayout.headerVerticalPadding(isCompact: isCompact)
    HStack(spacing: 0) {
      Text(L10n.string(.chatsScreenTitle))
        .nyxTextStyleInLineBox(isCompact ? ChatsTextStyles.compactTitle : ChatsTextStyles.title)
        .foregroundStyle(theme.colors.content)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 0)
      // Always there: the secret code is typed in this search, so the header looks the same
      // whether or not a conversation is visible.
      NyxIconButton(action: onSearchClick) {
        NyxIconView(
          icon: .search,
          size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.searchConversations)
        )
        .foregroundStyle(theme.colors.content)
      }
    }
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(
      .top, EdgeToEdge.spacing(fromScreenEdge: verticalPadding, safeAreaInset: safeAreaTop)
    )
    .padding(.bottom, verticalPadding)
    .frame(maxWidth: .infinity)
  }
}

/// The chat filters, All, Messages, Groups and Unread.
struct FiltersSection: View {
  let currentFilter: ChatFilter
  let onFilterSelected: (ChatFilter) -> Void

  var body: some View {
    FilterRow(
      spacing: ChatsLayout.filterSpacing, horizontalPadding: NyxDimensions.contentPaddingHorizontal
    ) {
      ForEach(ChatFilter.allCases, id: \.self) { filter in
        FilterButton(
          filter: filter, isSelected: currentFilter == filter, onClick: onFilterSelected)
      }
    }
    .padding(.vertical, ChatsLayout.filtersVerticalPadding)
  }
}

/// The search filters there are conversations for.
struct SearchFiltersSection: View {
  let currentFilter: SearchFilter
  let availableFilters: [SearchFilter]
  let onFilterSelected: (SearchFilter) -> Void

  var body: some View {
    FilterRow(
      spacing: ChatsLayout.filterSpacing, horizontalPadding: NyxDimensions.contentPaddingHorizontal
    ) {
      ForEach(availableFilters, id: \.self) { filter in
        SearchFilterButton(
          searchFilter: filter, isSelected: currentFilter == filter, onClick: onFilterSelected)
      }
    }
    .padding(.vertical, ChatsLayout.filtersVerticalPadding)
  }
}

/// The conversations, or the spinner while they load.
struct ConversationsSection: View {
  let conversations: [Conversation]
  let leftGroupMemberNames: [String: [String: String]]
  let removedGroupIds: Set<String>
  let mailboxChatIds: Set<String>
  let isLoading: Bool
  let noteToSelf: Conversation?
  /// How many chats the archive holds, 0 to leave its row out.
  let archivedCount: Int
  let searchQuery: String
  let selectedIds: Set<String>
  let bottomContentPadding: CGFloat
  let onNoteToSelfClick: () -> Void
  let onArchivedRowClick: () -> Void
  let onNoteToSelfLongClick: ((Conversation) -> Void)?
  let onConversationClick: (String) -> Void
  let onConversationLongClick: (Conversation) -> Void

  var body: some View {
    if isLoading {
      ChatsSpinner()
        .padding(ChatsLayout.conversationsSpinnerPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    } else {
      LazyVStack(spacing: 0) {
        // Pinned above every conversation
        if let note = noteToSelf {
          ChatItem(
            ChatItemModel(conversation: note),
            isSelected: selectedIds.contains(note.id),
            onTap: onNoteToSelfClick,
            onLongPress: onNoteToSelfLongClick.map { longClick in { longClick(note) } }
          )
        }
        ForEach(conversations, id: \.id) { conversation in
          ChatItem(
            Self.model(
              conversation, leftGroupMemberNames: leftGroupMemberNames,
              removedGroupIds: removedGroupIds, mailboxChatIds: mailboxChatIds),
            searchQuery: searchQuery,
            isSelected: selectedIds.contains(conversation.id),
            onTap: { onConversationClick(conversation.id) },
            onLongPress: { onConversationLongClick(conversation) }
          )
        }
        if archivedCount > 0 {
          ArchivedChatsRow(count: archivedCount, onClick: onArchivedRowClick)
        }
      }
      .padding(.top, ChatsLayout.conversationsTopPadding)
      // Clears the translucent bar the list scrolls behind.
      .padding(.bottom, bottomContentPadding + NyxDimensions.bottomBarContentSpacing)
    }
  }

  /// The row of `conversation`: `ChatItem(conversation, leftGroupMemberNames[conversation.id]
  /// .orEmpty(), conversation.id in removedGroupIds)`, the ids compared by their code units, as
  /// Kotlin's map and set compare them.
  static func model(
    _ conversation: Conversation,
    leftGroupMemberNames: [String: [String: String]],
    removedGroupIds: Set<String>,
    mailboxChatIds: Set<String> = []
  ) -> ChatItemModel {
    var model = ChatItemModel(
      conversation: conversation,
      leftMemberNames: leftGroupMemberNames.first {
        KotlinText.equals($0.key, conversation.id)
      }?.value ?? [:],
      wasRemovedFromGroup: removedGroupIds.contains { KotlinText.equals($0, conversation.id) }
    )
    model.isPrivate = mailboxChatIds.contains { KotlinText.equals($0, conversation.id) }
    return model
  }
}

/// The people the search found.
struct PeopleSearchResultsSection: View {
  let searchResults: [RecentContact]
  let searchQuery: String
  let onContactClick: (RecentContact) -> Void

  var body: some View {
    LazyVStack(spacing: ChatsLayout.peopleResultsSpacing) {
      ForEach(searchResults, id: \.userId) { contact in
        PeopleSearchResult(
          contact: contact, searchQuery: searchQuery, onContactClick: onContactClick)
      }
    }
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, ChatsLayout.peopleResultsSpacing)
  }
}

/// The messages the search found.
struct MessageSearchResultsSection: View {
  let searchResults: [MessageSearchResult]
  let searchQuery: String
  let onResultClick: (MessageSearchResult) -> Void

  var body: some View {
    LazyVStack(spacing: 0) {
      ForEach(searchResults, id: \.messageId) { result in
        MessageSearchResultItem(result: result, searchQuery: searchQuery, onClick: onResultClick)
      }
    }
    .padding(.vertical, ChatsLayout.messageResultsVerticalPadding)
  }
}

/// A read that failed, with a retry, where the list or the search results would be. Not the empty
/// state: an error says the answer is unknown, and "no chats" would claim there are none.
struct LoadFailedSection: View {
  let title: L10nKey
  let onRetry: () -> Void

  var body: some View {
    ErrorState(
      title: L10n.string(title), message: L10n.string(.errorStateBodyDevice), onRetry: onRetry)
  }
}

/// What the tab shows with no conversation.
struct ChatsEmptyState: View {
  @Environment(\.nyxTheme) private var theme
  var body: some View {
    VStack(spacing: NyxDimensions.emptyStateSpacing) {
      NyxIconView(icon: .messagesOff, size: .ui(40), label: L10n.string(.contentDescNoChats))
        .foregroundStyle(theme.colors.content)

      Text(L10n.string(.chatsEmptyTitle))
        .nyxTextStyleInLineBox(ChatsTextStyles.emptyTitle)
        .foregroundStyle(theme.colors.content)
        .multilineTextAlignment(.center)

      Text(L10n.string(.chatsEmptySubtitle))
        .nyxTextStyleInLineBox(ChatsTextStyles.emptySubtitle)
        .foregroundStyle(theme.colors.content.copy(alpha: ChatsLayout.emptySubtitleAlpha))
        .multilineTextAlignment(.center)
    }
    .padding(NyxDimensions.emptyStatePadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

/// Compose's `CircularProgressIndicator` at its default 40 dp, in white at 0.7: the system's large
/// spinner.
struct ChatsSpinner: View {
  @Environment(\.nyxTheme) private var theme
  var body: some View {
    ProgressView()
      .progressViewStyle(.circular)
      .controlSize(.large)
      .tint(theme.colors.content.copy(alpha: ChatsLayout.spinnerAlpha).color)
  }
}
