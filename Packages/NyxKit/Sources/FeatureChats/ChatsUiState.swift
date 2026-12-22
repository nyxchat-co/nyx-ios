import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n

/// The one-shot instructions of the Chats tab, which the screen hands to the composition root:
/// where Android's view model calls its `NavigationHandler` and `GlobalModalManager` itself.
public enum ChatsEvent: Hashable, Sendable {
  /// Open the conversation: `navigate(Destinations.chatRoute(conversationId))`.
  case openChat(conversationId: String)
  /// Open the conversation at a message, to scroll it into view:
  /// `navigate(Destinations.chatRouteWithMessage(conversationId, messageId))`.
  case openChatAtMessage(conversationId: String, messageId: String)
  /// A choice of the new-conversation sheet, which the Whistles tab's sheet leads to as well.
  case newConversation(NewConversationRoute)
  /// Open the hidden chats: `navigate(Destinations.HIDDEN_CHATS)`, single-top. The secret code was
  /// typed in the search and the "Hidden chats" row tapped.
  case openHiddenChats
  /// Open the archived chats.
  case openArchivedChats
}

/// The state of the Chats tab.
public struct ChatsUiState: Hashable, Sendable {
  /// The user's display name. No screen draws it.
  public var displayName = ""
  public var filteredConversations: [Conversation] = []
  /// The names of the members who left, by group id and then by group DID, for the group
  /// previews.
  public var leftGroupMemberNames: [String: [String: String]] = [:]
  /// The groups whose creator removed us, which the list marks "Removed" rather than "Left".
  public var removedGroupIds: Set<String> = []
  /// The chats that run on their own mailbox.
  public var mailboxChatIds: Set<String> = []
  /// How far the move of the older chats to mailboxes has got, while there is one to show.
  public var moveProgress: MailboxMigrationProgress?
  /// How many direct chats there are, not counting archived ones.
  public var directMessageCount = 0
  /// How many groups there are, not counting archived ones.
  public var groupCount = 0
  /// How many direct chats and groups are archived.
  public var archivedCount = 0
  /// Some direct chat or group in the list is unread, so the filters show for the Unread chip.
  public var hasUnreadChats = false
  /// 1 once the note to self has been opened, else 0.
  public var noteToSelfCount = 0
  /// The note to self as the list pins it above the conversations: the stored conversation, or an
  /// empty stand-in before its first open; nil while a filter or a search narrows the list.
  public var noteToSelf: Conversation?
  public var currentFilter: ChatFilter = .all
  public var searchQuery = ""
  public var isSearchActive = false
  public var isLoadingUser = true
  public var isLoadingConversations = false
  /// The conversation stream failed: the list is the last one it delivered, or empty if none came.
  public var conversationsLoadFailed = false
  /// The search of the current query failed, so "no results" would be a wrong answer.
  public var searchFailed = false
  public var searchFilter: SearchFilter = .people
  public var recentContacts: [RecentContact] = []
  /// The people the search found.
  public var searchResults: [RecentContact] = []
  /// The messages the search found.
  public var messageSearchResults: [MessageSearchResult] = []
  /// The chat menu and the delete confirmation.
  public var chatMenuState = ChatMenuUiState()
  /// The sheet offering "New chat", "New group" and "New whistle", which the "+" button opens.
  public var showNewChatChooser = false
  /// The query on screen is the secret code: the one row that opens the hidden chats shows.
  public var showHiddenChatsRow = false

  public init(
    displayName: String = "",
    filteredConversations: [Conversation] = [],
    leftGroupMemberNames: [String: [String: String]] = [:],
    removedGroupIds: Set<String> = [],
    directMessageCount: Int = 0,
    groupCount: Int = 0,
    archivedCount: Int = 0,
    hasUnreadChats: Bool = false,
    noteToSelfCount: Int = 0,
    noteToSelf: Conversation? = nil,
    currentFilter: ChatFilter = .all,
    searchQuery: String = "",
    isSearchActive: Bool = false,
    isLoadingUser: Bool = true,
    isLoadingConversations: Bool = false,
    conversationsLoadFailed: Bool = false,
    searchFailed: Bool = false,
    searchFilter: SearchFilter = .people,
    recentContacts: [RecentContact] = [],
    searchResults: [RecentContact] = [],
    messageSearchResults: [MessageSearchResult] = [],
    chatMenuState: ChatMenuUiState = ChatMenuUiState(),
    showNewChatChooser: Bool = false,
    showHiddenChatsRow: Bool = false
  ) {
    self.displayName = displayName
    self.filteredConversations = filteredConversations
    self.leftGroupMemberNames = leftGroupMemberNames
    self.removedGroupIds = removedGroupIds
    self.directMessageCount = directMessageCount
    self.groupCount = groupCount
    self.archivedCount = archivedCount
    self.hasUnreadChats = hasUnreadChats
    self.noteToSelfCount = noteToSelfCount
    self.noteToSelf = noteToSelf
    self.currentFilter = currentFilter
    self.searchQuery = searchQuery
    self.isSearchActive = isSearchActive
    self.isLoadingUser = isLoadingUser
    self.isLoadingConversations = isLoadingConversations
    self.conversationsLoadFailed = conversationsLoadFailed
    self.searchFailed = searchFailed
    self.searchFilter = searchFilter
    self.recentContacts = recentContacts
    self.searchResults = searchResults
    self.messageSearchResults = messageSearchResults
    self.chatMenuState = chatMenuState
    self.showNewChatChooser = showNewChatChooser
    self.showHiddenChatsRow = showHiddenChatsRow
  }

