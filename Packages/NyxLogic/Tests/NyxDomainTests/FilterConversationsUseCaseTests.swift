import Testing

@testable import NyxDomain

/// `FilterConversationsUseCase`: nyx-android's `FilterConversationsUseCaseTest`.
///
/// 1. Filtering by `ChatFilter` (ALL, MESSAGES, GROUPS).
/// 2. Search across conversation names, message content and participant names.
/// 3. Sorting by pinned status and update time.
/// 4. Empty lists and nil values.
@Suite
struct FilterConversationsUseCaseTests {
  private let useCase = FilterConversationsUseCase()
  private let testConversations = ChatFixtures.filterConversations()

  @Test("filter ALL returns all conversations sorted by pinned and updated time")
  func filterAll() {
    let result = useCase(conversations: testConversations, filter: .all)

    #expect(result.count == 4)
    #expect(result[0].isPinned)
    #expect(result[0].updatedAt >= result[1].updatedAt)
  }

  @Test("every filter leaves the note to self out: the screen pins its row on its own")
  func leavesTheNoteOut() {
    let note = ChatFixtures.conversation(
      "note", name: nil, participants: [], lastMessage: nil, isPinned: true, createdAt: 0,
      updatedAt: 9_999, type: .noteToSelf)
    let all = testConversations + [note]

    for filter in [ChatFilter.all, .messages, .groups] {
      #expect(!useCase(conversations: all, filter: filter).contains { $0.type == .noteToSelf })
    }
  }

  @Test("a hidden chat is neither listed nor found by a search")
  func hiddenChatIsNeverFound() {
    var hidden = ChatFixtures.conversation(
      "hidden", name: "Needle", participants: [], lastMessage: nil, isPinned: false, createdAt: 0,
      updatedAt: 9_999, type: .group)
    hidden.isHidden = true
    let all = testConversations + [hidden]

    #expect(!useCase(conversations: all, filter: .all).contains { $0.isHidden })
    #expect(useCase(conversations: all, filter: .all, searchQuery: "needle").isEmpty)
  }

