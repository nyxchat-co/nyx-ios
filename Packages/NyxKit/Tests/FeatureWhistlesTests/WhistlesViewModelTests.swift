import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureWhistles

/// The use cases a `WhistlesViewModel` takes, stubbed as nyx-android's test stubs its mocks in
/// `setUp`: no conversations at all.
@MainActor
struct WhistlesFixture {
  let getConversations = StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
    answer: { TestStreams.of([Conversation]()) })
  /// What the list's selection runs over: its deletes, whistle closes, bulk writes and PIN step-up.
  let rig = SelectionTestRig()
  let clock = TestClock()
  let errorHandler = RecordingErrorHandler()

  var messageRepository: FakeMessageRepository { rig.messages }

  /// The conversations stream `conversations` from now on, a new stream for each call.
  func given(_ conversations: [Conversation]) {
    getConversations.stub(answer: { TestStreams.of(conversations) })
  }

  /// A view model over the stubs, on screen unless `appeared` is false.
  func makeViewModel(appeared: Bool = true) -> WhistlesViewModel {
    let viewModel = WhistlesViewModel(
      getConversationsUseCase: getConversations,
      openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: messageRepository),
      selection: rig.selection(),
      globalErrorHandler: errorHandler,
      clock: clock
    )
    if appeared { viewModel.onAppear() }
    return viewModel
  }

  static func conversation(
    _ id: String,
    _ type: ConversationType,
    _ name: String,
    _ status: ConversationStatus = .active,
    lastMessage: Message? = nil
  ) -> Conversation {
    Conversation(
      id: id,
      name: name,
      participants: [],
      lastMessage: lastMessage,
      unreadCount: 0,
      isPinned: false,
      createdAt: 0,
      updatedAt: 0,
      type: type,
      status: status,
      avatarUrl: nil,
      orgId: type == .whistle ? "org_\(id)" : nil
    )
  }
}

