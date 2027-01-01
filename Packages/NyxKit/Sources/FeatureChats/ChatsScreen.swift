import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The Chats tab.
///
/// The composition root drops it into the tab bar as Android's `MainScreen` does, with
/// `bottomContentPadding`, the height of the translucent bar the content scrolls behind, which the
/// tab spends as scroll padding and under the "+" button, and `onModalStateChanged`, told whether
/// a sheet is on screen so the root can blur what lies outside the tab. Opening a chat calls
/// `onOpenChat`, or `onOpenChatAtMessage` from a message the search found, "New chat" calls
/// `onNewContact`, "New group" calls `onCreateGroup`, where the root shows the app-wide
/// create-group modal, and "New whistle" calls `onOpenDirectory`: Android's `navigate(chatRoute)`, `navigate(chatRouteWithMessage)`,
/// `navigate(NEW_CONTACT)` and `globalModalManager.showCreateGroupModal()`. The "Hidden
/// chats" row, shown when the secret code is typed in the search, calls `onOpenHiddenChats`.
///
/// A long press on a row enters selection mode: the top bar counts the rows and selects all, the
/// action bar sits above the translucent bar, and Back leaves it (`ConversationSelection`).
///
/// The screen keeps the first view model it is given and starts it as it first appears
/// (`ChatsViewModel.onAppear()`, Android's `init`). The app-wide bars (low space, update) are not
/// the tab's: `AppTopBars` draws them above every screen.
public struct ChatsScreen: View {
  @State private var viewModel: ChatsViewModel
  private let standardReturn: StandardReturnViewModel?
  private let router: ChatsEventRouter
  private let bottomContentPadding: CGFloat
  private let onModalStateChanged: ((Bool) -> Void)?

  public init(
    viewModel: ChatsViewModel,
    standardReturn: StandardReturnViewModel? = nil,
    bottomContentPadding: CGFloat = NyxDimensions.bottomNavHeight,
    onModalStateChanged: ((Bool) -> Void)? = nil,
    onOpenChat: @escaping (_ conversationId: String) -> Void,
    onOpenChatAtMessage: @escaping (_ conversationId: String, _ messageId: String) -> Void,
    onNewContact: @escaping () -> Void,
    onCreateGroup: @escaping () -> Void,
    onOpenDirectory: @escaping () -> Void,
    onOpenHiddenChats: @escaping () -> Void = {},
    onOpenArchivedChats: @escaping () -> Void = {}
  ) {
    _viewModel = State(initialValue: viewModel)
    self.standardReturn = standardReturn
    router = ChatsEventRouter(
      onOpenChat: onOpenChat,
      onOpenChatAtMessage: onOpenChatAtMessage,
      onNewContact: onNewContact,
      onCreateGroup: onCreateGroup,
      onOpenDirectory: onOpenDirectory,
      onOpenHiddenChats: onOpenHiddenChats,
      onOpenArchivedChats: onOpenArchivedChats
    )
    self.bottomContentPadding = bottomContentPadding
    self.onModalStateChanged = onModalStateChanged
  }

  private var goBack: (() -> Void)? {
    guard let standardReturn, standardReturn.isShown else { return nil }
    return standardReturn.onGoBack
  }

  public var body: some View {
    ChatsStateView(
      state: viewModel.state,
      selection: viewModel.selection.state,
      bottomContentPadding: bottomContentPadding,
      actions: ChatsActions(viewModel: viewModel),
      onReturnFromStandard: goBack,
      onReturnRowDrawn: { standardReturn?.onRowDrawn() }
    )
    .conversationSelectionDialogs(viewModel.selection)
    .onAppear {
      viewModel.onAppear()
      viewModel.onChatListShown()
    }
    // Every sheet the tab can raise counts, as `MainScreen` blurs its bar only while one is up.
    .onChange(
      of: viewModel.state.isAnyModalShowing || viewModel.selection.state.hasDialog, initial: true
    ) { _, isAnyModalShowing in
      onModalStateChanged?(isAnyModalShowing)
    }
    .task {
      for await event in viewModel.events {
        router.handle(event)
      }
    }
  }
}

