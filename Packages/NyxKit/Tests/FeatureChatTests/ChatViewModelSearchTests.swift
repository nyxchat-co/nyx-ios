import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureChat

/// Searching the conversation from the chat screen: nyx-android's `ChatViewModelTest` "In-conversation
/// search" cases, each under its name. The window and reply cases of the same commit are with their
/// groups (`ChatViewModelWindowTests`, `ChatViewModelReplyTests`).
///
/// A search reads the stored history in keyset pages (`stubSearchable`), not the window the screen
/// holds, and waits for typing to pause on the view model's clock, which `TestClock` moves in place
/// of Android's `testDispatcher.scheduler`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelSearchTests {
  private let fixture = ChatFixture()
  private let clock = TestClock()

  init() {
    fixture.clock = clock
  }

  private nonisolated static func message(
    _ id: String, _ content: String, _ timestamp: Int64, type: MessageType = .text
  ) -> Message {
    Message(
      id: id, conversationId: ChatFixture.conversationId, senderId: "user_alice",
      content: content, timestamp: timestamp, status: .delivered, type: type)
  }

  /// A loaded view model over `messages`, with search open: Android's `searchViewModel`.
  private func searchViewModel(_ messages: Message...) async -> ChatViewModel {
    fixture.stubMessages(messages)
    fixture.stubSearchable { messages }
    let vm = await fixture.loadedViewModel()
    vm.onSearchStarted()
    return vm
  }

  /// Runs the view model's jobs to rest, moving the clock past each debounce, and fails the test
  /// when they do not settle.
  private func idle(_ vm: ChatViewModel) async {
    #expect(await advanceUntilIdle(vm, clock: clock))
  }

  @Test("search matches ignoring case and diacritics, newest first, and starts on the newest")
  func searchMatchesIgnoringCaseAndDiacriticsNewestFirstAndStartsOnTheNewest() async {
    let vm = await searchViewModel(
      Self.message("old", "Un CAF\u{00C9} s'il vous pla\u{00EE}t", 1_000),
      Self.message("mid", "nothing here", 2_000),
      Self.message("new", "cafe time", 3_000))

    vm.onSearchQueryChanged("cafe")
    await idle(vm)

    #expect(vm.state.searchMatchIds == ["new", "old"])
    #expect(vm.state.searchIndex == 0)
    #expect(vm.state.currentSearchMatchId == "new")
    #expect(vm.state.scrollToMessageId == "new", "The list is sent to the newest match")
  }

  @Test("search waits for typing to pause")
  func searchWaitsForTypingToPause() async {
    let vm = await searchViewModel(Self.message("a", "hello", 1_000))

    vm.onSearchQueryChanged("hel")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.searchDebounce - .milliseconds(1))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(vm.state.searchMatchIds.isEmpty)

    clock.advance(by: .milliseconds(1))
    #expect(await waitUntil { vm.state.searchMatchIds == ["a"] })
  }

  @Test("search skips system notices and finds nothing for a blank query")
  func searchSkipsSystemNoticesAndFindsNothingForABlankQuery() async {
    let vm = await searchViewModel(
      Self.message("sys", "Messages are end-to-end encrypted", 1_000, type: .system),
      Self.message("a", "encrypted note", 2_000))

    vm.onSearchQueryChanged("encrypted")
    await idle(vm)
    #expect(vm.state.searchMatchIds == ["a"])

    vm.onSearchQueryChanged("   ")
    await idle(vm)
    #expect(vm.state.searchMatchIds.isEmpty)
    #expect(!vm.state.searchHasNoResults)
  }

  @Test("search reports no results only once the query has been searched")
  func searchReportsNoResultsOnlyOnceTheQueryHasBeenSearched() async {
    let vm = await searchViewModel(Self.message("a", "hello", 1_000))

    vm.onSearchQueryChanged("zzz")
    #expect(!vm.state.searchHasNoResults, "Still debouncing")
    await idle(vm)

    #expect(vm.state.searchHasNoResults)
    #expect(vm.state.currentSearchMatchId == nil)
  }

  @Test("older and newer stop at the ends and scroll to each match")
  func olderAndNewerStopAtTheEndsAndScrollToEachMatch() async {
    let vm = await searchViewModel(
      Self.message("m1", "x", 1_000), Self.message("m2", "x", 2_000),
      Self.message("m3", "x", 3_000))
    vm.onSearchQueryChanged("x")
    await idle(vm)
    #expect(!vm.state.canSearchNewer)

    vm.onSearchNewer()
    #expect(vm.state.searchIndex == 0)

    vm.onSearchOlder()
    #expect(vm.state.currentSearchMatchId == "m2")
    #expect(vm.state.scrollToMessageId == "m2")
    vm.onSearchOlder()
    #expect(vm.state.currentSearchMatchId == "m1")
    #expect(!vm.state.canSearchOlder)

    vm.onSearchOlder()
    #expect(vm.state.searchIndex == 2)

    vm.onSearchNewer()
    #expect(vm.state.currentSearchMatchId == "m2")
  }

  @Test("leaving search clears the query, the matches and the scroll target")
  func leavingSearchClearsTheQueryTheMatchesAndTheScrollTarget() async {
    let vm = await searchViewModel(Self.message("a", "hello", 1_000))
    vm.onSearchQueryChanged("hello")
    await idle(vm)

    vm.onSearchClosed()

    #expect(!vm.state.isSearching)
    #expect(vm.state.searchQuery == "")
    #expect(vm.state.searchedQuery == "")
    #expect(vm.state.searchMatchIds.isEmpty)
    #expect(vm.state.scrollToMessageId == nil)
  }

  @Test("SEARCH from the header menu opens search and closes the menu")
  func searchFromTheHeaderMenuOpensSearchAndClosesTheMenu() async {
    let vm = await fixture.loadedViewModel()
    vm.onMoreOptions()

    vm.onChatMenuActionClicked(.search)

    #expect(vm.state.isSearching)
    #expect(!vm.state.showChatMenu)
  }

  @Test("closing search after typing leaves no scroll target and no matches")
  func closingSearchAfterTypingLeavesNoScrollTargetAndNoMatches() async {
    let vm = await searchViewModel(Self.message("a", "hello", 1_000))
    vm.onSearchQueryChanged("hello")
    vm.onSearchClosed()
    await idle(vm)

    #expect(vm.state.scrollToMessageId == nil)
    #expect(vm.state.searchMatchIds.isEmpty)
  }

  @Test("typing again within the debounce keeps the first query from landing")
  func typingAgainWithinTheDebounceKeepsTheFirstQueryFromLanding() async {
    let vm = await searchViewModel(Self.message("a", "hello", 1_000))

    vm.onSearchQueryChanged("hel")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.searchDebounce - .milliseconds(50))
    vm.onSearchQueryChanged("hell")
    // The first query's sleep is cancelled and the second one has begun
    #expect(await waitUntil { clock.sleepRequestCount == 2 && clock.sleeperCount == 1 })
    clock.advance(by: .milliseconds(60))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(vm.state.searchMatchIds.isEmpty, "The first query's deadline has passed")

    await idle(vm)
    #expect(vm.state.searchMatchIds == ["a"])
    #expect(vm.state.searchedQuery == "hell")
  }

  @Test("a trailing space does not change what is found")
  func aTrailingSpaceDoesNotChangeWhatIsFound() async {
    let vm = await searchViewModel(Self.message("a", "hello world", 1_000))

    vm.onSearchQueryChanged("hello ")
    await idle(vm)

    #expect(vm.state.searchMatchIds == ["a"])
    #expect(!vm.state.searchHasNoResults)

    vm.onSearchQueryChanged("zzz ")
    await idle(vm)
    #expect(vm.state.searchHasNoResults)
  }

  @Test("a message arriving mid-search is counted and the current match stays put")
  func aMessageArrivingMidSearchIsCountedAndTheCurrentMatchStaysPut() async {
    let history = OSAllocatedUnfairLock(initialState: [
      Self.message("m1", "x", 1_000), Self.message("m2", "x", 2_000),
    ])
    let (windows, feed) = AsyncThrowingStream<MessageWindow, any Error>.makeStream()
    fixture.messageRepository.stub { $0.getMessageWindow = { _, _ in windows } }
    fixture.stubSearchable { history.withLock { $0 } }
    feed.yield(MessageWindow(messages: history.withLock { $0 }, hasOlder: false))
    // The window stays open, so the view model is settled once its other jobs are done
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { vm.state.isReady })
    vm.onSearchStarted()
    // The open window is a job that never ends, so the clock is moved by hand
    vm.onSearchQueryChanged("x")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.searchDebounce)
    #expect(await waitUntil { vm.state.searchMatchIds == ["m2", "m1"] })
    vm.onSearchOlder()
    #expect(vm.state.currentSearchMatchId == "m1")

    history.withLock { $0.append(Self.message("m3", "x", 3_000)) }
    feed.yield(MessageWindow(messages: history.withLock { $0 }, hasOlder: false))
    #expect(await waitUntil { vm.state.searchMatchIds == ["m3", "m2", "m1"] })

    #expect(vm.state.currentSearchMatchId == "m1", "The current match is the same message")

    history.withLock { $0.removeAll { $0.id == "m1" } }
    feed.yield(MessageWindow(messages: history.withLock { $0 }, hasOlder: false))
    #expect(await waitUntil { vm.state.searchMatchIds == ["m3", "m2"] })
    #expect(vm.state.currentSearchMatchId != nil, "Falls back to a match that still exists")
    feed.finish()
  }

  @Test("an older tap made while a refresh scans is kept when the scan lands")
  func anOlderTapMadeWhileARefreshScansIsKeptWhenTheScanLands() async {
    let history = OSAllocatedUnfairLock(initialState: [
      Self.message("m1", "x", 1_000), Self.message("m2", "x", 2_000),
      Self.message("m3", "x", 3_000),
    ])
    // The scan waits at the gate once `hold` is set, and `entered` counts the pages it asked for
    let hold = OSAllocatedUnfairLock(initialState: false)
    let entered = OSAllocatedUnfairLock(initialState: 0)
    let (gated, gate) = AsyncStream<Void>.makeStream()
    let (windows, feed) = AsyncThrowingStream<MessageWindow, any Error>.makeStream()
    fixture.messageRepository.stub { $0.getMessageWindow = { _, _ in windows } }
    fixture.stubSearchable(
      beforeEachPage: {
        if hold.withLock({ $0 }) {
          entered.withLock { $0 += 1 }
          var released = gated.makeAsyncIterator()
          _ = await released.next()
        }
      },
      { history.withLock { $0 } })
    feed.yield(MessageWindow(messages: history.withLock { $0 }, hasOlder: false))
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { vm.state.isReady })
    vm.onSearchStarted()
    vm.onSearchQueryChanged("x")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.searchDebounce)
    #expect(await waitUntil { vm.state.searchMatchIds == ["m3", "m2", "m1"] })
    #expect(vm.state.currentSearchMatchId == "m3")

    // A message arrives and its refresh starts, captured on m3, and waits for its page
    hold.withLock { $0 = true }
    history.withLock { $0.append(Self.message("m4", "x", 4_000)) }
    feed.yield(MessageWindow(messages: history.withLock { $0 }, hasOlder: false))
    #expect(await waitUntil { entered.withLock { $0 } == 1 })

    vm.onSearchOlder()
    #expect(vm.state.currentSearchMatchId == "m2")
    hold.withLock { $0 = false }
    gate.yield(())
    #expect(await waitUntil { vm.state.searchMatchIds == ["m4", "m3", "m2", "m1"] })

    #expect(vm.state.currentSearchMatchId == "m2", "The tap made meanwhile is kept")
    #expect(vm.state.searchIndex == 2)
    feed.finish()
    gate.finish()
  }

  @Test("each landing on a match is a repeatable jump, also onto the message the list is on")
  func eachLandingOnAMatchIsARepeatableJump() async {
    let vm = await searchViewModel(
      Self.message("m1", "xyz", 1_000), Self.message("m2", "xyz", 2_000),
      Self.message("m3", "other", 3_000))
    vm.onSearchQueryChanged("x")
    await idle(vm)
    #expect(vm.state.scrollToMessageId == "m2")
    let landed = vm.state.scrollJumpTicket
    #expect(landed > 0, "A new query's landing is repeatable")

    // The screen scrolled to m2 and cleared the target; a query whose newest match is m2 again
    // is a new jump
    vm.clearScrollToMessage()
    vm.onSearchQueryChanged("y")
    await idle(vm)
    #expect(vm.state.scrollToMessageId == "m2")
    #expect(vm.state.scrollJumpTicket == landed + 1)

    // Older and newer are repeatable as well
    vm.clearScrollToMessage()
    vm.onSearchOlder()
    #expect(vm.state.currentSearchMatchId == "m1")
    #expect(vm.state.scrollJumpTicket == landed + 2)
    vm.clearScrollToMessage()
    vm.onSearchNewer()
    #expect(vm.state.currentSearchMatchId == "m2")
    #expect(vm.state.scrollJumpTicket == landed + 3)
  }

  @Test("the window grown for a search is not trimmed back at the newest message")
  func theWindowGrownForASearchIsNotTrimmedBackAtTheNewestMessage() async {
    let all = (1...500).map { Self.message("m\($0)", "Message \($0)", Int64($0) * 1_000) }
    fixture.stubHistory(all)
    fixture.stubSearchable { all }
    let vm = await fixture.loadedViewModel()
    vm.loadOlder()
    await idle(vm)
    #expect(vm.state.messages.count == 400)

    vm.onSearchStarted()
    vm.onAtLatest()
    await idle(vm)

    #expect(fixture.windowLimits == [200, 400])
    #expect(vm.state.messages.count == 400)

    // Without a search the same call trims it
    vm.onSearchClosed()
    vm.onAtLatest()
    await idle(vm)
    #expect(fixture.windowLimits == [200, 400, 200])
  }
}