/// The Whistles tab: nyx-android's `WhistlesViewModelTest`, case for case, with the same names.
///
/// Which conversations reach the list, and where "start a whistle" goes now that whistles begin
/// at the organisation directory rather than at the contact picker. Where Android verifies the
/// navigation handler, these read the view model's events. The cases after Android's pin what the
/// port adds or what Android's screen leaves to its view model untested: the 300 ms pause of the
/// search, the menu and the delete confirmation.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WhistlesViewModelTests {
  let fixture = WhistlesFixture()

  @Test("should open the same chooser as the Chats tab from the + button, and close it again")
  func chooser() async {
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onStartNewChat()

    #expect(vm.state.showNewChatChooser)
    #expect(vm.state.isAnyModalVisible)

    vm.onNewChatChooserDismissed()

    #expect(!vm.state.showNewChatChooser)
    #expect(!vm.state.isAnyModalVisible)
  }

  @Test("an archived whistle leaves the list for the Archived row, which is not the empty state")
  func archivedWhistleLeavesTheList() async {
    let open = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    var archived = WhistlesFixture.conversation("w2", .whistle, "Watchdog")
    archived.isArchived = true
    fixture.given([open, archived])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1"])
    #expect(vm.state.archivedCount == 1 && vm.state.showArchivedRow)

    fixture.given([archived])
    vm.onRefresh()
    await advanceUntilIdle(vm, clock: fixture.clock)

    #expect(vm.state.filteredWhistles.isEmpty)
    #expect(!vm.state.shouldShowEmptyState && vm.state.shouldShowWhistles)
  }

  @Test("the search finds an archived whistle that the list leaves out")
  func searchFindsArchivedWhistle() async {
    var archived = WhistlesFixture.conversation("w2", .whistle, "Watchdog")
    archived.isArchived = true
    fixture.given([WhistlesFixture.conversation("w1", .whistle, "Demo News"), archived])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onSearchActivated()
    vm.onSearchQueryChanged("watch")
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    #expect(vm.state.filteredWhistles.map(\.id) == ["w2"])
  }

  @Test("should show loading, not the empty state, until the first load answers")
  func showsLoadingUntilTheFirstLoad() async {
    // Given a load that has not answered yet
    let (stream, continuation) = AsyncThrowingStream<[Conversation], any Error>.makeStream()
    fixture.getConversations.stub(answer: { stream })

    // When
    let vm = fixture.makeViewModel()
    #expect(await waitUntil { vm.runningJobCount > 0 })
    for _ in 0..<50 { await Task.yield() }

    // Then
    #expect(vm.state.isLoadingWhistles)
    #expect(!vm.state.shouldShowEmptyState)
    continuation.finish()
  }

  @Test("should show loading, not the empty state, before the tab has appeared")
  func showsLoadingBeforeTheTabAppears() {
    // Given a view model whose load has not started: the frame a screen draws before `onAppear`
    let vm = fixture.makeViewModel(appeared: false)

    // Then the state is already the first load's, so the empty state never has a frame
    #expect(vm.state.isLoadingWhistles)
    #expect(!vm.state.shouldShowEmptyState)
    #expect(WhistlesRenderPath(vm.state) == .loading)
  }

  @Test(
    "should publish the first list together with the end of loading, without waiting for the search pause"
  )
  func publishesTheFirstListAtOnce() async {
    // Given
    let (stream, continuation) = AsyncThrowingStream<[Conversation], any Error>.makeStream()
    fixture.getConversations.stub(answer: { stream })
    let vm = fixture.makeViewModel()

    // When the load answers, and no time passes on the clock the pause runs on
    continuation.yield([WhistlesFixture.conversation("w1", .whistle, "Demo News")])
    #expect(await waitUntil { !vm.state.isLoadingWhistles })

    // Then the list is there and the empty state never had a frame
    #expect(!vm.state.shouldShowEmptyState)
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1"])
    continuation.finish()
  }

  @Test("should list only whistle conversations")
  func listsOnlyWhistles() async {
    fixture.given([
      WhistlesFixture.conversation("w1", .whistle, "Demo News"),
      WhistlesFixture.conversation("d1", .direct, "Mark Anderson"),
      WhistlesFixture.conversation("g1", .group, "Weekend plans"),
      WhistlesFixture.conversation("w2", .whistle, "Watchdog", .pending),
    ])

    let vm = fixture.makeViewModel()
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    #expect(vm.state.filteredWhistles.map(\.id) == ["w1", "w2"])
  }

  @Test("should keep the status of each whistle so the row can label it")
  func keepsStatuses() async {
    fixture.given([
      WhistlesFixture.conversation("w1", .whistle, "Demo News", .pending),
      WhistlesFixture.conversation("w2", .whistle, "Watchdog", .closed),
    ])

    let vm = fixture.makeViewModel()
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    let statuses = Dictionary(
      uniqueKeysWithValues: vm.state.filteredWhistles.map { ($0.id, $0.status) })
    #expect(statuses["w1"] == .pending)
    #expect(statuses["w2"] == .closed)
  }

  @Test("should list whistles of every status, not only active ones")
  func listsEveryStatus() async {
    fixture.given([
      WhistlesFixture.conversation("w1", .whistle, "Demo News", .pending),
      WhistlesFixture.conversation("w2", .whistle, "Watchdog", .active),
      WhistlesFixture.conversation("w3", .whistle, "Labour Bureau", .closed),
    ])

    let vm = fixture.makeViewModel()
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    // Nothing in the Whistles tab filters on status. A PENDING whistle is one the organisation
    // has not picked up yet and a CLOSED one is the record of a finished report; hiding either
    // would lose the conversation from the only tab that lists it.
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1", "w2", "w3"])
  }

  @Test("should publish the query the visible list was filtered with")
  func publishesTheFilteredQuery() async {
    fixture.given([
      WhistlesFixture.conversation("w1", .whistle, "Demo News", .pending),
      WhistlesFixture.conversation("w2", .whistle, "Watchdog", .closed),
    ])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onSearchActivated()
    vm.onSearchQueryChanged("watch")
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    // The list and the search box agree — a CLOSED whistle is still searchable.
    #expect(vm.state.searchQuery == "watch")
    #expect(vm.state.isSearchActive)
    #expect(vm.state.filteredWhistles.map(\.id) == ["w2"])
  }

  @Test("should not read the user profile")
  func readsNoProfile() {
    // Every stored property the view model and its base keep, as Android lists its constructor's
    // parameter types: none of them is the profile use case, so a whistle screen keeps the user's
    // display name out of scope (docs/protocols/whistles.md, "Handshake messages"). The initialiser
    // takes only the three conversation use cases, the error handler and the clock, which the
    // compiler holds it to.
    let vm = fixture.makeViewModel()
    var mirror: Mirror? = Mirror(reflecting: vm)
    var values: [Any] = []
    while let current = mirror {
      values += current.children.map(\.value)
      mirror = current.superclassMirror
    }

    #expect(!values.isEmpty)
    #expect(!values.contains { $0 is any NoParamsUseCase<GetUserProfileUseCase.Result> })
  }

  @Test("should open the conversation when a whistle row is tapped")
  func opensTappedWhistle() async {
    let vm = fixture.makeViewModel()
    let log = EventLog(vm.events)
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onWhistleClicked("w1")

    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.navigateToChat(conversationId: "w1")])
  }

  // MARK: The port's own cases

  @Test("loads nothing before the tab first appears, and loads once however often it appears")
  func loadsOnFirstAppearance() async {
    let vm = fixture.makeViewModel(appeared: false)
    #expect(fixture.getConversations.callCount == 0)
    // Loading from the start: nothing has answered, and no list is not an empty one
    #expect(vm.state.isLoadingWhistles)

    vm.onAppear()
    #expect(vm.state.isLoadingWhistles)
    vm.onAppear()
    await advanceUntilIdle(vm, clock: fixture.clock)

    #expect(fixture.getConversations.callCount == 1)
    #expect(!vm.state.isLoadingWhistles)
  }

  @Test("follows the search query only after its 300 ms pause")
  func waitsForTheSearchPause() async {
    fixture.given([
      WhistlesFixture.conversation("w1", .whistle, "Demo News"),
      WhistlesFixture.conversation("w2", .whistle, "Watchdog"),
    ])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)
    vm.onSearchActivated()

    vm.onSearchQueryChanged("watch")
    #expect(await runCurrent(vm, clock: fixture.clock))
    fixture.clock.advance(by: .milliseconds(299))
    #expect(await runCurrent(vm, clock: fixture.clock))
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1", "w2"])
    // The box shows what is typed at once.
    #expect(vm.state.searchQuery == "watch")

    fixture.clock.advance(by: .milliseconds(1))
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))
    #expect(vm.state.filteredWhistles.map(\.id) == ["w2"])
  }

  @Test("restarts the pause on every keystroke and filters by the last query")
  func restartsThePause() async {
    fixture.given([
      WhistlesFixture.conversation("w1", .whistle, "Demo News"),
      WhistlesFixture.conversation("w2", .whistle, "Watchdog"),
    ])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)
    vm.onSearchActivated()

    vm.onSearchQueryChanged("wat")
    await runCurrent(vm, clock: fixture.clock)
    fixture.clock.advance(by: .milliseconds(200))
    vm.onSearchQueryChanged("demo")
    await runCurrent(vm, clock: fixture.clock)
    fixture.clock.advance(by: .milliseconds(200))
    await runCurrent(vm, clock: fixture.clock)
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1", "w2"])

    #expect(await advanceUntilIdle(vm, clock: fixture.clock))
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1"])
  }

  @Test("matches the last message's text too, and lists everything again when the search closes")
  func searchesTheLastMessage() async {
    let message = Message(
      id: "m1", conversationId: "w1", senderId: "org", content: "We received the TENDER files",
      timestamp: 0, status: .delivered, type: .text)
    fixture.given([
      WhistlesFixture.conversation("w1", .whistle, "Demo News", lastMessage: message),
      WhistlesFixture.conversation("w2", .whistle, "Watchdog"),
    ])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onSearchActivated()
    vm.onSearchQueryChanged("tender")
    await advanceUntilIdle(vm, clock: fixture.clock)
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1"])

    vm.onSearchDeactivated()
    #expect(!vm.state.isSearchActive)
    #expect(vm.state.searchQuery == "")
    await advanceUntilIdle(vm, clock: fixture.clock)
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1", "w2"])
  }

  @Test("keeps the list and raises a banner when the conversations stream fails after a list")
  func failedLoadKeepsTheList() async {
    let whistle = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    fixture.getConversations.stub(answer: {
      AsyncThrowingStream { continuation in
        continuation.yield([whistle])
        continuation.finish(throwing: AppError.unknownError())
      }
    })

    let vm = fixture.makeViewModel()
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    #expect(vm.state.filteredWhistles.map(\.id) == ["w1"])
    #expect(!vm.state.showLoadFailedState)
    #expect(fixture.errorHandler.errors.map(\.kind) == [.actionFailed])
  }

  @Test("shows the load-failed state, not the empty one, until a retry reads the list")
  func failedLoadShowsTheFailedStateUntilRetried() async {
    fixture.getConversations.stub(answer: { TestStreams.failing(AppError.unknownError()) })

    let vm = fixture.makeViewModel()
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    #expect(!vm.state.isLoadingWhistles)
    #expect(vm.state.filteredWhistles.isEmpty)
    #expect(vm.state.showLoadFailedState)
    #expect(!vm.state.shouldShowEmptyState)
    guard case .actionFailed(_, let messageKey, _) = fixture.errorHandler.errors.first else {
      Issue.record("no banner for the failed load")
      return
    }
    #expect(messageKey == L10nKey.errorWhistlesLoadFailed.rawValue)

    let whistle = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    fixture.getConversations.stub(answer: { TestStreams.of([whistle]) })
    vm.onRetryLoadWhistles()
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    #expect(vm.state.filteredWhistles.map(\.id) == ["w1"])
    #expect(!vm.state.loadFailed)
  }

  @Test("a long press selects the whistle and offers the whistle actions, with no sheet")
  func longPressSelects() async {
    let whistle = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    fixture.given([whistle])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onWhistleLongPressed(whistle)

    let selection = vm.selection.state
    #expect(selection.isSelecting)
    #expect(selection.selectedIds == ["w1"])
    // A whistle has no pin and no mark unread, and may be closed while it is open
    #expect(selection.actions == [.mute, .archive, .closeWhistle, .hide, .delete])
    #expect(!vm.state.isAnyModalVisible)
  }

  @Test("a tap toggles a row while the list is selecting, and opens the whistle otherwise")
  func tapWhileSelecting() async {
    let first = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    let second = WhistlesFixture.conversation("w2", .whistle, "Watchdog")
    fixture.given([first, second])
    let vm = fixture.makeViewModel()
    let log = EventLog(vm.events)
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onWhistleLongPressed(first)
    vm.onWhistleClicked("w2")
    #expect(vm.selection.state.selectedIds == ["w1", "w2"])
    vm.onWhistleClicked("w1")
    vm.onWhistleClicked("w2")
    #expect(!vm.selection.state.isSelecting)
    vm.onWhistleClicked("w1")

    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.navigateToChat(conversationId: "w1")])
  }

  @Test("Select all selects the whistles the list shows, and a gone whistle leaves the selection")
  func selectAllAndRowsGoing() async {
    let first = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    let second = WhistlesFixture.conversation("w2", .whistle, "Watchdog")
    fixture.given([first, second])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)
    vm.onWhistleLongPressed(first)

    vm.onSelectAllClicked()
    #expect(vm.selection.state.selectedIds == ["w1", "w2"])

    fixture.given([second])
    vm.onRefresh()
    await advanceUntilIdle(vm, clock: fixture.clock)
    #expect(vm.selection.state.selectedIds == ["w2"])
  }

  @Test("mutes and unmutes the selected whistles together, and leaves selection mode")
  func selectionMutes() async {
    let first = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    var muted = WhistlesFixture.conversation("w2", .whistle, "Watchdog")
    muted.mutedUntil = .max
    fixture.given([first, muted])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    // A mixed selection offers Mute
    vm.onWhistleLongPressed(first)
    vm.onWhistleClicked("w2")
    #expect(vm.selection.state.actions.contains(.mute))
    #expect(!vm.selection.state.actions.contains(.unmute))
    vm.selection.onAction(.mute)
    vm.selection.onMuteDuration(.always)
    await vm.selection.idle()
    #expect(!vm.selection.state.isSelecting)

    // A selection of muted rows offers Unmute
    vm.onWhistleLongPressed(muted)
    #expect(vm.selection.state.actions.contains(.unmute))
    vm.selection.onAction(.unmute)
    await vm.selection.idle()

    #expect(
      fixture.messageRepository.calls.filter {
        if case .setConversationsMuted = $0 { return true }
        return false
      } == [
        .setConversationsMuted(conversationIds: ["w1", "w2"], mutedUntil: .max),
        .setConversationsMuted(conversationIds: ["w2"], mutedUntil: nil),
      ])
  }

  @Test("asks one confirmation before deleting, then deletes the selected whistles")
  func deletesAfterConfirmation() async {
    let first = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    let second = WhistlesFixture.conversation("w2", .whistle, "Watchdog")
    fixture.given([first, second])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)
    vm.onWhistleLongPressed(first)
    vm.onWhistleClicked("w2")

    vm.selection.onAction(.delete)
    #expect(vm.selection.state.pendingConfirmation == .delete)
    #expect(fixture.rig.deleteConversation.calls.isEmpty)

    vm.selection.onConfirm()
    await vm.selection.idle()

    #expect(fixture.rig.deleteConversation.calls.map(\.conversationId) == ["w1", "w2"])
    #expect(!vm.selection.state.isSelecting)
  }

  @Test("keeps the whistle when the delete confirmation is dismissed")
  func dismissedDeleteKeepsTheWhistle() async {
    let whistle = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    fixture.given([whistle])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onWhistleLongPressed(whistle)
    vm.selection.onAction(.delete)
    vm.selection.onDismissConfirm()
    await vm.selection.idle()

    #expect(vm.selection.state.pendingConfirmation == nil)
    #expect(vm.selection.state.selectedIds == ["w1"])
    #expect(fixture.rig.deleteConversation.calls.isEmpty)
  }

  @Test("closes the open whistles of a selection together after one confirmation")
  func closesWhistlesInBulk() async {
    let open = WhistlesFixture.conversation("w1", .whistle, "Demo News")
    let pending = WhistlesFixture.conversation("w2", .whistle, "Watchdog", .pending)
    let closed = WhistlesFixture.conversation("w3", .whistle, "Bureau", .closed)
    fixture.given([open, pending, closed])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onWhistleLongPressed(open)
    vm.onSelectAllClicked()
    #expect(vm.selection.state.actions.contains(.closeWhistle))
    vm.selection.onAction(.closeWhistle)
    #expect(vm.selection.state.pendingConfirmation == .closeWhistle)
    #expect(fixture.rig.closeWhistle.calls.isEmpty)

    vm.selection.onConfirm()
    await vm.selection.idle()

    // The whistle that is closed already is skipped
    #expect(fixture.rig.closeWhistle.calls == ["w1", "w2"])
    #expect(!vm.selection.state.isSelecting)
  }

  @Test("offers no close when every selected whistle is closed already")
  func noCloseForClosedWhistles() async {
    let closed = WhistlesFixture.conversation("w3", .whistle, "Bureau", .closed)
    fixture.given([closed])
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)

    vm.onWhistleLongPressed(closed)

    #expect(!vm.selection.state.actions.contains(.closeWhistle))
  }

  @Test("loads the whistles again on refresh")
  func refreshLoadsAgain() async {
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock)
    fixture.given([WhistlesFixture.conversation("w1", .whistle, "Demo News")])

    vm.onRefresh()
    // The list on screen stays, and loading is not raised again: it changes with the first list
    #expect(!vm.state.isLoadingWhistles)
    #expect(await advanceUntilIdle(vm, clock: fixture.clock))

    #expect(fixture.getConversations.callCount == 2)
    #expect(vm.state.filteredWhistles.map(\.id) == ["w1"])
  }

  @Test("a refresh replaces the first collector, so an old list never overwrites the new one")
  func refreshStopsTheFirstCollector() async {
    let (first, firstFeed) = AsyncThrowingStream.makeStream(of: [Conversation].self)
    fixture.getConversations.stub(answer: { first })
    let vm = fixture.makeViewModel()
    await advanceUntilIdle(vm, clock: fixture.clock, parkedJobs: 1)
    fixture.given([WhistlesFixture.conversation("w2", .whistle, "Watchdog")])

    vm.onRefresh()
    await advanceUntilIdle(vm, clock: fixture.clock)
    firstFeed.yield([WhistlesFixture.conversation("w1", .whistle, "Demo News")])
    await advanceUntilIdle(vm, clock: fixture.clock)

    #expect(vm.state.filteredWhistles.map(\.id) == ["w2"])
  }
}
