import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `DeleteAccountUseCase`. Ported from nyx-android's `DeleteAccountUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct DeleteAccountUseCaseTests {
  private final class Channel: AccountCloseChannel {
    struct Page: Equatable {
      let dids: [String]
      let last: Bool
    }

    private struct State: Sendable {
      var connects = true
      var answers: [Bool] = []
      var pages: [Page] = []
    }

    let timeline: Timeline
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ timeline: Timeline) { self.timeline = timeline }

    var connects: Bool {
      get { state.withLock { $0.connects } }
      set { state.withLock { $0.connects = newValue } }
    }

    /// The answers to successive pages; true when none is left.
    func answer(_ answers: Bool...) { state.withLock { $0.answers = answers } }

    var pages: [Page] { state.withLock { $0.pages } }

    func connect() async -> Bool {
      timeline.record("connect")
      return connects
    }

    func sendPage(_ dids: [String], last: Bool) async -> Bool {
      timeline.record(last ? "last" : "page")
      return state.withLock {
        $0.pages.append(Page(dids: dids, last: last))
        return $0.answers.isEmpty ? true : $0.answers.removeFirst()
      }
    }

    func expectClose(_ expected: Bool) { timeline.record("expect:\(expected)") }

    func stopAdvertising(_ stopped: Bool) { timeline.record("stop:\(stopped)") }
  }

  private let timeline = Timeline()
  private let invites = FakeInviteRepository()
  private let routing = FakeMediatorRoutingRepository()
  private let mailboxes = FakeMailboxRegistry()
  private let channel: Channel

  init() { channel = Channel(timeline) }

  private var useCase: DeleteAccountUseCase {
    let timeline = timeline
    return DeleteAccountUseCase(
      inviteRepository: invites, mediatorRoutingRepository: routing, mailboxRegistry: mailboxes,
      channel: channel, retire: { timeline.record("retire") })
  }

  private func wipeFails(_ timeline: Timeline) -> DeleteAccountUseCase {
    DeleteAccountUseCase(
      inviteRepository: invites, mediatorRoutingRepository: routing, mailboxRegistry: mailboxes,
      channel: channel,
      retire: {
        timeline.record("retire")
        throw TestFailure("db")
      })
  }

  private func dids(_ count: Int) -> [String] { (0..<count).map { "d\($0)" } }

  @Test("sends pages of 64 and then the last page, and wipes the phone only after it")
  func sendsPagesThenLastThenWipes() async throws {
    routing.conversationDids = dids(130)

    let outcome = await useCase()

    #expect(outcome == .deleted)
    #expect(channel.pages.map(\.dids.count) == [64, 64, 2])
    #expect(channel.pages.map(\.last) == [false, false, true])
    #expect(
      timeline.events == ["stop:true", "connect", "page", "page", "expect:true", "last", "retire"])
  }

  @Test("the other devices are told to delete before the first page goes out")
  func otherDevicesAreToldFirst() async throws {
    let timeline = timeline
    let useCase = DeleteAccountUseCase(
      inviteRepository: invites, mediatorRoutingRepository: routing, mailboxRegistry: mailboxes,
      channel: channel, otherDevices: TimelineNotice(timeline: timeline),
      retire: { timeline.record("retire") })

    #expect(await useCase() == .deleted)

    #expect(timeline.events == ["stop:true", "connect", "notice", "expect:true", "last", "retire"])
  }

  @Test("an account with no DIDs sends one empty last page")
  func emptyAccountSendsOneEmptyLastPage() async throws {
    #expect(await useCase() == .deleted)

    #expect(channel.pages == [.init(dids: [], last: true)])
  }

  @Test("the DIDs of invites and conversations are deduped and mailboxes are left out")
  func receiveDidsAreDedupedWithoutMailboxes() async throws {
    invites.stub { $0.pendingInviteDids = { ["a", "b", "mb"] } }
    routing.conversationDids = ["b", "c", "mb", ""]
    mailboxes.dids = ["mb"]

    _ = await useCase()

    #expect(channel.pages.map(\.dids) == [["a", "b", "c"]])
  }

  @Test("a page that is refused three times fails and wipes nothing")
  func refusedPageFailsAndWipesNothing() async throws {
    routing.conversationDids = dids(70)
    channel.answer(false, false, false)

    #expect(await useCase() == .failed)

    #expect(
      timeline.events == [
        "stop:true", "connect", "page", "connect", "page", "connect", "page", "stop:false",
      ])
  }

  @Test("a page that fails once is sent again and the delete goes on")
  func aFailedPageIsSentAgain() async throws {
    routing.conversationDids = dids(3)
    channel.answer(false)

    #expect(await useCase() == .deleted)

    #expect(
      timeline.events == [
        "stop:true", "connect", "expect:true", "last", "expect:false", "connect", "expect:true",
        "last",
        "retire",
      ])
  }

  @Test("a last page that fails takes the expected close back and wipes nothing")
  func failedLastPageTakesTheMarkBack() async throws {
    routing.conversationDids = dids(3)
    channel.answer(false, false, false)
    let tries: [String] = Array(
      repeating: ["connect", "expect:true", "last", "expect:false"], count: 3
    ).flatMap { $0 }

    #expect(await useCase() == .failed)

    #expect(timeline.events == ["stop:true"] + tries + ["stop:false"])
  }

  @Test("no socket fails before any page and wipes nothing")
  func noSocketFailsBeforeAnyPage() async throws {
    channel.connects = false

    #expect(await useCase() == .failed)

    #expect(timeline.events == ["stop:true", "connect", "stop:false"])
  }

  @Test("DIDs that cannot be read fail the delete and wipe nothing")
  func unreadableDidsFailTheDelete() async throws {
    invites.stub { $0.pendingInviteDids = { throw TestFailure("store") } }

    #expect(await useCase() == .failed)

    #expect(timeline.events == ["stop:true", "stop:false"])
  }

  @Test("advertising stops before the first page and stays stopped after a delete")
  func advertisingStopsBeforeTheFirstPage() async throws {
    routing.conversationDids = dids(65)

    #expect(await useCase() == .deleted)

    #expect(timeline.events.first == "stop:true")
    #expect(!timeline.events.contains("stop:false"))
  }

  @Test("aged out and expired invite DIDs are named too, once, with mailboxes left out")
  func agedOutAndExpiredDidsAreNamed() async throws {
    invites.stub {
      $0.pendingInviteDids = { ["a"] }
      $0.expiredInviteDids = { ["d", "c"] }
    }
    routing.conversationDids = ["b"]
    routing.agedOutDids = ["c", "a", "mb"]
    mailboxes.dids = ["mb"]

    _ = await useCase()

    #expect(channel.pages.map(\.dids) == [["a", "b", "c", "d"]])
  }

  @Test(
    "a wipe that throws after the last page ACK is a wipe failure and advertising stays stopped")
  func wipeFailureAfterTheDelete() async throws {
    #expect(await wipeFails(timeline)() == .wipeFailed)

    #expect(timeline.events == ["stop:true", "connect", "expect:true", "last", "retire"])
  }

  @Test("erase only wipes the phone with no frame")
  func eraseOnlyWipesWithNoFrame() async throws {
    try await useCase.eraseOnly()

    #expect(timeline.events == ["retire"])
  }
}

private struct TimelineNotice: AccountDeleteNotice {
  let timeline: Timeline

  func send() async { timeline.record("notice") }
}