  /// How many direct chats and groups there are, archived ones included, and the note to self once
  /// it exists.
  public var totalConversationCount: Int {
    directMessageCount + groupCount + archivedCount + noteToSelfCount
  }

  /// Whether the pinned note row stands for a stored conversation, which a long press can act on.
  public var noteToSelfExists: Bool { noteToSelfCount > 0 }

  /// Whether the user has no conversation at all.
  public var hasNoConversationsAtAll: Bool {
    !isLoadingConversations && !conversationsLoadFailed && totalConversationCount == 0
  }

  /// Whether the stream failed before any conversation arrived: the list says so and offers a
  /// retry, not "no chats".
  public var showLoadFailedState: Bool {
    !isSearchActive && conversationsLoadFailed && !isLoadingConversations
      && totalConversationCount == 0
  }

  /// Whether the search of the query on screen failed.
  public var showSearchFailedState: Bool { isSearchActive && hasSearchQuery && searchFailed }

  /// Whether the user has both direct chats and groups, so filtering makes sense.
  public var hasBothMessageTypes: Bool { directMessageCount > 0 && groupCount > 0 }

  public var isLoading: Bool { isLoadingUser || isLoadingConversations }

  public var hasSearchQuery: Bool { !KotlinText.isBlank(searchQuery) }

  public var showSearchResults: Bool { isSearchActive && hasSearchQuery }

  /// Whether a search with a query found nothing for its filter.
  public var showSearchEmptyState: Bool {
    guard isSearchActive && hasSearchQuery && !searchFailed else { return false }
    switch searchFilter {
    case .people: return searchResults.isEmpty
    case .messages, .groups: return messageSearchResults.isEmpty
    }
  }

  /// Whether the messages the search found show: the Messages or Groups filter with a query, and
  /// at least one message.
  public var shouldShowMessageSearchResults: Bool {
    isSearchActive && hasSearchQuery && (searchFilter == .messages || searchFilter == .groups)
      && !messageSearchResults.isEmpty
  }

  /// Whether the title is the compact one, smaller and higher, over a list of conversations.
  public var shouldShowCompactHeader: Bool {
    (!hasNoConversationsAtAll && !isLoadingConversations && !showLoadFailedState)
      && !isSearchActive
  }

  /// Whether the chat filters show: when the user has both direct chats and groups, or a chat to
  /// read, and while the Unread filter is on, so it can be left.
  public var shouldShowFilters: Bool {
    !isSearchActive && (hasBothMessageTypes || hasUnreadChats || currentFilter == .unread)
      && !isLoadingConversations
  }

  /// Whether the Unread filter has nothing to show.
  public var showUnreadEmptyState: Bool {
    currentFilter == .unread && filteredConversations.isEmpty
  }

  /// Whether the "Archived" row shows under the list.
  public var showArchivedRow: Bool {
    archivedCount > 0 && !isSearchActive
  }

  /// Whether the list of conversations shows, with the filters or without.
  public var shouldShowConversations: Bool {
    !isSearchActive && !hasNoConversationsAtAll && !isLoadingConversations
  }

  /// Whether the search filters (Messages, Groups, People) show.
  public var shouldShowSearchFilters: Bool { isSearchActive && !availableSearchFilters.isEmpty }

  /// The search filters there are conversations for: Messages when there is a direct chat or the
  /// note to self, which is searched with the messages, Groups when there is a group, and People
  /// with any of them, for the contact search. With no visible conversation there is nothing to
  /// search and no filter.
  public var availableSearchFilters: [SearchFilter] {
    guard totalConversationCount > 0 else { return [] }
    var filters: [SearchFilter] = []
    if directMessageCount > 0 || noteToSelfCount > 0 { filters.append(.messages) }
    if groupCount > 0 { filters.append(.groups) }
    filters.append(.people)
    return filters
  }

  /// Whether the recent contacts show: the People filter with no query.
  public var shouldShowRecentContacts: Bool {
    isSearchActive && searchFilter == .people && !hasSearchQuery
  }

  /// Whether the people the search found show: the People filter with a query.
  public var shouldShowPeopleResults: Bool {
    isSearchActive && searchFilter == .people && hasSearchQuery
  }

  /// Whether the full empty state shows: no conversation at all.
  public var shouldShowFullEmptyState: Bool {
    !isSearchActive && hasNoConversationsAtAll && !isLoadingConversations
  }

  /// Whether a sheet of the tab is on screen: the recent contact's sheet or the new chat chooser.
  /// The screen adds the selection's dialogs, and tells `onModalStateChanged`.
  public var isAnyModalShowing: Bool {
    chatMenuState.shouldShowModal || showNewChatChooser
  }
}
