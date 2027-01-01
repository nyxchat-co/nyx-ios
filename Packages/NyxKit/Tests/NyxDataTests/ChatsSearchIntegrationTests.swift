import FeatureChats
import NyxDesignSystem
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// The Chats tab's search over the real stores: the view model with the real search use cases,
/// over the recent contacts repository and the message repository on an encrypted database. The
/// filters are driven as the screen drives them: the search opens, a filter is picked, a query is
/// typed and the pause that follows it runs out.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatsSearchIntegrationTests {
  private static let me = Participant(
    userId: "did:key:zMe", displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
    isCurrentUser: true)
  private static let ana = Participant(
    userId: "did:key:zAna", displayName: "Ana Marić", avatarUrl: nil, role: .member, joinedAt: 0,
    isCurrentUser: false)
  private static let marko = Participant(
    userId: "did:key:zMarko", displayName: "Marko", avatarUrl: nil, role: .member, joinedAt: 0,
    isCurrentUser: false)

  /// The pause after the last keystroke, `ChatsViewModel.searchDebounceDelay`: 300 ms.
  private static let debounce = Duration.milliseconds(300)

  private let harness: MessageHarness
  private let clock = TestClock()
  private let viewModel: ChatsViewModel

  init() async throws {
    harness = try MessageHarness()
    harness.groups.stub { stubs in
      stubs.getLeftMemberNames = { TestStreams.of([String: [String: String]]()) }
    }
    let recentContacts = RecentContactsRepositoryImpl(
      conversationStore: harness.db.conversations,
      groupMemberStore: harness.db.groupMembers)
    let filter = FilterConversationsUseCase()
    let messages = harness.repository
    viewModel = ChatsViewModel(
      getUserProfileUseCase: StubNoParamsUseCase(GetUserProfileUseCase.Result.noUser),
      getConversationsUseCase: GetConversationsUseCase(messageRepository: messages),
      filterConversationsUseCase: filter,
      searchConversationsUseCase: SearchConversationsUseCase(filterConversationsUseCase: filter),
      getRecentContactsUseCase: GetRecentContactsUseCase(recentContactsRepository: recentContacts),
      searchPeopleUseCase: SearchPeopleUseCase(recentContactsRepository: recentContacts),
      searchMessagesUseCase: SearchMessagesUseCase(
        messageRepository: messages, groupRepository: harness.groups),
      matchHiddenCodeUseCase: StubUseCase<String, Bool>(false),
      openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: messages),
      hiddenReveal: HiddenReveal(),
      selection: ConversationSelection(
        deleteConversation: StubUseCase<
          DeleteConversationUseCase.Params, DeleteConversationUseCase.Result
        >(.success),
        closeWhistle: { _ in .success(()) },
        change: ChangeConversationsUseCase(messageRepository: messages),
        askSuccessor: StubUseCase<String, SuccessorChoice?>(nil),
        isHiddenCodeSet: StubNoParamsUseCase(false),
        setHiddenCode: StubUseCase<SetHiddenCodeUseCase.Params, Void>(()),
        matchHiddenCode: StubUseCase<String, Bool>(false),
        stepUp: PinStepUpTesting.stepUp().prompt(),
        notReady: { StubChatSetups().observeNotReady() }),
      getConversationForContactUseCase: StubUseCase<String, Conversation?>(nil),
      getLeftGroupMemberNamesUseCase: StubNoParamsUseCase<
        AsyncThrowingStream<[String: [String: String]], any Error>
      >(answer: { TestStreams.of([String: [String: String]]()) }),
      getGroupsWeWereRemovedFromUseCase: StubNoParamsUseCase<
        AsyncThrowingStream<Set<String>, any Error>
      >(answer: { TestStreams.of(Set<String>()) }),
      clock: clock)

    try await harness.db.insert(
      conversationRecord(id: "c-ana", participants: [Self.me, Self.ana], timestamp: 3_000),
      conversationRecord(
        id: "g-book", type: .group, name: "Book club", participants: [Self.me, Self.marko],
        timestamp: 2_000))
    for (id, conversation, sender, content, at) in [
      ("m1", "c-ana", Self.ana.userId, "Hello world from Ana", 1_000),
      ("m2", "c-ana", Self.me.userId, "It is 100% sure", 1_100),
      ("m3", "c-ana", Self.ana.userId, "It is 1005 sure", 1_200),
      ("m4", "c-ana", Self.me.userId, "see snake_case here", 1_300),
      ("m5", "c-ana", Self.ana.userId, "see snakeXcase here", 1_400),
      ("g1", "g-book", Self.marko.userId, "Chapter five tonight", 1_500),
      ("m6", "c-ana", Self.ana.userId, "Šta radiš danas?", 1_600),
    ] {
      try await harness.db.store(
        message(
          id, in: conversation, from: sender, content: content, at: Int64(at), status: .sent))
    }

    viewModel.onAppear()
    #expect(
      await waitUntil {
        viewModel.state.directMessageCount == 1 && !viewModel.state.isLoadingConversations
      })
    // The first query's pause runs out
    #expect(await waitUntil { clock.sleeperCount >= 1 })
    clock.advance(by: Self.debounce)
    viewModel.onSearchActivated()
  }

  /// Types `query` under `filter` and lets the pause run out.
  private func search(_ query: String, under filter: SearchFilter) async {
    viewModel.onSearchFilterSelected(filter)
    viewModel.onSearchQueryChanged(query)
    await waitUntil { clock.sleeperCount >= 1 }
    clock.advance(by: Self.debounce)
  }

  private func messageIds() async -> [String] {
    await waitUntil { !viewModel.state.messageSearchResults.isEmpty }
    return viewModel.state.messageSearchResults.map(\.messageId)
  }

  @Test("the People filter finds a person by a part of their name, whatever the case")
  func peopleFilter() async {
    await search("ana m", under: .people)

    #expect(await waitUntil { !viewModel.state.searchResults.isEmpty })
    #expect(viewModel.state.searchResults.map(\.userId) == ["did:key:zAna"])
    #expect(viewModel.state.searchResults.map(\.displayName) == ["Ana Marić"])
  }

  @Test("the People filter ignores the space a keyboard adds after a picked word")
  func peopleFilterTrimsQuery() async {
    await search("ana ", under: .people)

    #expect(await waitUntil { !viewModel.state.searchResults.isEmpty })
    #expect(viewModel.state.searchResults.map(\.displayName) == ["Ana Marić"])
  }

  @Test("the Messages filter finds the messages of direct chats by their text")
  func messagesFilter() async {
    await search("world", under: .messages)

    #expect(await messageIds() == ["m1"])
  }

  @Test("the Groups filter finds the messages of groups by their text")
  func groupsFilter() async {
    await search("chapter", under: .groups)

    #expect(await messageIds() == ["g1"])
  }

  @Test(
    "a query is text to find: % and _ are no wildcards, and a letter outside ASCII matches its other case",
    arguments: [("100%", "m2"), ("snake_c", "m4"), ("šta", "m6")])
  func queryIsPlainText(query: String, found: String) async {
    await search(query, under: .messages)

    #expect(await messageIds() == [found])
  }

  @Test("the Groups filter matches the case of a letter outside ASCII too")
  func groupsNonAsciiCase() async throws {
    try await harness.db.store(
      message("g2", in: "g-book", from: Self.marko.userId, content: "ČITAMO večeras", at: 1_700))

    await search("čitamo", under: .groups)

    #expect(await messageIds() == ["g2"])
  }

  @Test("a hidden conversation leaves the list, the people search and the message search")
  func hiddenConversationIsGone() async throws {
    // Given the conversation is found before it is hidden
    await search("world", under: .messages)
    #expect(await messageIds() == ["m1"])
    viewModel.onSearchFilterSelected(.people)
    viewModel.onSearchQueryChanged("ana")
    await waitUntil { clock.sleeperCount >= 1 }
    clock.advance(by: Self.debounce)
    #expect(await waitUntil { !viewModel.state.searchResults.isEmpty })

    // When it is hidden
    try await harness.repository.setConversationsHidden(
      conversationIds: ["c-ana"], hidden: true)

    // Then it is in no list the screen reads
    #expect(await waitUntil { viewModel.state.directMessageCount == 0 })
    #expect(await waitUntil { viewModel.state.searchResults.isEmpty })
    await search("world", under: .messages)
    #expect(await waitUntil { viewModel.state.messageSearchResults.isEmpty })
  }

  @Test("a conversation revealed again comes back to the list")
  func revealedConversationComesBack() async throws {
    try await harness.repository.setConversationsHidden(
      conversationIds: ["c-ana"], hidden: true)
    #expect(await waitUntil { viewModel.state.directMessageCount == 0 })

    try await harness.repository.setConversationsHidden(
      conversationIds: ["c-ana"], hidden: false)

    #expect(await waitUntil { viewModel.state.directMessageCount == 1 })
  }
}