  @Test("an archived chat is left out of the list and found by a search")
  func archivedChatIsOnlyFound() {
    var archived = testConversations[0]
    archived.id = "archived"
    archived.isArchived = true
    let all = testConversations + [archived]

    #expect(!useCase(conversations: all, filter: .all).contains { $0.id == "archived" })
    #expect(
      useCase(conversations: all, filter: .all, includeArchived: true).contains {
        $0.id == "archived"
      })
  }

  @Test("the Unread filter keeps unread and marked rows, and the rows it showed that were read")
  func unreadFilter() {
    var all = testConversations
    all[1].markedUnread = true

    #expect(Set(useCase(conversations: all, filter: .unread).map(\.id)) == ["1", "2", "4"])
    #expect(
      Set(useCase(conversations: all, filter: .unread, keeping: ["3"]).map(\.id))
        == ["1", "2", "3", "4"])
  }

  @Test("a search ignores the case and the accents of a name")
  func searchFoldsAccents() {
    let sasa = ChatFixtures.conversation(
      "sasa", name: "Saša", participants: [], lastMessage: nil, isPinned: false, createdAt: 0,
      updatedAt: 1, type: .group)

    #expect(
      useCase(conversations: [sasa], filter: .all, searchQuery: "  SASA ").map(\.id) == ["sasa"])
  }

  @Test("a search finds a nicknamed chat by the nickname and by the name the contact chose")
  func searchFindsNicknameAndRealName() {
    var chat = ChatFixtures.conversation(
      "nicked", name: nil,
      participants: [
        ChatFixtures.participant("current", "Current User", true),
        ChatFixtures.participant("bob", "Bob", false),
      ], lastMessage: nil, isPinned: false, createdAt: 0, updatedAt: 1, type: .direct)
    chat.nickname = "Brale"

    for query in ["brale", "BOB"] {
      #expect(
        useCase(conversations: [chat], filter: .all, searchQuery: query).map(\.id) == ["nicked"])
    }
    #expect(chat.displayName == "Brale")
  }

  @Test(
    "should keep only the conversations of the filter's type",
    arguments: [(ChatFilter.messages, ConversationType.direct), (.groups, .group)])
  func filterByType(filter: ChatFilter, type: ConversationType) {
    let result = useCase(conversations: testConversations, filter: filter)

    #expect(result.count == 2)
    #expect(result.allSatisfy { $0.type == type })
  }

  @Test("search filters by conversation display name")
  func searchByName() {
    let result = useCase(conversations: testConversations, filter: .all, searchQuery: "Alice")

    #expect(result.count == 1)
    #expect(result[0].displayName.contains("Alice"))
  }

  @Test("search filters by message content")
  func searchByContent() {
    let result = useCase(conversations: testConversations, filter: .all, searchQuery: "Hello")

    #expect(!result.isEmpty)
    #expect(result.contains { $0.lastMessage?.content.contains("Hello") == true })
  }

  @Test("search filters by participant names in group chats")
  func searchByParticipant() {
    let result = useCase(conversations: testConversations, filter: .all, searchQuery: "Bob")

    #expect(!result.isEmpty)
    #expect(result.contains { $0.participants.contains { $0.displayName.contains("Bob") } })
  }

  @Test(
    "an empty or missing search query returns all filtered conversations", arguments: ["", nil])
  func blankQuery(query: String?) {
    let result = useCase(conversations: testConversations, filter: .messages, searchQuery: query)

    #expect(result.count == useCase(conversations: testConversations, filter: .messages).count)
  }

  @Test("sorting prioritizes pinned conversations")
  func pinnedFirst() {
    let result = useCase(conversations: testConversations, filter: .all)

    let pinned = result.prefix { $0.isPinned }
    let unpinned = result.drop { $0.isPinned }
    #expect(!pinned.isEmpty)
    #expect(pinned.allSatisfy(\.isPinned) && unpinned.allSatisfy { !$0.isPinned })
  }

  @Test("empty conversation list returns empty result")
  func emptyList() {
    #expect(useCase(conversations: [], filter: .all).isEmpty)
  }

  @Test("filtering and searching combined work correctly")
  func filterAndSearch() {
    let result = useCase(conversations: testConversations, filter: .messages, searchQuery: "Alice")

    #expect(result.count == 1)
    #expect(result[0].type == .direct)
    #expect(result[0].displayName.contains("Alice"))
  }

  // MARK: Whistles belong to their own tab

  @Test("should exclude whistles from every filter branch")
  func noWhistles() {
    // A whistle that has been accepted, so nothing about its status would hide it.
    let conversations = testConversations + [ChatFixtures.whistle()]

    // The Chats tab is DIRECT and GROUP only.
    for filter in ChatFilter.allCases {
      let result = useCase(conversations: conversations, filter: filter)
      #expect(!result.contains { $0.type == .whistle }, "Whistle leaked into the \(filter) branch")
    }
  }

  @Test("should still return the other conversations when a whistle is present")
  func othersWithWhistle() {
    let conversations = testConversations + [ChatFixtures.whistle()]

    let result = useCase(conversations: conversations, filter: .all)

    #expect(result.count == testConversations.count)
  }

  @Test("should not surface a whistle through search")
  func noWhistleThroughSearch() {
    let conversations = testConversations + [ChatFixtures.whistle(name: "Demo News")]

    let result = useCase(conversations: conversations, filter: .all, searchQuery: "Demo News")

    // Search runs after the type filter, so there is no way back in.
    #expect(!result.contains { $0.type == .whistle })
  }

  // MARK: Kotlin's text rules

  @Test("should match a query by its code units, as Kotlin's contains does")
  func codeUnitSearch() {
    // Kotlin matches code units, so "Cafe" is found in "Cafe" followed by a combining acute, where
    // a match by characters would see "Café".
    let decomposed = ChatFixtures.conversation(
      "5", name: "Cafe\u{301}", participants: [], lastMessage: nil, isPinned: false, createdAt: 0,
      updatedAt: 0, type: .group)

    let result = useCase(conversations: [decomposed], filter: .all, searchQuery: "Cafe")

    #expect(result.map(\.id) == ["5"])
  }

  @Test("should keep conversations that sort equal in the order they came")
  func stableSort() {
    let first = ChatFixtures.conversation(
      "a", name: "A", participants: [], lastMessage: nil, isPinned: false, createdAt: 0,
      updatedAt: 5, type: .direct)
    let second = ChatFixtures.conversation(
      "b", name: "B", participants: [], lastMessage: nil, isPinned: false, createdAt: 0,
      updatedAt: 5, type: .direct)

    #expect(useCase(conversations: [first, second], filter: .all).map(\.id) == ["a", "b"])
    #expect(useCase(conversations: [second, first], filter: .all).map(\.id) == ["b", "a"])
  }
}
