import NyxDesignSystem
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureChats
@testable import NyxDomain

/// What the port of `ChatsViewModel` adds to nyx-android's suite, or pins where Android's tests
/// do not reach: the start at the first appearance, the debounce, the restart of a search, the
/// message search, the events and the sheets, and how each job ends on a failure and on a
/// cancellation.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatsViewModelPortTests {
  private let fixture = ChatsFixture()

  // MARK: Starting

  @Test("should do nothing until the screen appears")
  func nothingBeforeAppearing() async {
    // When
    let viewModel = fixture.makeViewModel()

    // Then
    #expect(viewModel.runningJobCount == 0)
    #expect(fixture.getUserProfile.callCount == 0)
    #expect(fixture.getConversations.callCount == 0)
    #expect(fixture.getRecentContacts.callCount == 0)
    #expect(fixture.getLeftGroupMemberNames.callCount == 0)
    #expect(fixture.getGroupsWeWereRemovedFrom.callCount == 0)
    #expect(viewModel.state == ChatsUiState())
  }

  @Test("should start loading only the first time the screen appears")
  func startsOnce() async {
    // Given
    let viewModel = await fixture.loadedViewModel()

    // When
    viewModel.onAppear()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(fixture.getUserProfile.callCount == 1)
    #expect(fixture.getConversations.callCount == 1)
    #expect(fixture.getRecentContacts.callCount == 1)
    #expect(fixture.getLeftGroupMemberNames.callCount == 1)
    #expect(fixture.getGroupsWeWereRemovedFrom.callCount == 1)
  }

  @Test("should mark the conversations loading as the screen appears, before a job runs")
  func loadingAtOnce() {
    // When
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()

    // Then
    #expect(viewModel.state.isLoadingConversations)
    #expect(viewModel.state.isLoading)
  }

  @Test("should filter the conversations only once the first query has settled, as combine waits")
  func filtersAfterFirstDebounce() async {
    // Given
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()

    // When the loads have run and the debounce has not
    await runCurrent(viewModel, clock: fixture.clock)

    // Then the counts are in and the list is not
    #expect(viewModel.state.directMessageCount == 2)
    #expect(viewModel.state.groupCount == 1)
    #expect(viewModel.state.filteredConversations.isEmpty)

    // When the debounce runs out
    fixture.clock.advance(by: ChatsViewModel.searchDebounceDelay)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then the list is the filter's, pinned first and then the latest
    #expect(viewModel.state.filteredConversations.map(\.id) == ["1", "2", "3"])
  }

  // MARK: Debounce and search

  @Test("should take a query only once it has stayed unchanged for 300 ms")
  func debounce() async {
    // Given
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // When the query is typed and 299 ms pass
    viewModel.onSearchQueryChanged("Alice")
    await runCurrent(viewModel, clock: fixture.clock)
    fixture.clock.advance(by: .milliseconds(299))
    await runCurrent(viewModel, clock: fixture.clock)

    // Then the state shows the query, and nothing filters or searches by it yet
    #expect(viewModel.state.searchQuery == "Alice")
    #expect(viewModel.state.filteredConversations.count == 3)
    #expect(fixture.searchPeople.calls.isEmpty)

    // When the last millisecond passes
    fixture.clock.advance(by: .milliseconds(1))
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(viewModel.state.filteredConversations.map(\.id) == ["1"])
    #expect(fixture.searchPeople.calls == [.init(query: "Alice")])
  }

  @Test("should start the wait again on every edit, and search for the last query alone")
  func debounceRestarts() async {
    // Given
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()

    // When
    viewModel.onSearchQueryChanged("A")
    await runCurrent(viewModel, clock: fixture.clock)
    fixture.clock.advance(by: .milliseconds(200))
    viewModel.onSearchQueryChanged("Al")
    await runCurrent(viewModel, clock: fixture.clock)
    fixture.clock.advance(by: .milliseconds(200))
    await runCurrent(viewModel, clock: fixture.clock)

    // Then
    #expect(fixture.searchPeople.calls.isEmpty)

    // When
    fixture.clock.advance(by: .milliseconds(100))
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(fixture.searchPeople.calls == [.init(query: "Al")])
  }

  @Test("should search people by the query trimmed, so a space the keyboard adds does not matter")
  func peopleSearchTrimsQuery() async {
    // Given
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged(" Al ")
    await runCurrent(viewModel, clock: fixture.clock)

    // When
    fixture.clock.advance(by: ChatsViewModel.searchDebounceDelay)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(fixture.searchPeople.calls == [.init(query: "Al")])
  }

  @Test("should not search again for a query that settles where it was")
  func distinctQueries() async {
    // Given
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("Al")
    await fixture.settleQuery(viewModel)

    // When the query changes and comes back before the wait is over
    viewModel.onSearchQueryChanged("Ali")
    await runCurrent(viewModel, clock: fixture.clock)
    viewModel.onSearchQueryChanged("Al")
    await fixture.settleQuery(viewModel)

    // Then
    #expect(fixture.searchPeople.calls == [.init(query: "Al")])
  }

  @Test("should cancel the running people search when the query changes")
  func peopleSearchRestarts() async {
    // Given a search whose stream stays open, as a database stream does
    let alice = ChatsTestData.contact("alice", "Alice Johnson")
    let bob = ChatsTestData.contact("bob", "Bob Smith")
    let open = OpenStream([alice])
    fixture.searchPeople.stub(answer: { params in
      params.query == "Al" ? open.stream : TestStreams.of([bob])
    })
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("Al")
    await runCurrent(viewModel, clock: fixture.clock)
    fixture.clock.advance(by: ChatsViewModel.searchDebounceDelay)
    #expect(await waitUntil { viewModel.state.searchResults == [alice] })

    // When
    viewModel.onSearchQueryChanged("Bo")
    #expect(await fixture.clock.waitForSleepers(1))
    fixture.clock.advance(by: ChatsViewModel.searchDebounceDelay)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then the first search is let go, and the second one's people show
    #expect(open.hasEnded)
    #expect(viewModel.state.searchResults == [bob])
    #expect(fixture.searchPeople.calls == [.init(query: "Al"), .init(query: "Bo")])
  }

  @Test("should search the direct chats' messages with Messages and the groups' with Groups")
  func messageSearch() async {
    // Given
    let result = ChatsTestData.searchResult("m-1", in: "2")
    fixture.searchMessages.stub(answer: { _ in ChatsTestData.messageStream([result]) })
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()

    // When
    viewModel.onSearchFilterSelected(.messages)
    viewModel.onSearchQueryChanged("station")
    await fixture.settleQuery(viewModel)

    // Then
    #expect(
      fixture.searchMessages.calls == [.init(query: "station", conversationType: .direct)])
    #expect(viewModel.state.messageSearchResults == [result])
    #expect(viewModel.state.shouldShowMessageSearchResults)
    #expect(fixture.searchPeople.calls.isEmpty)

    // When
    viewModel.onSearchFilterSelected(.groups)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(fixture.searchMessages.calls.last == .init(query: "station", conversationType: .group))
  }

  @Test("should search no messages with People, and drop the messages found before")
  func peopleFilterSearchesNoMessages() async {
    // Given
    let result = ChatsTestData.searchResult("m-1", in: "2")
    fixture.searchMessages.stub(answer: { _ in ChatsTestData.messageStream([result]) })
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchFilterSelected(.groups)
    viewModel.onSearchQueryChanged("station")
    await fixture.settleQuery(viewModel)
    #expect(viewModel.state.messageSearchResults == [result])

    // When
    viewModel.onSearchFilterSelected(.people)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(fixture.searchMessages.calls.count == 1)
    #expect(viewModel.state.messageSearchResults.isEmpty)
    #expect(fixture.searchPeople.calls == [.init(query: "station")])
  }

  @Test("should drop the people found when the search is left")
  func leavingSearchDropsPeople() async {
    // Given
    let alice = ChatsTestData.contact("alice", "Alice Johnson")
    fixture.searchPeople.stub(answer: { _ in TestStreams.of([alice]) })
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("Alice")
    await fixture.settleQuery(viewModel)
    #expect(viewModel.state.searchResults == [alice])

    // When
    viewModel.onSearchDeactivated()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(viewModel.state.searchResults.isEmpty)
    #expect(viewModel.state.filteredConversations.count == 3)
  }

  // MARK: Events and sheets

  @Test("should open the chat at the message the search found")
  func messageResultClicked() async {
    // Given
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)

    // When
    viewModel!.onMessageSearchResultClicked(ChatsTestData.searchResult("m-7", in: "2"))
    viewModel = nil

    // Then
    #expect(await log.waitForEnd())
    #expect(log.events == [.openChatAtMessage(conversationId: "2", messageId: "m-7")])
  }

  @Test("should open the chooser from the + button, and close it when dismissed")
  func chooser() async {
    // Given
    let viewModel = await fixture.loadedViewModel()

    // When
    viewModel.onStartNewChat()

    // Then
    #expect(viewModel.state.showNewChatChooser)
    #expect(viewModel.state.isAnyModalShowing)

    // When
    viewModel.onNewChatChooserDismissed()

    // Then
    #expect(!viewModel.state.showNewChatChooser)
    #expect(!viewModel.state.isAnyModalShowing)
  }

  @Test("should open the sheet of a recent contact, and clear it when dismissed")
  func menuDismissed() async {
    // Given
    fixture.getConversationForContact.stub(ChatsTestData.testConversations[1])
    let viewModel = await fixture.loadedViewModel()

    // When
    viewModel.onRecentContactLongPressed(ChatsTestData.contact("bob", "Bob Smith"))
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(viewModel.state.chatMenuState.shouldShowModal)
    #expect(viewModel.state.chatMenuState.selectedConversation?.id == "2")
    #expect(viewModel.state.isAnyModalShowing)

    // When
    viewModel.onChatMenuDismissed()

    // Then
    #expect(viewModel.state.chatMenuState == ChatMenuUiState())
    #expect(!viewModel.state.isAnyModalShowing)
  }

  @Test("should leave the sheet's action alone when no conversation is behind the sheet")
  func sheetActionWithoutConversation() async {
    // Given
    let viewModel = await fixture.loadedViewModel()

    // When
    viewModel.onChatMenuActionClicked(.delete)
    await viewModel.selection.idle()

    // Then
    #expect(viewModel.selection.state == ConversationSelectionState())
    #expect(fixture.deleteConversation.calls.isEmpty)
  }

  @Test("no log line of a failed conversation stream carries a DID or the error's text")
  func noLogLineCarriesAnIdentifierOrText() async {
    // Given the conversation stream fails, the failure naming a DID
    let did = "did:peer:2.Ez6LSalice"
    let logs = RecordingLogSink()
    fixture.getConversations.stub(answer: {
      TestStreams.failing(AppError.databaseError(message: "no conversation for \(did)"))
    })
    let viewModel = BaseViewModel.$testLogSink.withValue(logs) { fixture.makeViewModel() }
    viewModel.onAppear()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then the failure is logged by type only
    let lines = logs.messages
    #expect(lines.allSatisfy { !$0.contains(did) && !$0.contains("no conversation") }, "\(lines)")
    #expect(
      lines.contains("Failed to load conversations: DatabaseError"),
      "\(lines)")
  }

  // MARK: Refresh

  @Test("should follow each stream again on refresh, letting the first go")
  func refreshReplacesCollectors() async {
    // Given conversations that stay open, as a database stream does
    let open = OpenStream(ChatsTestData.testConversations)
    fixture.getConversations.stub(answer: { open.stream })
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()
    #expect(await waitUntil { !viewModel.state.isLoadingConversations })
    fixture.stubConversations([ChatsTestData.testConversations[0]])

    // When
    viewModel.onRefresh()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(open.hasEnded)
    #expect(fixture.getConversations.callCount == 2)
    #expect(fixture.getRecentContacts.callCount == 2)
    #expect(fixture.getLeftGroupMemberNames.callCount == 2)
    #expect(fixture.getGroupsWeWereRemovedFrom.callCount == 2)
    #expect(viewModel.state.filteredConversations.map(\.id) == ["1"])
    #expect(viewModel.state.directMessageCount == 1)
  }

  // MARK: Failures

  @Test("should fall back to no name, with no banner, when the profile cannot be read")
  func profileFails() async {
    // Given
    fixture.getUserProfile.stub(throwing: TestFailure("store unreadable"))

    // When
    let viewModel = await fixture.loadedViewModel()

    // Then
    #expect(viewModel.state.displayName.isEmpty)
    #expect(!viewModel.state.isLoadingUser)
    #expect(viewModel.error == nil)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("should keep the last list and raise a banner with Retry when the stream fails")
  func conversationsFail() async {
    // Given
    fixture.getConversations.stub(answer: {
      ChatsTestData.stream(
        ChatsTestData.testConversations, thenThrowing: TestFailure("store unreadable"))
    })

    // When
    let viewModel = await fixture.loadedViewModel()

    // Then
    #expect(!viewModel.state.isLoadingConversations)
    #expect(viewModel.state.conversationsLoadFailed)
    #expect(viewModel.state.filteredConversations.count == ChatsTestData.testConversations.count)
    #expect(fixture.errorHandler.errors.map(\.kind) == [.actionFailed])
  }

  @Test("should say the list failed, not that there are no chats, when none was ever delivered")
  func conversationsFailBeforeAny() async {
    fixture.getConversations.stub(answer: { TestStreams.failing(TestFailure("store unreadable")) })

    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.showLoadFailedState)
    #expect(!viewModel.state.hasNoConversationsAtAll)
    #expect(!viewModel.state.shouldShowFullEmptyState)
  }

  @Test("should follow the list again, and clear the failure, on Retry")
  func retryLoadConversations() async {
    fixture.getConversations.stub(answer: { TestStreams.failing(TestFailure("store unreadable")) })
    let viewModel = await fixture.loadedViewModel()
    fixture.stubConversations(ChatsTestData.testConversations)

    viewModel.onRetryLoadConversations()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    #expect(!viewModel.state.conversationsLoadFailed)
    #expect(viewModel.state.filteredConversations.count == ChatsTestData.testConversations.count)
  }

  @Test("should forget the left members' names and the removed groups when their streams fail")
  func groupStreamsFail() async {
    // Given
    fixture.getLeftGroupMemberNames.stub(answer: {
      ChatsTestData.stream(
        ["group-1": ["did:key:zCarol": "Carol"]], thenThrowing: TestFailure("store unreadable"))
    })
    fixture.getGroupsWeWereRemovedFrom.stub(answer: {
      ChatsTestData.stream(Set(["group-1"]), thenThrowing: TestFailure("store unreadable"))
    })

    // When
    let viewModel = await fixture.loadedViewModel()

    // Then
    #expect(viewModel.state.leftGroupMemberNames.isEmpty)
    #expect(viewModel.state.removedGroupIds.isEmpty)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("should empty the recent contacts and the people found when their streams fail")
  func contactStreamsFail() async {
    // Given
    let alice = ChatsTestData.contact("alice", "Alice Johnson")
    fixture.getRecentContacts.stub(answer: {
      ChatsTestData.stream([alice], thenThrowing: TestFailure("store unreadable"))
    })
    fixture.searchPeople.stub(answer: { _ in
      ChatsTestData.stream([alice], thenThrowing: TestFailure("store unreadable"))
    })
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("Alice")
    await fixture.settleQuery(viewModel)

    // When the state is next copied from the inputs
    viewModel.onSearchFilterSelected(.people)

    // Then
    #expect(viewModel.state.recentContacts.isEmpty)
    #expect(viewModel.state.searchResults.isEmpty)
    #expect(viewModel.state.searchFailed)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("a failed message search says so and is asked again on Retry", arguments: [true, false])
  func messageSearchFails(retrySucceeds: Bool) async {
    let result = ChatsTestData.searchResult("m-1", in: "2")
    fixture.searchMessages.stub(answer: { _ in TestStreams.failing(TestFailure("unreadable")) })
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchFilterSelected(.messages)
    viewModel.onSearchQueryChanged("station")
    await fixture.settleQuery(viewModel)
    #expect(viewModel.state.showSearchFailedState)
    #expect(!viewModel.state.showSearchEmptyState)

    if retrySucceeds {
      fixture.searchMessages.stub(answer: { _ in ChatsTestData.messageStream([result]) })
    }
    viewModel.onRetrySearch()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    #expect(viewModel.state.searchFailed == !retrySucceeds)
    #expect(viewModel.state.messageSearchResults == (retrySucceeds ? [result] : []))
  }

  // MARK: Cancellation

  @Test("should leave the profile loading, not fall back to User, when its read is cancelled")
  func profileCancelled() async {
    // Given
    fixture.getUserProfile.stub(throwing: CancellationError())

    // When
    let viewModel = await fixture.loadedViewModel()

    // Then
    #expect(viewModel.state.displayName == "")
    #expect(viewModel.state.isLoadingUser)
    #expect(viewModel.error == nil)
  }

  @Test("should keep the conversations it has when their stream is cancelled")
  func conversationsCancelled() async {
    // Given
    fixture.getConversations.stub(answer: {
      ChatsTestData.stream(ChatsTestData.testConversations, thenThrowing: CancellationError())
    })

    // When
    let viewModel = await fixture.loadedViewModel()

    // Then
    #expect(viewModel.state.filteredConversations.count == 3)
    #expect(viewModel.error == nil)
  }

  @Test("should stay loading when the conversations' stream is cancelled before a value")
  func conversationsCancelledEarly() async {
    // Given
    fixture.getConversations.stub(throwing: CancellationError())

    // When
    let viewModel = await fixture.loadedViewModel()

    // Then
    #expect(viewModel.state.isLoadingConversations)
    #expect(viewModel.error == nil)
  }

  @Test(
    "should keep the left members' names and the removed groups when their streams are cancelled")
  func groupStreamsCancelled() async {
    // Given
    let names = ["group-1": ["did:key:zCarol": "Carol"]]
    fixture.getLeftGroupMemberNames.stub(answer: {
      ChatsTestData.stream(names, thenThrowing: CancellationError())
    })
    fixture.getGroupsWeWereRemovedFrom.stub(answer: {
      ChatsTestData.stream(Set(["group-1"]), thenThrowing: CancellationError())
    })

    // When
    let viewModel = await fixture.loadedViewModel()

    // Then
    #expect(viewModel.state.leftGroupMemberNames == names)
    #expect(viewModel.state.removedGroupIds == ["group-1"])
    #expect(viewModel.error == nil)
  }

  @Test("should keep the recent contacts and the people found when their streams are cancelled")
  func contactStreamsCancelled() async {
    // Given
    let alice = ChatsTestData.contact("alice", "Alice Johnson")
    fixture.getRecentContacts.stub(answer: {
      ChatsTestData.stream([alice], thenThrowing: CancellationError())
    })
    fixture.searchPeople.stub(answer: { _ in
      ChatsTestData.stream([alice], thenThrowing: CancellationError())
    })
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("Alice")
    await fixture.settleQuery(viewModel)

    // When the state is next copied from the inputs
    viewModel.onSearchFilterSelected(.people)

    // Then
    #expect(viewModel.state.recentContacts == [alice])
    #expect(viewModel.state.searchResults == [alice])
    #expect(viewModel.error == nil)
  }

  @Test("should drop a cancelled contact lookup without opening anything")
  func contactLookupCancelled() async {
    // Given
    fixture.getConversationForContact.stub(throwing: CancellationError())
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)

    // When
    viewModel!.onContactClicked(ChatsTestData.contact("alice", "Alice Johnson"))
    viewModel!.onRecentContactLongPressed(ChatsTestData.contact("alice", "Alice Johnson"))
    await advanceUntilIdle(viewModel!, clock: fixture.clock)

    // Then
    #expect(!viewModel!.state.chatMenuState.shouldShowModal)
    #expect(viewModel!.error == nil)
    viewModel = nil
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
  }

  // MARK: Opening a contact's chat

  @Test("should ignore a second tap on a contact while its lookup runs")
  func contactTapIgnoredWhileLookupRuns() async {
    // Given - the lookup is held open until the gate opens
    let gate = TestGate()
    fixture.getConversationForContact.stub(answer: { _ in
      try await gate.wait()
      return ChatsTestData.testConversations[0]
    })
    let alice = ChatsTestData.contact("alice", "Alice Johnson")
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)

    // When - a double tap lands before the job starts, and a third tap once the lookup runs
    viewModel!.onContactClicked(alice)
    viewModel!.onContactClicked(alice)
    #expect(await waitUntil { fixture.getConversationForContact.calls.count == 1 })
    viewModel!.onContactClicked(alice)
    #expect(viewModel!.isOpeningContact)
    gate.open()
    await advanceUntilIdle(viewModel!, clock: fixture.clock)

    // Then - one lookup ran, and the guard is down again
    #expect(fixture.getConversationForContact.calls == ["alice"])
    #expect(!viewModel!.isOpeningContact)

    // When - a tap after the lookup ended
    viewModel!.onContactClicked(alice)
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    viewModel = nil

    // Then - each lookup opened the chat once
    #expect(await log.waitForEnd())
    #expect(log.events == [.openChat(conversationId: "1"), .openChat(conversationId: "1")])
    #expect(fixture.getConversationForContact.calls == ["alice", "alice"])
  }

  /// How a contact lookup ends without a chat to open.
  enum ContactLookupEnd: CaseIterable, Sendable {
    case notFound
    case failure
    case cancellation
  }

  @Test(
    "should take a tap on a contact again once a lookup ended without a chat",
    arguments: ContactLookupEnd.allCases)
  func contactTapAfterLookupEnded(_ end: ContactLookupEnd) async {
    // Given - the first lookup ends without a chat to open
    fixture.getConversationForContact.stub(answer: { _ in
      switch end {
      case .notFound: return nil
      case .failure: throw TestFailure("store unreadable")
      case .cancellation: throw CancellationError()
      }
    })
    let alice = ChatsTestData.contact("alice", "Alice Johnson")
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)
    viewModel!.onContactClicked(alice)
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    #expect(fixture.getConversationForContact.calls == ["alice"])
    #expect(!viewModel!.isOpeningContact)

    // When - the contact is tapped again, and the lookup now finds the chat
    fixture.getConversationForContact.stub(ChatsTestData.testConversations[0])
    viewModel!.onContactClicked(alice)
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    viewModel = nil

    // Then - the second tap opened it
    #expect(await log.waitForEnd())
    #expect(log.events == [.openChat(conversationId: "1")])
    #expect(fixture.getConversationForContact.calls == ["alice", "alice"])
  }
}
