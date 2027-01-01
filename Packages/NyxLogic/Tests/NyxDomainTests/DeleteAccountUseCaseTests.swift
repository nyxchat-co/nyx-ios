import NyxFoundation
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
  private let messages = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let clock = TestClock()
  private let navia = OSAllocatedUnfairLock(initialState: [String: Word]())

  /// What Navia says of a DID other than "not a mailbox".
  enum Word: Sendable {
    case mailbox, unreadable, closed
  }

  private var verdict: MailboxVerdict {
    let navia = navia
    return { did in
      switch navia.withLock({ $0[did] }) {
      case .mailbox: return true
      case .unreadable: return nil
      case .closed: throw TestFailure("closed")
      case nil: return false
      }
    }
  }

  init() { channel = Channel(timeline) }

  private var handOver: HandOverGroupsUseCase {
    HandOverGroupsUseCase(
      messages: messages, groups: groups, mailboxes: mailboxes, mailboxVerdict: verdict,
      isMaximum: { false },
      isMain: { true }, ownMoveEnds: { _ in [] }, sleeper: clock)
  }

  /// Groups we administer, each with a member who can take over, as `did:b`. Leaving one records
  /// "hand-over" and runs `leaving`. With `thenClosed` the database closes with the first leave.
  private func givenAdminGroups(
    _ ids: [String], hidden: Set<String> = [], unable: Set<String> = [], thenClosed: Bool = false,
    leaving: @escaping @Sendable () async -> Void = {}
  ) {
    let left = OSAllocatedUnfairLock(initialState: Set<String>())
    let timeline = timeline
    let conversations = ids.map { id in
      Conversation(
        id: id, name: id, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
        createdAt: 0, updatedAt: 0, type: .group, status: .active, avatarUrl: nil,
        isHidden: hidden.contains(id))
    }
    messages.stub { $0.getConversationsIncludingHidden = { TestStreams.of(conversations) } }
    groups.stub {
      $0.observeGroupAdmin = { id in
        if thenClosed, !left.withLock({ $0.isEmpty }) {
          return TestStreams.failing(TestFailure("closed"))
        }
        let isUs = !left.withLock { $0.contains(id) }
        return TestStreams.of(
          unable.contains(id)
            ? GroupAdmin(isUs: isUs, unable: ["did:b"])
            : GroupAdmin(isUs: isUs, successors: ["did:b"]))
      }
      $0.getGroupMembers = { _ in TestStreams.of([GroupMember(name: "Bob", groupDid: "did:b")]) }
      $0.getOurGroupDid = { "did:us-\($0)" }
      $0.leaveGroup = { id in
        timeline.record("hand-over")
        _ = left.withLock { $0.insert(id) }
        await leaving()
        return .success(GroupFanOutResult(sent: 1, queued: 0))
      }
    }
  }

  private var useCase: DeleteAccountUseCase {
    let timeline = timeline
    return DeleteAccountUseCase(
      inviteRepository: invites, mediatorRoutingRepository: routing, mailboxRegistry: mailboxes,
      mailboxVerdict: verdict, channel: channel, handOver: handOver,
      retire: { timeline.record("retire") },
      log: NyxLog(.websocket), sleeper: clock)
  }

  private func wipeFails(_ timeline: Timeline) -> DeleteAccountUseCase {
    DeleteAccountUseCase(
      inviteRepository: invites, mediatorRoutingRepository: routing, mailboxRegistry: mailboxes,
      mailboxVerdict: verdict, channel: channel, handOver: handOver,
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
      mailboxVerdict: verdict, channel: channel, handOver: handOver,
      otherDevices: TimelineNotice(timeline: timeline),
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

  @Test(
    "a group is handed over once the mediator is reached and the other devices are told, before the first page"
  )
  func handsOverBeforeTheFirstPage() async throws {
    givenAdminGroups(["g"])
    let timeline = timeline
    let useCase = DeleteAccountUseCase(
      inviteRepository: invites, mediatorRoutingRepository: routing, mailboxRegistry: mailboxes,
      mailboxVerdict: verdict, channel: channel, handOver: handOver,
      otherDevices: TimelineNotice(timeline: timeline),
      retire: { timeline.record("retire") })

    #expect(await useCase() == .deleted)

    #expect(
      timeline.events == [
        "stop:true", "connect", "notice", "hand-over", "expect:true", "last", "retire",
      ])
  }

  @Test("no group is handed over when the mediator is not reached")
  func noSocketHandsNothingOver() async throws {
    givenAdminGroups(["g"])
    channel.connects = false

    #expect(await useCase() == .failed)

    #expect(!timeline.events.contains("hand-over"))
  }

  @Test("a handover that hangs never keeps the delete from going on past its time")
  func aHangingHandOverIsLeft() async throws {
    let gate = TestGate()
    // A leave that has begun is not stopped by a cancel
    givenAdminGroups(["g", "h"], leaving: { await Task { try? await gate.wait() }.value })
    let useCase = useCase
    let deleting = Task { await useCase() }

    #expect(await clock.waitForSleepers(1))
    #expect(!timeline.events.contains("last"))
    #expect(clock.nextDeadline == .at(DeleteAccountUseCase.handOverWait))
    clock.advance(by: DeleteAccountUseCase.handOverWait)

    #expect(await deleting.value == .deleted)
    #expect(timeline.events.last == "retire")
    gate.open()
  }

  @Test("a handover that fails never keeps the delete from going on")
  func aFailedHandOverIsPassedBy() async throws {
    messages.stub {
      $0.getConversationsIncludingHidden = { TestStreams.failing(TestFailure("store")) }
    }

    #expect(await useCase() == .deleted)
  }

  @Test("the DIDs of groups left whose keys remain are named with the rest")
  func endedGroupDidsAreNamed() async throws {
    routing.conversationDids = ["here"]
    routing.endedDids = ["left", "here"]

    _ = await useCase()

    #expect(channel.pages.map(\.dids) == [["here", "left"]])
  }

  @Test(
    "a failure says that groups were left only when one the screen lists was",
    arguments: [
      (Set<String>(), Set<String>(), DeleteAccountUseCase.Outcome.failedHandedOver),
      (Set(["g"]), Set<String>(), DeleteAccountUseCase.Outcome.failed),
      (Set<String>(), Set(["g"]), DeleteAccountUseCase.Outcome.failed),
    ])
  func failureAfterAHandOver(
    hidden: Set<String>, unable: Set<String>, outcome: DeleteAccountUseCase.Outcome
  ) async throws {
    givenAdminGroups(["g"], hidden: hidden, unable: unable)
    channel.answer(false, false, false)

    #expect(await useCase() == outcome)

    #expect(timeline.events.last == "stop:false")
  }

  @Test("a group left stays left when the session closes under the delete")
  func aLeaveIsRemembered() async throws {
    givenAdminGroups(["g"], thenClosed: true)
    channel.answer(false, false, false)

    #expect(await useCase() == .failedHandedOver)
  }

  @Test("a DID that Navia knows as a mailbox, or cannot answer for, is not named")
  func naviasMailboxesAreNotNamed() async throws {
    routing.conversationDids = ["here", "restored", "unreadable"]
    navia.withLock { $0 = ["restored": .mailbox, "unreadable": .unreadable] }

    #expect(await useCase() == .deleted)

    #expect(channel.pages.map(\.dids) == [["here"]])
  }

  @Test(
    "a delete that cannot tell its DIDs from mailboxes fails with no page",
    arguments: [(["a", "gone"], Word.closed), (["gone"], Word.unreadable)])
  func aDeleteThatCannotTellFails(dids: [String], word: Word) async throws {
    routing.conversationDids = dids
    navia.withLock { $0 = ["gone": word] }

    #expect(await useCase() == .failed)

    #expect(channel.pages.isEmpty)
    #expect(timeline.events == ["stop:true", "stop:false"])
  }

  @Test("erase only wipes the phone with no frame")
  func eraseOnlyWipesWithNoFrame() async throws {
    givenAdminGroups(["g"])

    try await useCase.eraseOnly()

    #expect(timeline.events == ["retire"])
  }
}

private struct TimelineNotice: AccountDeleteNotice {
  let timeline: Timeline

  func send() async { timeline.record("notice") }
}