/// Hands the view model's events to the composition root's closures: where Android's view model
/// calls its `NavigationHandler` and `GlobalModalManager`.
@MainActor
struct ChatsEventRouter {
  let onOpenChat: (_ conversationId: String) -> Void
  let onOpenChatAtMessage: (_ conversationId: String, _ messageId: String) -> Void
  let onNewContact: () -> Void
  let onCreateGroup: () -> Void
  let onOpenDirectory: () -> Void
  var onOpenHiddenChats: () -> Void = {}
  var onOpenArchivedChats: () -> Void = {}

  func handle(_ event: ChatsEvent) {
    switch event {
    case .openChat(let conversationId):
      onOpenChat(conversationId)
    case .openChatAtMessage(let conversationId, let messageId):
      onOpenChatAtMessage(conversationId, messageId)
    case .newConversation(let route):
      route.open(
        onNewContact: onNewContact, onCreateGroup: onCreateGroup, onOpenDirectory: onOpenDirectory,
        onOpenChat: onOpenChat)
    case .openHiddenChats:
      onOpenHiddenChats()
    case .openArchivedChats:
      onOpenArchivedChats()
    }
  }
}

/// What the tab shows under its header and filters: the branches of Android's `when`, in its
/// order, the first that holds winning.
enum ChatsContentPath: Hashable {
  /// The search itself failed: not "no results", and the same query can be asked again.
  case searchFailed
  /// A search with a query found nothing for its filter: `SearchEmptyState`.
  case searchEmpty
  /// The People filter with no query: the recent contacts.
  case recentContacts
  /// The People filter with a query: the people the search found.
  case peopleResults
  /// The Messages or Groups filter with a query: the messages the search found.
  case messageResults
  /// Searching, with no results to show yet: the conversations the search filter keeps.
  case searchConversations
  /// No conversation at all.
  case fullEmptyState
  /// The conversations, under the chat filters when `showsFilters`.
  case conversations(showsFilters: Bool)
  /// The list could not be read and none was held: not "no chats".
  case loadFailed
  /// The conversations are loading: the spinner.
  case loading
  /// None of the above: the empty state.
  case emptyState

  init(_ state: ChatsUiState) {
    self =
      if state.showSearchFailedState {
        .searchFailed
      } else if state.showSearchEmptyState {
        .searchEmpty
      } else if state.shouldShowRecentContacts {
        .recentContacts
      } else if state.shouldShowPeopleResults {
        .peopleResults
      } else if state.shouldShowMessageSearchResults {
        .messageResults
      } else if state.isSearchActive {
        .searchConversations
      } else if state.showLoadFailedState {
        .loadFailed
      } else if state.shouldShowFullEmptyState {
        .fullEmptyState
      } else if state.shouldShowConversations {
        .conversations(showsFilters: state.shouldShowFilters)
      } else if state.isLoadingConversations {
        .loading
      } else {
        .emptyState
      }
  }
}

/// The text styles of the tab, each the style Compose resolves for the `Text` of
/// `ChatsScreen.kt`: a `Text` given no `style` takes `LocalTextStyle`, which `MaterialTheme` sets
/// to `typography.bodyLarge` (Inter 16/24), and merges its own attributes into it, so each keeps
/// the 24 point line.
enum ChatsTextStyles {
  /// The small title of the tab's header, which the share picker's takes too: 24 sp, -1.2 sp.
  static let compactTitle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  /// The empty state's title, `chats_empty_title`: 24 sp, -1.2 sp.
  static let emptyTitle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  /// The empty state's subtitle, `chats_empty_subtitle`: Inter 16 sp.
  static let emptySubtitle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))

  /// Every style with its name, for the tests.
  static let all: [(name: String, style: NyxTextStyle)] = [
    ("compactTitle", compactTitle),
    ("emptyTitle", emptyTitle),
    ("emptySubtitle", emptySubtitle),
  ]
}

/// The tab's sizes and alphas, Android's literals.
enum ChatsLayout {
  /// The filter rows' vertical padding, 10 dp.
  static let filtersVerticalPadding: CGFloat = .ui(10)
  /// Between two filters, 12 dp.
  static let filterSpacing: CGFloat = .ui(12)
  /// The recent contacts' padding, 20 dp across and 30 dp down.
  static let recentContactsVerticalPadding: CGFloat = .ui(30)
  /// The people the search found: padded 30 dp down, and 30 dp apart.
  static let peopleResultsSpacing: CGFloat = .ui(30)
  /// The messages the search found: padded 10 dp down.
  static let messageResultsVerticalPadding: CGFloat = .ui(10)
  /// The list of conversations: padded 10 dp at its top.
  static let conversationsTopPadding: CGFloat = .ui(10)
  /// The spinner over the conversations while they load, padded 40 dp.
  static let conversationsSpinnerPadding: CGFloat = .ui(40)
  /// White at 0.7: the spinners.
  static let spinnerAlpha: Float = 0.7
  /// White at 0.75: the empty state's subtitle.
  static let emptySubtitleAlpha: Float = 0.75
  /// The "+" button's test tag.
  static let newConversationFabIdentifier = NyxTestTags.newConversationFab
}

