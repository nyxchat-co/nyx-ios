import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureChat

/// The chat holds the newest 200 messages and grows by a page near the oldest one, as nyx-android's
/// `ChatViewModel` does (`windowLimit`): the window of the first read, a page more on `loadOlder()`,
/// the way back at the newest message, the jump to a message wherever it sits, what opening a chat
/// marks read, and the lines the voice note and attachment sends log. They port the window and
/// mark-read cases of nyx-android's `ChatViewModelTest` (`parity.md`, "Chat window"), which feeds
/// the window as a flow; here the repository answers each `limit` the view model asks for.
///
/// The repository answers the newest `limit` messages of the history a case stubs, as the real one
/// does (`FakeMessageRepository.getMessageWindow`); a page that "has not landed" is a stream the
/// case holds open and feeds.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelWindowTests {
  private let fixture = ChatFixture()
  private let clock = TestClock()

  init() {
    fixture.clock = clock
  }

  /// `count` messages from Alice, `m1` the oldest, a second apart.
  private nonisolated static func history(
    _ count: Int, sender: String = ChatFixture.otherDid, status: MessageStatus = .sent
  ) -> [Message] {
    (1...count).map {
      Message(
        id: "m\($0)", conversationId: ChatFixture.conversationId, senderId: sender,
        content: "Message \($0)", timestamp: Int64($0) * 1_000, status: status, type: .text)
    }
  }

  private nonisolated static let firstPage = 200

  /// The size of the newest window of `history(900)` that holds `m300`, which is 600 messages from
  /// the newest: the page a jump to it waits for. A window that does not hold it scrolls nowhere
  /// whether or not the jump was dropped.
  private nonisolated static let windowWithTheTarget = 700

  private nonisolated static func window(of all: [Message], _ limit: Int) -> MessageWindow {
    MessageWindow(messages: Array(all.suffix(limit)), hasOlder: all.count > limit)
  }

  /// A history whose windows of the first size answer at once, and every larger one waits for the
  /// case to feed it: the page "on its way".
  private func holdLargerWindows(of all: [Message])
    -> AsyncThrowingStream<MessageWindow, any Error>.Continuation
  {
    let (held, feed) = AsyncThrowingStream<MessageWindow, any Error>.makeStream()
    fixture.messageRepository.stub {
      $0.getMessageWindow = { _, limit in
        limit > Self.firstPage
          ? held : TestStreams.of(Self.window(of: all, limit))
      }
    }
    return feed
  }

  // MARK: The first window

  @Test("a chat opens on its newest 200 messages")
  func opensOnTheNewest200() async {
    let all = Self.history(500)
    fixture.stubHistory(all)

    let vm = await fixture.loadedViewModel()

    #expect(fixture.windowLimits == [200])
    #expect(vm.state.messages.count == 200)
    #expect(vm.state.messages.first?.id == "m301")
    #expect(vm.state.messages.last?.id == "m500")
    #expect(vm.state.hasOlderMessages)
    #expect(!vm.state.isLoadingOlder)
  }

  @Test("a history of fewer than 200 messages is held whole, with nothing older")
  func shortHistoryIsHeldWhole() async {
    fixture.stubHistory(Self.history(50))

    let vm = await fixture.loadedViewModel()

    #expect(vm.state.messages.count == 50)
    #expect(!vm.state.hasOlderMessages)
  }

  @Test("a history of exactly 200 messages has nothing older")
  func historyOfOnePageHasNothingOlder() async {
    fixture.stubHistory(Self.history(200))

    let vm = await fixture.loadedViewModel()

    #expect(vm.state.messages.count == 200)
    #expect(!vm.state.hasOlderMessages)
  }

  // MARK: Growing near the oldest message

  @Test("near the oldest message a page of 200 is added, until the history ends")
  func loadOlderAddsAPageUntilTheHistoryEnds() async {
    fixture.stubHistory(Self.history(500))
    let vm = await fixture.loadedViewModel()

    vm.loadOlder()
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.windowLimits == [200, 400])
    #expect(vm.state.messages.count == 400)
    #expect(vm.state.hasOlderMessages)
    #expect(!vm.state.isLoadingOlder)

    vm.loadOlder()
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.windowLimits == [200, 400, 600])
    #expect(vm.state.messages.count == 500)
    #expect(vm.state.messages.first?.id == "m1")
    #expect(!vm.state.hasOlderMessages)
    #expect(!vm.state.isLoadingOlder)

    // The start of the history: nothing more to ask for
    vm.loadOlder()
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.windowLimits == [200, 400, 600])
  }

  @Test("asking again before the page has landed loads one page")
  func askingAgainLoadsOnePage() async {
    let feed = holdLargerWindows(of: Self.history(900))
    let vm = await fixture.loadedViewModel()

    vm.loadOlder()
    vm.loadOlder()
    vm.loadOlder()

    #expect(await waitUntil { fixture.windowLimits.count == 2 })
    #expect(vm.state.isLoadingOlder)
    #expect(fixture.windowLimits == [200, 400])
    // What is shown stays until the page lands
    #expect(vm.state.messages.count == 200)

    feed.yield(Self.window(of: Self.history(900), 400))
    #expect(await waitUntil { !vm.state.isLoadingOlder })
    #expect(vm.state.messages.count == 400)
    #expect(fixture.windowLimits == [200, 400])
    feed.finish()
  }

  @Test("a short history asks for nothing")
  func shortHistoryAsksForNothing() async {
    fixture.stubHistory(Self.history(120))
    let vm = await fixture.loadedViewModel()

    vm.loadOlder()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.windowLimits == [200])
    #expect(!vm.state.isLoadingOlder)
  }

  @Test("a page that fails to load ends the wait, with the error shown")
  func failedPageEndsTheWait() async {
    let all = Self.history(500)
    fixture.messageRepository.stub {
      $0.getMessageWindow = { _, limit in
        limit > Self.firstPage
          ? TestStreams.failing(AppError.databaseError(message: "disk"))
          : TestStreams.of(Self.window(of: all, limit))
      }
    }
    let vm = await fixture.loadedViewModel()

    vm.loadOlder()
    #expect(await advanceUntilIdle(vm))

    #expect(!vm.state.isLoadingOlder)
    #expect(vm.state.error != nil)
  }

  // MARK: Back at the newest message

  @Test("back at the newest message the window goes back to 200")
  func onAtLatestResetsTheWindow() async {
    fixture.stubHistory(Self.history(500))
    let vm = await fixture.loadedViewModel()
    vm.loadOlder()
    #expect(await advanceUntilIdle(vm))
    #expect(vm.state.messages.count == 400)

    vm.onAtLatest()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.windowLimits == [200, 400, 200])
    #expect(vm.state.messages.count == 200)
    #expect(vm.state.hasOlderMessages)
  }

  @Test("at the first size, back at the newest message reads nothing again")
  func onAtLatestAtTheFirstSizeDoesNothing() async {
    fixture.stubHistory(Self.history(500))
    let vm = await fixture.loadedViewModel()

    vm.onAtLatest()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.windowLimits == [200])
  }

  @Test("the window is kept while a page is on its way")
  func onAtLatestKeepsTheWindowWhileAPageIsOnItsWay() async {
    let feed = holdLargerWindows(of: Self.history(900))
    let vm = await fixture.loadedViewModel()
    vm.loadOlder()
    #expect(await waitUntil { vm.state.isLoadingOlder && fixture.windowLimits.count == 2 })

    vm.onAtLatest()

    #expect(fixture.windowLimits == [200, 400])
    #expect(vm.state.isLoadingOlder)
    feed.finish()
  }

  @Test("the window is kept while a message is the scroll target")
  func onAtLatestKeepsTheWindowWhileAScrollTargetIsPending() async {
    fixture.stubHistory(Self.history(500))
    let vm = await fixture.loadedViewModel()
    vm.loadOlder()
    #expect(await advanceUntilIdle(vm))
    vm.jumpToMessage("m400")
    #expect(vm.state.scrollToMessageId == "m400")

    vm.onAtLatest()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.windowLimits == [200, 400])
    #expect(vm.state.messages.count == 400)

    // Once the screen has scrolled, the window goes back
    vm.clearScrollToMessage()
    vm.onAtLatest()
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.windowLimits == [200, 400, 200])
  }

  // MARK: Jumping to a message

  @Test("a message in the window is the scroll target at once")
  func jumpInsideTheWindow() async {
    fixture.stubHistory(Self.history(500))
    let vm = await fixture.loadedViewModel()

    vm.jumpToMessage("m450")

    #expect(vm.state.scrollToMessageId == "m450")
    #expect(!vm.state.isJumping)
    #expect(fixture.messageRepository.calls.allSatisfy { !Self.isPositionCall($0) })
  }

  @Test("an older message grows the window to hold it with 30 to spare, then scrolls to it")
  func jumpToAnOlderMessage() async {
    let all = Self.history(1_000)
    fixture.stubHistory(all)
    fixture.messageRepository.stub {
      $0.positionOf = { _, messageId in
        all.count - (Int(messageId.dropFirst()) ?? 0)
      }
    }
    let vm = await fixture.loadedViewModel()

    // Newer messages: m100 has 900 newer, so 931 rows are wanted, which is five pages
    vm.jumpToMessage("m100")
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.windowLimits == [200, 1_000])
    #expect(vm.state.scrollToMessageId == "m100")
    #expect(!vm.state.isJumping)
    #expect(vm.state.messages.contains { $0.id == "m100" })
  }

  @Test("the window grows to the page that holds the message and its 30 of context")
  func jumpGrowsToTheNextPage() async {
    let all = Self.history(1_000)
    fixture.stubHistory(all)
    fixture.messageRepository.stub {
      // 170 newer messages: 171 + 30 = 201 rows, one past the first page
      $0.positionOf = { _, _ in 170 }
    }
    let vm = await fixture.loadedViewModel()
    vm.jumpToMessage("m829")
    #expect(vm.state.scrollToMessageId == "m829", "m829 is in the first 200 rows")
    vm.clearScrollToMessage()

    vm.jumpToMessage("m799")
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.windowLimits == [200, 400])
    #expect(vm.state.scrollToMessageId == "m799")
  }

  @Test("a message that is gone leaves the list where it is")
  func jumpToAMessageThatIsGone() async {
    fixture.stubHistory(Self.history(500))
    fixture.messageRepository.stub { $0.positionOf = { _, _ in nil } }
    let vm = await fixture.loadedViewModel()

    vm.jumpToMessage("deleted")
    #expect(await advanceUntilIdle(vm))

    #expect(vm.state.scrollToMessageId == nil)
    #expect(!vm.state.isJumping)
    #expect(fixture.windowLimits == [200])
  }

  @Test("a message that is not found by the time the wait runs out is not scrolled to")
  func jumpTimesOutAfterFiveSeconds() async {
    let feed = holdLargerWindows(of: Self.history(900))
    fixture.messageRepository.stub { $0.positionOf = { _, _ in 600 } }
    let vm = await fixture.loadedViewModel()

    vm.jumpToMessage("m300")
    #expect(await waitUntil { vm.state.isJumping })
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .milliseconds(4_999))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(vm.state.isJumping, "the wait holds for five seconds")

    clock.advance(by: .milliseconds(1))
    #expect(await waitUntil { !vm.state.isJumping })
    #expect(vm.state.scrollToMessageId == nil)
    feed.finish()
  }

  @Test("only the latest jump counts")
  func onlyTheLatestJumpCounts() async {
    let all = Self.history(900)
    let feed = holdLargerWindows(of: all)
    fixture.messageRepository.stub { $0.positionOf = { _, _ in 600 } }
    let vm = await fixture.loadedViewModel()
    vm.jumpToMessage("m300")
    #expect(await waitUntil { vm.state.isJumping && fixture.windowLimits.count == 2 })

    // A tap on a message in the window supersedes the wait
    vm.jumpToMessage("m880")
    #expect(vm.state.scrollToMessageId == "m880")
    #expect(!vm.state.isJumping)

    // The page the first jump waited for lands: it scrolls nowhere, and leaves the mark alone
    feed.yield(Self.window(of: all, Self.windowWithTheTarget))
    #expect(await waitUntil { vm.state.messages.count == Self.windowWithTheTarget })
    #expect(vm.state.scrollToMessageId == "m880")
    #expect(!vm.state.isJumping)
    feed.finish()
  }

  @Test("closing the search drops a jump to a match that is still waiting for its window")
  func closingTheSearchDropsThePendingJump() async {
    let all = Self.history(900)
    let feed = holdLargerWindows(of: all)
    fixture.messageRepository.stub { $0.positionOf = { _, _ in 600 } }
    fixture.stubSearchable { all }
    let vm = await fixture.loadedViewModel()
    vm.onSearchStarted()
    vm.jumpToMessage("m300", repeatable: true)
    #expect(await waitUntil { vm.state.isJumping && fixture.windowLimits.count == 2 })

    // When the search is closed while the wider window is still on its way
    vm.onSearchClosed()
    #expect(!vm.state.isJumping)

    // Then the window that lands scrolls nowhere
    feed.yield(Self.window(of: all, Self.windowWithTheTarget))
    #expect(await waitUntil { vm.state.messages.count == Self.windowWithTheTarget })
    // The observation of the window that is held open is the one job left; a jump that was not
    // dropped is a second, which ends by scrolling
    #expect(await advanceUntilIdle(vm, parkedJobs: 1))
    #expect(vm.state.scrollToMessageId == nil)
    #expect(!vm.state.isJumping)
    feed.finish()
  }

  @Test("emptying the query drops a jump that is still waiting for its window")
  func emptyingTheQueryDropsThePendingJump() async {
    await expectQueryChangeDropsThePendingJump(to: "")
  }

  @Test("a query with no matches drops a jump that is still waiting for its window")
  func aQueryWithNoMatchesDropsThePendingJump() async {
    await expectQueryChangeDropsThePendingJump(to: "no such word")
  }

  private func expectQueryChangeDropsThePendingJump(to replacement: String) async {
    let all = Self.history(900)
    let feed = holdLargerWindows(of: all)
    fixture.messageRepository.stub { $0.positionOf = { _, _ in 600 } }
    fixture.stubSearchable { all }
    let vm = await fixture.loadedViewModel()
    vm.onSearchStarted()
    vm.jumpToMessage("m300", repeatable: true)
    #expect(await waitUntil { vm.state.isJumping && fixture.windowLimits.count == 2 })

    // When the query changes while the wider window is still on its way
    vm.onSearchQueryChanged(replacement)
    #expect(!vm.state.isJumping)

    // Then the window that lands scrolls nowhere
    feed.yield(Self.window(of: all, Self.windowWithTheTarget))
    #expect(await waitUntil { vm.state.messages.count == Self.windowWithTheTarget })
    // The observation of the window that is held open is the one job left once the debounced
    // scan of a new query has run
    clock.advance(by: ChatViewModel.searchDebounce)
    #expect(await advanceUntilIdle(vm, parkedJobs: 1))
    #expect(vm.state.scrollToMessageId == nil)
    #expect(!vm.state.isJumping)
    feed.finish()
  }

  @Test("a jump the screen leaves ends quietly, with no error and no bar")
  func jumpEndsWhenTheScreenGoes() async {
    fixture.stubHistory(Self.history(500))
    fixture.messageRepository.stub {
      $0.positionOf = { _, _ in
        try await Task.sleep(for: .seconds(60))
        return 10
      }
    }
    let vm = await fixture.loadedViewModel()
    vm.jumpToMessage("m100")
    #expect(await waitUntil { vm.state.isJumping })

    vm.clear()
    #expect(await advanceUntilIdle(vm))

    #expect(!vm.state.isJumping)
    #expect(vm.error == nil)
    #expect(!fixture.logSink.messages.contains { $0.hasPrefix("Failed to locate") })
  }

  @Test("a message that cannot be located is logged by the error's type only")
  func jumpLogsTheTypeOfAFailure() async {
    fixture.stubHistory(Self.history(500))
    fixture.messageRepository.stub {
      $0.positionOf = { _, _ in throw AppError.databaseError(message: "secret text of a message") }
    }
    let vm = await fixture.loadedViewModel()

    vm.jumpToMessage("m100")
    #expect(await advanceUntilIdle(vm))

    #expect(!vm.state.isJumping)
    #expect(vm.state.scrollToMessageId == nil)
    let line = fixture.logSink.messages.first { $0.hasPrefix("Failed to locate a message") }
    let kind = errorTypeName(AppError.databaseError(message: ""))
    #expect(line == "Failed to locate a message: \(kind)")
    #expect(!fixture.logSink.messages.contains { $0.contains("secret") })
  }

  // MARK: Reading the whole chat

  /// A conversation of ours with `unread` messages unread, whose window is `shown` of `stored`.
  private func openChat(stored: Int, unread: Int, status: MessageStatus = .delivered) async
    -> ChatViewModel
  {
    var conversation = ChatFixture.didConversation()
    conversation.unreadCount = unread
    fixture.stubConversation(conversation)
    fixture.stubHistory(Self.history(stored, status: status))
    return await fixture.loadedViewModel()
  }

  @Test("opening a chat marks the whole conversation read when more is unread than shown")
  func marksTheWholeConversation() async {
    // 500 unread messages, 200 of them in the window
    _ = await openChat(stored: 500, unread: 500)

    let calls = fixture.markMessagesAsRead.calls
    #expect(calls.count == 1)
    #expect(calls.first?.wholeConversation == true)
    #expect(calls.first?.messageIds.count == 200)
    #expect(calls.first?.conversationId == ChatFixture.conversationId)
  }

  @Test("a window that shows every unread message marks those, and not the conversation")
  func marksTheWindowWhenItShowsEveryUnread() async {
    // 500 stored and 120 unread: the 120 newest are the window's
    var conversation = ChatFixture.didConversation()
    conversation.unreadCount = 120
    fixture.stubConversation(conversation)
    let all =
      Self.history(380, sender: ChatFixture.otherDid, status: .read)
      + Self.history(500, sender: ChatFixture.otherDid, status: .delivered).suffix(120)
    fixture.stubHistory(all)

    _ = await fixture.loadedViewModel()

    #expect(fixture.markMessagesAsRead.calls.count == 1)
    #expect(fixture.markMessagesAsRead.calls.first?.wholeConversation == false)
    #expect(fixture.markMessagesAsRead.calls.first?.messageIds.count == 120)
  }

  @Test("the whole conversation is not marked when nothing older is stored")
  func doesNotMarkTheWholeConversationWithoutOlderMessages() async {
    // The count says 90 unread, but the 50 stored are all there is
    _ = await openChat(stored: 50, unread: 90)

    #expect(fixture.markMessagesAsRead.calls.count == 1)
    #expect(fixture.markMessagesAsRead.calls.first?.wholeConversation == false)
    #expect(fixture.markMessagesAsRead.calls.first?.messageIds.count == 50)
  }

  @Test("older unread messages are marked even when the window shows none unread")
  func marksOlderUnreadWithNothingUnreadInTheWindow() async {
    // The window's messages are read; the conversation says 40 older ones are not
    _ = await openChat(stored: 500, unread: 40, status: .read)

    #expect(fixture.markMessagesAsRead.calls.count == 1)
    #expect(fixture.markMessagesAsRead.calls.first?.wholeConversation == true)
    #expect(fixture.markMessagesAsRead.calls.first?.messageIds.isEmpty == true)
  }

  @Test("a chat with nothing unread marks nothing, however long it is")
  func marksNothingWhenNothingIsUnread() async {
    _ = await openChat(stored: 500, unread: 0, status: .read)

    #expect(fixture.markMessagesAsRead.calls.isEmpty)
  }

  @Test("a chat marked unread by hand is read by opening it, though every message is read")
  func markedUnreadChatIsRead() async {
    var conversation = ChatFixture.didConversation()
    conversation.markedUnread = true
    fixture.stubConversation(conversation)
    fixture.stubHistory(Self.history(20, sender: ChatFixture.otherDid, status: .read))

    _ = await fixture.loadedViewModel()

    #expect(fixture.markMessagesAsRead.calls.count == 1)
    #expect(fixture.markMessagesAsRead.calls.first?.wholeConversation == true)
  }

  @Test("the messages of the window are not marked read again when a page lands")
  func pageLandingDoesNotMarkAgain() async {
    // Everything read, and the conversation says so
    let vm = await openChat(stored: 500, unread: 0, status: .read)

    vm.loadOlder()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.markMessagesAsRead.calls.isEmpty)
  }

  // MARK: Why a send stopped

  @Test("a send of attachments into a conversation that takes no message logs that")
  func logsAttachmentsNotSentIntoAClosedConversation() async {
    let conversation = SupportFeed<Conversation?>(ChatFixture.didConversation())
    fixture.getConversationById.stub(answer: { _ in conversation.stream() })
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { vm.state.conversation != nil })
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true,
      open: 1)
    var closed = ChatFixture.didConversation()
    closed.type = .whistle
    closed.status = .closed
    closed.orgId = "org_demo"
    conversation.value = closed
    #expect(await waitUntil { !vm.state.canSendMessage })

    vm.sendMessage()
    #expect(await settle(vm, open: 2))

    #expect(
      fixture.logSink.messages.contains(
        "Attachments not sent: the conversation takes no message now"))
    #expect(fixture.sendAttachments.calls.isEmpty)
  }

  @Test("a refused send logs the kind of error, its field and the refusal, and nothing else")
  func logsARefusedSend() async {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    vm.updateMessageInput("a caption of the user's own")
    // The log's own redaction takes a field name of 22 characters or more for a secret, so a rule
    // whose field is shorter shows whole
    let refusal = AttachmentRefusal.notAccepted
    fixture.sendAttachments.stub(throwing: refusal.error())

    // The refused text stays in the field, so its draft write waits out the pause
    vm.sendMessage()
    #expect(await settle(vm, open: 1))

    let line = fixture.logSink.messages.first { $0.hasPrefix("Send refused") }
    #expect(
      line
        == "Send refused: \(errorTypeName(refusal.error())) \(refusal.field) \(refusal.rawValue)")
    #expect(!fixture.logSink.messages.contains { $0.contains("caption") })
  }

  @Test("a refused send that names no whistle rule logs the field alone")
  func logsARefusedSendWithoutARefusal() async {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    fixture.sendAttachments.stub(
      throwing: AppError.validationError(
        message: "closed", field: SendAttachmentsUseCase.fieldConversation))

    vm.sendMessage()
    #expect(await settle(vm))

    let line = fixture.logSink.messages.first { $0.hasPrefix("Send refused") }
    #expect(
      line
        == "Send refused: \(errorTypeName(AppError.validationError(message: "", field: ""))) "
        + "\(SendAttachmentsUseCase.fieldConversation) none")
  }

  private nonisolated static func isPositionCall(_ call: FakeMessageRepository.Call) -> Bool {
    if case .positionOf = call { return true }
    return false
  }

  // MARK: Searching the history

  /// `count` messages from Alice, `m1` the oldest, a second apart, whose text `contentOf` gives.
  private nonisolated static func searchHistory(
    _ count: Int, contentOf: (Int) -> String
  ) -> [Message] {
    (1...count).map {
      Message(
        id: "m\($0)", conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
        content: contentOf($0), timestamp: Int64($0) * 1_000, status: .sent, type: .text)
    }
  }

  @Test(
    "search finds matches older than the window and scrolls to the newest one after loading it")
  func searchFindsMatchesOlderThanTheWindow() async {
    let all = Self.searchHistory(1_000) {
      $0 == 40 || $0 == 900 ? "the needle \($0)" : "text \($0)"
    }
    fixture.stubHistory(all)
    fixture.stubSearchable { all }
    fixture.messageRepository.stub {
      $0.positionOf = { _, id in all.firstIndex { $0.id == id }.map { all.count - 1 - $0 } }
    }
    let vm = await fixture.loadedViewModel()
    vm.onSearchStarted()

    vm.onSearchQueryChanged("needle")
    #expect(await advanceUntilIdle(vm, clock: clock))

    // Both matches count, though m900 is the only one in the window's reach at first
    #expect(vm.state.searchMatchIds == ["m900", "m40"])
    #expect(vm.state.scrollToMessageId == "m900")

    vm.onSearchOlder()
    #expect(await advanceUntilIdle(vm, clock: clock))

    #expect(vm.state.currentSearchMatchId == "m40")
    #expect(vm.state.messages.contains { $0.id == "m40" })
    #expect(vm.state.scrollToMessageId == "m40")
  }

  @Test("search reads a long history in pages and keeps only the matches")
  func searchReadsALongHistoryInPages() async {
    let all = Self.searchHistory(4_500) {
      $0 == 7 || $0 == 4_400 ? "the needle \($0)" : "text \($0)"
    }
    fixture.stubHistory(all)
    fixture.stubSearchable { all }
    let vm = await fixture.loadedViewModel()
    vm.onSearchStarted()

    vm.onSearchQueryChanged("needle")
    #expect(await advanceUntilIdle(vm, clock: clock))

    #expect(vm.state.searchMatchIds == ["m4400", "m7"])
    // 4500 rows in pages of 2000: 2000, 2000, 500
    let pages = fixture.messageRepository.calls.compactMap { call -> Int? in
      if case .getSearchablePage(_, _, _, let limit) = call { return limit }
      return nil
    }
    #expect(pages == [2_000, 2_000, 2_000])
  }

  @Test("a status change inside the window does not scan the history again, a new message does")
  func aStatusChangeDoesNotScanTheHistoryAgainANewMessageDoes() async {
    let first = [
      Message(
        id: "m1", conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
        content: "needle", timestamp: 1_000, status: .delivered, type: .text),
      Message(
        id: "m2", conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
        content: "x", timestamp: 2_000, status: .delivered, type: .text),
    ]
    let history = OSAllocatedUnfairLock(initialState: first)
    let (windows, feed) = AsyncThrowingStream<MessageWindow, any Error>.makeStream()
    fixture.messageRepository.stub { $0.getMessageWindow = { _, _ in windows } }
    fixture.stubSearchable { history.withLock { $0 } }
    feed.yield(MessageWindow(messages: first, hasOlder: false))
    // The window stays open, so the view model is settled once its other jobs are done
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { vm.state.isReady })
    vm.onSearchStarted()
    // The open window is a job that never ends, so the clock is moved by hand
    vm.onSearchQueryChanged("needle")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.searchDebounce)
    #expect(await waitUntil { vm.state.searchMatchIds == ["m1"] })
    #expect(await advanceUntilIdle(vm, clock: clock, parkedJobs: 1))
    let scans = {
      fixture.messageRepository.calls.filter {
        if case .getSearchablePage = $0 { return true }
        return false
      }.count
    }
    let before = scans()

    history.withLock { $0[1].status = .read }
    feed.yield(MessageWindow(messages: history.withLock { $0 }, hasOlder: false))
    #expect(await waitUntil { vm.state.messages.last?.status == .read })
    #expect(await advanceUntilIdle(vm, clock: clock, parkedJobs: 1))
    #expect(scans() == before)

    history.withLock {
      $0.append(
        Message(
          id: "m3", conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
          content: "needle", timestamp: 3_000, status: .delivered, type: .text))
    }
    feed.yield(MessageWindow(messages: history.withLock { $0 }, hasOlder: false))
    #expect(await waitUntil { vm.state.searchMatchIds == ["m3", "m1"] })
    #expect(scans() > before)
    feed.finish()
  }
}
