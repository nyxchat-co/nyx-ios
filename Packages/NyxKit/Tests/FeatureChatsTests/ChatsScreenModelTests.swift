import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureChats

/// What the Chats tab draws from its state: the branch of `ChatsScreen.kt`'s `when`, the rows'
/// models, the derived flags of `ChatsUiState`, the text styles and where the events go.
@MainActor
struct ChatsScreenModelTests {
  static func state(_ change: (inout ChatsUiState) -> Void) -> ChatsUiState {
    var state = ChatsUiState(
      filteredConversations: ChatsTestData.testConversations, directMessageCount: 2, groupCount: 1,
      isLoadingUser: false)
    change(&state)
    return state
  }

  // MARK: Content path

  @Test("a search with a query and nothing found shows the empty search, first of all")
  func searchEmpty() {
    let state = Self.state {
      $0.isSearchActive = true
      $0.searchQuery = "zzz"
    }
    #expect(ChatsContentPath(state) == .searchEmpty)
  }

  @Test("a failed search shows the failure before the empty search, a failed list before no chats")
  func failedPaths() {
    let search = Self.state {
      $0.isSearchActive = true
      $0.searchQuery = "zzz"
      $0.searchFailed = true
    }
    #expect(ChatsContentPath(search) == .searchFailed)
    let list = Self.state {
      $0.directMessageCount = 0
      $0.groupCount = 0
      $0.conversationsLoadFailed = true
    }
    #expect(ChatsContentPath(list) == .loadFailed)
  }

  @Test("the People filter shows the recent contacts with no query and the people with one")
  func peoplePaths() {
    let alice = ChatsTestData.contact("alice", "Alice")
    #expect(ChatsContentPath(Self.state { $0.isSearchActive = true }) == .recentContacts)
    let found = Self.state {
      $0.isSearchActive = true
      $0.searchQuery = "Al"
      $0.searchResults = [alice]
    }
    #expect(ChatsContentPath(found) == .peopleResults)
  }

  @Test("the Messages and Groups filters show the messages found, and the conversations before")
  func messagePaths() {
    for filter in [SearchFilter.messages, .groups] {
      let none = Self.state {
        $0.isSearchActive = true
        $0.searchFilter = filter
      }
      #expect(ChatsContentPath(none) == .searchConversations)
      let found = Self.state {
        $0.isSearchActive = true
        $0.searchFilter = filter
        $0.searchQuery = "station"
        $0.messageSearchResults = [ChatsTestData.searchResult("m-1", in: "2")]
      }
      #expect(ChatsContentPath(found) == .messageResults)
    }
  }