/// The view model's handlers the screen calls, so a preview can draw the screen without one.
@MainActor
struct ChatsActions {
  var onSearchQueryChanged: (String) -> Void = { _ in }
  var onSearchActivated: () -> Void = {}
  var onSearchDeactivated: () -> Void = {}
  var onSearchFilterSelected: (SearchFilter) -> Void = { _ in }
  var onFilterSelected: (ChatFilter) -> Void = { _ in }
  var onContactClicked: (RecentContact) -> Void = { _ in }
  var onRecentContactLongPressed: (RecentContact) -> Void = { _ in }
  var onMessageSearchResultClicked: (MessageSearchResult) -> Void = { _ in }
  var onConversationClicked: (String) -> Void = { _ in }
  var onHistoryClicked: () -> Void = {}
  var onConversationLongPressed: (Conversation) -> Void = { _ in }
  var onStartNewChat: () -> Void = {}
  var onNewChatChooserDismissed: () -> Void = {}
  var onNewDirectChatSelected: () -> Void = {}
  var onNewGroupSelected: () -> Void = {}
  var onNewWhistleSelected: () -> Void = {}
  var onNoteToSelfClicked: () -> Void = {}
  var onNewNoteToSelfSelected: () -> Void = {}
  var onChatMenuDismissed: () -> Void = {}
  var onChatMenuActionClicked: (ConversationAction) -> Void = { _ in }
  var onHiddenChatsRowClicked: () -> Void = {}
  var onArchivedRowClicked: () -> Void = {}
  var onSelectAll: () -> Void = {}
  var onSelectionExit: () -> Void = {}
  var onSelectionAction: (ConversationAction) -> Void = { _ in }
  var onRetrySearch: () -> Void = {}
  var onRetryLoadConversations: () -> Void = {}

  init() {}

  init(viewModel: ChatsViewModel) {
    onRetrySearch = viewModel.onRetrySearch
    onRetryLoadConversations = viewModel.onRetryLoadConversations
    onSearchQueryChanged = viewModel.onSearchQueryChanged
    onSearchActivated = viewModel.onSearchActivated
    onSearchDeactivated = viewModel.onSearchDeactivated
    onSearchFilterSelected = viewModel.onSearchFilterSelected
    onFilterSelected = viewModel.onFilterSelected
    onContactClicked = viewModel.onContactClicked
    onRecentContactLongPressed = viewModel.onRecentContactLongPressed
    onMessageSearchResultClicked = viewModel.onMessageSearchResultClicked
    onConversationClicked = viewModel.onConversationClicked
    onHistoryClicked = viewModel.onHistoryClicked
    onConversationLongPressed = viewModel.onConversationLongPressed
    onStartNewChat = viewModel.onStartNewChat
    onNewChatChooserDismissed = viewModel.onNewChatChooserDismissed
    onNewDirectChatSelected = viewModel.onNewDirectChatSelected
    onNewGroupSelected = viewModel.onNewGroupSelected
    onNewWhistleSelected = viewModel.onNewWhistleSelected
    onNoteToSelfClicked = viewModel.onNoteToSelfClicked
    onNewNoteToSelfSelected = viewModel.onNewNoteToSelfSelected
    onChatMenuDismissed = viewModel.onChatMenuDismissed
    onChatMenuActionClicked = viewModel.onChatMenuActionClicked
    onHiddenChatsRowClicked = viewModel.onHiddenChatsRowClicked
    onArchivedRowClicked = viewModel.onArchivedRowClicked
    onSelectAll = viewModel.onSelectAllClicked
    onSelectionExit = viewModel.selection.exit
    onSelectionAction = viewModel.selection.onAction
  }
}

/// `ChatsScreen` drawn from a state, so a preview can show any: the screen's `Box`, with the "+"
/// button over its column, and the sheets over it.
struct ChatsStateView: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  let state: ChatsUiState
  /// The selection of the list: its checkmarks, count and action bar.
  var selection = ConversationSelectionState()
  let bottomContentPadding: CGFloat
  let actions: ChatsActions
  /// The tap on the way back from Standard, or nil while there is no row.
  var onReturnFromStandard: (() -> Void)?
  var onReturnRowDrawn: () -> Void = {}

  /// A chosen filter keeps its row in sight, and so does VoiceOver, where the pull that brings the
  /// row in cannot be found.
  private var filtersPinned: Bool { state.currentFilter != .all || voiceOver }

  /// The search opens on People, the filter that leaves its row to the pull.
  private var searchFiltersPinned: Bool { state.searchFilter != .people || voiceOver }

  var body: some View {
    ZStack {
      ZStack(alignment: .bottomTrailing) {
        TabHeaderScaffold(
          title: L10n.string(.chatsScreenTitle),
          titleColor: theme.colors.content,
          background: theme.colors.background,
          showsHeader: !state.isSearchActive,
          isSelecting: selection.isSelecting
        ) {
          // Always there: the secret code is typed in this search, so the header looks the same
          // whether or not a conversation is visible.
          NyxIconButton(action: actions.onSearchActivated) {
            NyxIconView(
              icon: .search,
              size: NyxDimensions.iconSizeMedium,
              label: L10n.string(.searchConversations)
            )
            .foregroundStyle(theme.colors.content)
          }
        } selection: {
          selectionBar
        } bar: {
          if selection.isSelecting {
            selectionBar
          } else {
            SearchHeader(
              query: state.searchQuery,
              onQueryChange: actions.onSearchQueryChanged,
              onBack: actions.onSearchDeactivated
            )
          }
        } accessory: {
          headerStrips
        } content: {
          content
        }
        // A drag of the search's list lowers the keyboard: the list must not change its height then
        .ignoresSafeArea(.keyboard)

        // The actions of the selection, above the translucent bar
        if selection.isSelecting {
          ConversationActionBar(actions: selection.actions, onAction: actions.onSelectionAction)
            .padding(.bottom, bottomContentPadding)
        } else {
          newChatButton
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.colors.background.color.ignoresSafeArea())
      // Android blurs the tab behind each of its sheets, which it hands its Haze state.
      .modalBlur(state.isAnyModalShowing || selection.hasDialog)

      if state.showNewChatChooser {
        NewChatChooserSheet(
          onDismiss: actions.onNewChatChooserDismissed,
          onNewChatClick: actions.onNewDirectChatSelected,
          onNewGroupClick: actions.onNewGroupSelected,
          onNewWhistleClick: actions.onNewWhistleSelected,
          onNoteToSelfClick: actions.onNewNoteToSelfSelected
        )
      }

      // The sheet of a recent contact's conversation: the same actions as the selection bar
      if state.chatMenuState.shouldShowModal,
        let conversation = state.chatMenuState.selectedConversation
      {
        ChatMenuModal(
          chat: ChatItemModel(conversation: conversation),
          onDismiss: actions.onChatMenuDismissed,
          onAction: { _ in },
          actions: ConversationActions.available(selection: [conversation], inHiddenList: false),
          onConversationAction: actions.onChatMenuActionClicked
        )
      }
    }
  }

  /// The "+" button, bottom right, clearing the translucent bar.
  private var newChatButton: some View {
    GlassButton(
      "",
      size: .large,
      icon: .messageCirclePlus,
      iconSize: 32,
      isRound: true,
      contentDescription: L10n.string(.contentDescNewConversation),
      action: actions.onStartNewChat
    )
    .accessibilityIdentifier(ChatsLayout.newConversationFabIdentifier)
    .padding(.trailing, NyxDimensions.contentPaddingHorizontal)
    .padding(.bottom, bottomContentPadding + NyxDimensions.bottomBarFabSpacing)
  }

  private var selectionBar: some View {
    SelectionTopBar(
      count: selection.count,
      onExit: actions.onSelectionExit,
      onSelectAll: actions.onSelectAll
    )
  }

  /// What stands between the header and the list.
  @ViewBuilder
  private var headerStrips: some View {
    // The right secret code is typed: the one row that opens the hidden list
    if state.isSearchActive && state.showHiddenChatsRow && !selection.isSelecting {
      HiddenChatsRow(onClick: actions.onHiddenChatsRowClicked)
    }
    if let onReturnFromStandard, !selection.isSelecting, !state.isSearchActive {
      StandardReturnRow(onDrawn: onReturnRowDrawn, onTap: onReturnFromStandard)
    }
    if case .conversations = ChatsContentPath(state) {
      historyStrip
    }
    if case .conversations = ChatsContentPath(state), let move = state.moveProgress {
      WhistleBanner(message: L10n.string(Self.bannerKey(move), move.moved, move.total))
    }
  }

  /// Where the messages of a linked device are, until those of the main device are here; while
  /// they are waited for, a tap tries now.
  @ViewBuilder
  private var historyStrip: some View {
    switch state.history {
    case .receiving:
      WhistleBanner(message: L10n.string(.linkedHistoryReceiving))
    case .trying, .waiting, .failed: historyButton(.linkedHistoryBanner)
    case .needsTap: historyButton(.linkedHistoryOnTap)
    // The person tapped and it is being asked for: there is nothing more to tap
    case .asking: WhistleBanner(message: L10n.string(.linkedHistoryWaiting))
    case .noSpace: historyButton(.backupErrorNoSpace)
    case .settled, nil:
      EmptyView()
    }
  }

  private func historyButton(_ message: L10nKey) -> some View {
    Button(action: actions.onHistoryClicked) {
      WhistleBanner(message: L10n.string(message))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  /// The column's rest, Android's `weight(1f)`.
  private var content: some View {
    Group {
      switch ChatsContentPath(state) {
      case .searchFailed:
        VStack(spacing: 0) {
          searchFilters
          LoadFailedSection(title: .chatsSearchFailedTitle, onRetry: actions.onRetrySearch)
        }
        .belowTabHeader()
      case .searchEmpty, .recentContacts, .peopleResults, .messageResults, .searchConversations:
        FilterRevealList(isPinned: searchFiltersPinned) {
          searchFilters
        } content: {
          searchContent
        }
      case .loadFailed:
        LoadFailedSection(title: .errorStateChatsTitle, onRetry: actions.onRetryLoadConversations)
          .belowTabHeader()
      case .fullEmptyState, .emptyState:
        ChatsEmptyState()
          .belowTabHeader()
      case .conversations(let showsFilters):
        FilterRevealList(isPinned: filtersPinned) {
          if showsFilters {
            FiltersSection(
              currentFilter: state.currentFilter, onFilterSelected: actions.onFilterSelected)
          }
        } content: {
          if state.showUnreadEmptyState {
            FilterEmptyState(title: L10n.string(.filterUnreadEmpty))
          } else {
            conversationsSection
          }
        }
      case .loading:
        ChatsSpinner()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .belowTabHeader()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }

  @ViewBuilder
  private var searchFilters: some View {
    if state.shouldShowSearchFilters {
      SearchFiltersSection(
        currentFilter: state.searchFilter,
        availableFilters: state.availableSearchFilters,
        onFilterSelected: actions.onSearchFilterSelected)
    }
  }

  @ViewBuilder
  private var searchContent: some View {
    if state.showSearchEmptyState {
      SearchEmptyState(query: state.searchQuery)
    } else if state.shouldShowRecentContacts {
      if !state.recentContacts.isEmpty {
        RecentContactsSection(
          recentContacts: state.recentContacts,
          onContactClick: actions.onContactClicked,
          onContactLongClick: actions.onRecentContactLongPressed
        )
        .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        .padding(.vertical, ChatsLayout.recentContactsVerticalPadding)
      }
    } else if state.shouldShowPeopleResults {
      PeopleSearchResultsSection(
        searchResults: state.searchResults,
        searchQuery: state.searchQuery,
        onContactClick: actions.onContactClicked
      )
    } else if state.shouldShowMessageSearchResults {
      MessageSearchResultsSection(
        searchResults: state.messageSearchResults,
        searchQuery: state.searchQuery,
        onResultClick: actions.onMessageSearchResultClicked
      )
    } else {
      conversationsSection
    }
  }

  private var conversationsSection: some View {
    ConversationsSection(
      conversations: state.filteredConversations,
      leftGroupMemberNames: state.leftGroupMemberNames,
      removedGroupIds: state.removedGroupIds,
      mailboxChatIds: state.mailboxChatIds,
      isLoading: state.isLoadingConversations,
      noteToSelf: state.noteToSelf,
      archivedCount: state.showArchivedRow && !selection.isSelecting ? state.archivedCount : 0,
      searchQuery: state.searchQuery,
      selectedIds: selection.selectedIds,
      bottomContentPadding: bottomContentPadding,
      onNoteToSelfClick: actions.onNoteToSelfClicked,
      onArchivedRowClick: actions.onArchivedRowClicked,
      // The stand-in row, before the note exists, has nothing to act on
      onNoteToSelfLongClick: state.noteToSelfExists ? actions.onConversationLongPressed : nil,
      onConversationClick: actions.onConversationClicked,
      onConversationLongClick: actions.onConversationLongPressed
    )
  }

  /// The strip's text: the move onto mailboxes or back, and whether it only waits for the contacts.
  static func bannerKey(_ move: MailboxMigrationProgress) -> L10nKey {
    switch (move.back, move.onlyWaiting) {
    case (false, false): .maxAnonymityListBanner
    case (false, true): .maxAnonymityListBannerWaiting
    case (true, false): .maxAnonymityListBannerBack
    case (true, true): .maxAnonymityListBannerBackWaiting
    }
  }
}

// MARK: - Previews

/// The states the previews draw.
enum ChatsPreview {
  static let now = Int64(Date().timeIntervalSince1970 * 1000)

  static func participant(_ userId: String, _ name: String, isCurrentUser: Bool = false)
    -> Participant
  {
    Participant(
      userId: userId, displayName: name, avatarUrl: nil, role: .member, joinedAt: 0,
      isCurrentUser: isCurrentUser)
  }

  static func message(_ conversationId: String, from senderId: String, _ content: String)
    -> Message
  {
    Message(
      id: "m-\(conversationId)", conversationId: conversationId, senderId: senderId,
      content: content, timestamp: now - 3_600_000, status: .delivered, type: .text)
  }

  static let conversations: [Conversation] = [
    Conversation(
      id: "1", name: "Ana Marić",
      participants: [
        participant("me", "Me", isCurrentUser: true), participant("ana", "Ana Marić"),
      ],
      lastMessage: message("1", from: "ana", "See you at the station"), unreadCount: 2,
      isPinned: false, createdAt: 0, updatedAt: now, type: .direct,
      status: .active, avatarUrl: nil),
    Conversation(
      id: "2", name: "Book club",
      participants: [participant("me", "Me", isCurrentUser: true), participant("marko", "Marko")],
      lastMessage: message("2", from: "marko", "Chapter five tonight"), unreadCount: 0,
      isPinned: false, mutedUntil: .max, createdAt: 0, updatedAt: now, type: .group,
      status: .active, avatarUrl: nil),
  ]

  static func state(_ change: (inout ChatsUiState) -> Void = { _ in }) -> ChatsUiState {
    var state = ChatsUiState(
      displayName: "Me", filteredConversations: conversations, directMessageCount: 1,
      groupCount: 1, isLoadingUser: false)
    change(&state)
    return state
  }
}

#Preview("ChatsScreen") {
  ChatsStateView(
    state: ChatsPreview.state(), bottomContentPadding: NyxDimensions.bottomNavHeight,
    actions: ChatsActions()
  )
  .nyxTheme()
}

#Preview("ChatsScreen, empty") {
  ChatsStateView(
    state: ChatsUiState(isLoadingUser: false), bottomContentPadding: NyxDimensions.bottomNavHeight,
    actions: ChatsActions()
  )
  .nyxTheme()
}

#Preview("ChatsScreen, loading") {
  ChatsStateView(
    state: ChatsUiState(isLoadingConversations: true),
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: ChatsActions()
  )
  .nyxTheme()
}

#Preview("ChatsScreen, search") {
  ChatsStateView(
    state: ChatsPreview.state {
      $0.isSearchActive = true
      $0.recentContacts = [
        RecentContact(
          userId: "ana", conversationId: "chat-ana", displayName: "Ana Marić", avatarUrl: nil,
          lastContactedAt: 0)
      ]
    },
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: ChatsActions()
  )
  .nyxTheme()
}

#Preview("ChatsScreen, new chat chooser") {
  ChatsStateView(
    state: ChatsPreview.state { $0.showNewChatChooser = true },
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: ChatsActions()
  )
  .nyxTheme()
}