  @Test("out of search the list shows, under the filters when there are chats and groups")
  func conversationPaths() {
    #expect(ChatsContentPath(Self.state { _ in }) == .conversations(showsFilters: true))
    #expect(
      ChatsContentPath(Self.state { $0.groupCount = 0 }) == .conversations(showsFilters: false))
  }

  @Test("no conversation shows the empty state, and loading the spinner")
  func emptyAndLoading() {
    let empty = Self.state {
      $0.directMessageCount = 0
      $0.groupCount = 0
    }
    #expect(ChatsContentPath(empty) == .fullEmptyState)
    #expect(ChatsContentPath(Self.state { $0.isLoadingConversations = true }) == .loading)
  }

  // MARK: Rows

  @Test("a row finds its group's left members and removal by its id's code units")
  func rowModel() {
    let group = ChatsTestData.testConversations[1]
    let row = ConversationsSection.model(
      group, leftGroupMemberNames: ["2": ["bob": "Old Bob"]], removedGroupIds: ["2"])
    #expect(row.id == "2")
    #expect(row.title == "Team Chat")

    var closed = group
    closed.status = .closed
    #expect(
      ConversationsSection.model(closed, leftGroupMemberNames: [:], removedGroupIds: ["2"]).status
        == .groupRemoved)
    #expect(
      ConversationsSection.model(closed, leftGroupMemberNames: [:], removedGroupIds: []).status
        == .groupLeft)

    // "e\u{301}" is canonically "\u{E9}" to Swift, and another id to Kotlin.
    closed.id = "e\u{301}"
    #expect(
      ConversationsSection.model(closed, leftGroupMemberNames: [:], removedGroupIds: ["\u{E9}"])
        .status == .groupLeft)
  }

  @Test("a group row's preview credits a member who left by the name kept for them")
  func rowLeftMember() {
    var group = ChatsTestData.testConversations[1]
    group.lastMessage = Message(
      id: "m-1", conversationId: "2", senderId: "did:key:zCarol", content: "Bye", timestamp: 0,
      status: .delivered, type: .text)
    let row = ConversationsSection.model(
      group, leftGroupMemberNames: ["2": ["did:key:zCarol": "Carol"]], removedGroupIds: [])
    #expect(row.lastMessage?.groupSender == .named("Carol"))
  }

  // MARK: State

  @Test("the search offers Messages with a direct chat, Groups with a group, and People always")
  func availableSearchFilters() {
    #expect(Self.state { _ in }.availableSearchFilters == [.messages, .groups, .people])
    #expect(Self.state { $0.groupCount = 0 }.availableSearchFilters == [.messages, .people])
    #expect(Self.state { $0.directMessageCount = 0 }.availableSearchFilters == [.groups, .people])
  }

  @Test("with no visible conversation the search shows no filters")
  func noFiltersWithoutConversations() {
    let empty = Self.state {
      $0.isSearchActive = true
      $0.directMessageCount = 0
      $0.groupCount = 0
      $0.noteToSelfCount = 0
    }
    #expect(empty.availableSearchFilters.isEmpty)
    #expect(!empty.shouldShowSearchFilters)
  }

  @Test("each of the two sheets counts as a modal on screen")
  func modals() {
    #expect(!Self.state { _ in }.isAnyModalShowing)
    #expect(Self.state { $0.showNewChatChooser = true }.isAnyModalShowing)
    #expect(Self.state { $0.chatMenuState.shouldShowModal = true }.isAnyModalShowing)
  }

  @Test("the hidden chats' row is off until the secret code is typed")
  func hiddenRow() {
    #expect(!Self.state { _ in }.showHiddenChatsRow)
    #expect(Self.state { $0.showHiddenChatsRow = true }.showHiddenChatsRow)
  }

  @Test("the empty search reads the people with People and the messages otherwise")
  func searchEmptyByFilter() {
    let alice = ChatsTestData.contact("alice", "Alice")
    let people = Self.state {
      $0.isSearchActive = true
      $0.searchQuery = "Al"
      $0.messageSearchResults = [ChatsTestData.searchResult("m-1", in: "2")]
    }
    #expect(people.showSearchEmptyState)
    var found = people
    found.searchResults = [alice]
    #expect(!found.showSearchEmptyState)
    var messages = people
    messages.searchFilter = .messages
    #expect(!messages.showSearchEmptyState)
  }

  @Test("a blank query is no query")
  func blankQuery() {
    let state = Self.state {
      $0.isSearchActive = true
      $0.searchQuery = " \t"
    }
    #expect(!state.hasSearchQuery)
    #expect(state.shouldShowRecentContacts)
  }

  // MARK: Styles and layout

  @Test("the titles take Android's sizes and spacing over bodyLarge's 24 point line")
  func textStyles() {
    #expect(ChatsTextStyles.compactTitle.fontFamily == .bricolageGrotesque)
    #expect(ChatsTextStyles.compactTitle.fontSize == .ui(24))
    #expect(ChatsTextStyles.compactTitle.letterSpacing == .ui(-1.2))
    #expect(ChatsTextStyles.title.fontSize == .ui(36))
    #expect(ChatsTextStyles.title.letterSpacing == .ui(-1.8))
    #expect(ChatsTextStyles.emptyTitle == ChatsTextStyles.compactTitle)
    #expect(ChatsTextStyles.emptySubtitle == NyxTypography.ambient.merging(fontSize: .ui(16)))
    #expect(ChatsTextStyles.all.allSatisfy { $0.style.lineHeight == .ui(24) })
  }

  @Test("only the Bricolage titles ask for a line tighter than their font's")
  func tightLines() {
    let tight = ChatsTextStyles.all.filter { entry in
      entry.style.lineHeight < NyxFont.uiFont(for: entry.style).lineHeight - 0.5
    }
    #expect(Set(tight.map(\.name)) == ["compactTitle", "title", "emptyTitle"])
  }

  @Test("the header is padded 10 points over a list and 20 otherwise")
  func headerPadding() {
    #expect(ChatsLayout.headerVerticalPadding(isCompact: true) == 10)
    #expect(ChatsLayout.headerVerticalPadding(isCompact: false) == 20)
    #expect(ChatsLayout.newConversationFabIdentifier == "fab_new_conversation")
  }

  // MARK: Events

  @Test("each event goes to its closure")
  func router() {
    var calls: [String] = []
    let router = ChatsEventRouter(
      onOpenChat: { calls.append("chat \($0)") },
      onOpenChatAtMessage: { calls.append("message \($0) \($1)") },
      onNewContact: { calls.append("contact") },
      onCreateGroup: { calls.append("group") },
      onOpenDirectory: { calls.append("directory") }
    )

    router.handle(.openChat(conversationId: "1"))
    router.handle(.openChatAtMessage(conversationId: "2", messageId: "m-1"))
    for route in [
      NewConversationRoute.newContact, .newGroup, .newWhistle, .noteToSelf(conversationId: "3"),
    ] {
      router.handle(.newConversation(route))
    }

    #expect(calls == ["chat 1", "message 2 m-1", "contact", "group", "directory", "chat 3"])
  }
}
