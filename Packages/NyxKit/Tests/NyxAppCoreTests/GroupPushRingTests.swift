import Foundation
import NyxCall
import NyxCallProtocol
import NyxData
import NyxDomain
import NyxGroupCall
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

/// The ring a VoIP push woke the phone for, once the call lane said it is a group call's: the
/// generic call is rung on as the group call, or ended at once, and Answer hands it over.
@Suite(.timeLimit(.minutes(1)))
struct GroupPushRingTests {
  private static let now: Int64 = 1_800_000_000_000
  private static let member = "did:peer:2.EzMember"
  private static let memberLaptop = "did:peer:2.EzMemberLaptop"
  private static let callId = "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c"
  private static let uuid = UUID()

  private final class Record: Sendable {
    let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    let holds = OSAllocatedUnfairLock(initialState: 0)
    let sessionHolds = OSAllocatedUnfairLock(initialState: 0)
    /// The ring ids a `gcall-ring` was noted read by.
    let read = OSAllocatedUnfairLock<[String]>(initialState: [])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
  }

  private static let start = call(endedAt: nil)

  private static func call(_ id: String = callId, endedAt: Int64?) -> GroupCall {
    GroupCall(
      callId: id, groupId: "g1", starterDid: member,
      secret: GroupCallSecret(bytes: Data(repeating: 7, count: 32)), video: false,
      startedAt: now - 2_000, endedAt: endedAt, own: false)
  }

  /// The start is there from `startAt` on the clock of the ring, never when nil. `stepMs` is how
  /// far each reading moves that clock, and `lane` what the mediator's queue says at a time on it.
  /// `onWait` runs once, at the first look for the start, as a person acting on the call while the
  /// app waits for it. `second` is the generic ring of a push that comes after the first, and
  /// `holds` the only ids a generic ring is handed over for, every one when nil. `onTake` runs while
  /// the ring is asked for.
  private func ring(
    generic: CallController.GenericRing? = .init(uuid: uuid, answered: false),
    second: CallController.GenericRing? = nil,
    call: GroupCall = start, startAt: Int64? = 0, muted: Bool = false, busy: Bool = false,
    stepMs: Int64 = 0, lane: @escaping @Sendable (Int64) -> Int? = { _ in 1 },
    peek: GroupCallPeek = GroupCallPeek(count: 2), record: Record,
    claims: GroupRingClaims = GroupRingClaims(), isDeclined: Bool = false,
    answer: GroupCallAnswer? = nil, ourDid: String = "did:peer:2.EzUs", holds: Set<String>? = nil,
    onTake: (@Sendable (GroupPushRing, String?) async -> Void)? = nil,
    onWait: (@Sendable (GroupPushRing) async -> Void)? = nil,
    onRing: (@Sendable (GroupPushRing) async -> Void)? = nil
  ) -> GroupPushRing {
    // Its own zero: no time of a row is held against it
    let clock = OSAllocatedUnfairLock<Int64>(initialState: 0)
    let waited = OSAllocatedUnfairLock(initialState: false)
    let generics = OSAllocatedUnfairLock(initialState: [generic, second])
    let box = OSAllocatedUnfairLock<GroupPushRing?>(initialState: nil)
    let push = GroupPushRing(
      ports: GroupPushRing.Ports(
        takeRing: { id in
          if let onTake, let push = box.withLock({ $0 }) { await onTake(push, id) }
          guard holds?.contains(id ?? "") != false else { return nil }
          return generics.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        },
        isDeclined: { _ in isDeclined },
        readRing: { id in record.read.withLock { $0.append(id) } },
        call: { id in
          if let onWait, !waited.withLock({ $0 }), let push = box.withLock({ $0 }) {
            waited.withLock { $0 = true }
            await onWait(push)
          }
          guard startAt.map({ $0 <= clock.withLock { $0 } }) == true else { return nil }
          return id == Self.callId ? call : Self.call(id, endedAt: nil)
        },
        queueSteps: { lane(clock.withLock { $0 }) },
        chat: { _ in (muted, 3) },
        ourDid: { _ in ourDid },
        rootOf: { $0 == Self.memberLaptop ? Self.member : $0 },
        busy: { busy }, claims: claims,
        ring: { uuid, _ in
          record.add("ring \(uuid == Self.uuid)")
          if let onRing, let push = box.withLock({ $0 }) { await onRing(push) }
        },
        end: { uuid, reason in record.add("end \(uuid == Self.uuid) \(reason)") },
        waits: { await answer?.waits(callId: $0, system: $1, isWarned: $2, atPin: $3) },
        waitIsOver: { await answer?.waitIsOver(system: $0) },
        answered: { callId, uuid in
          record.add("answered \(callId == Self.callId && uuid == Self.uuid)")
          await answer?.answered(callId: callId, system: uuid)
        },
        failed: { record.add("failed \($0)") },
        notify: { record.add("notify \($0)") }, clearStray: { record.add("clear") },
        peek: { _ in peek },
        holdRoute: { _ in record.holds.withLock { $0 += 1 } },
        releaseRoute: { _ in record.holds.withLock { $0 -= 1 } },
        holdSession: { held in record.sessionHolds.withLock { $0 += held ? 1 : -1 } },
        monotonicMs: {
          clock.withLock { now in
            defer { now += stepMs }
            return now
          }
        },
        watchPeriodMs: { 0 }))
    box.withLock { $0 = push }
    return push
  }

  private var delivery: GroupRingDelivery { delivery(from: Self.member) }

  private func delivery(
    from ringer: String, callId: String = callId, ringID: String = "a0a1a2a3a4a5a6a7"
  ) -> GroupRingDelivery {
    GroupRingDelivery(
      groupId: "g1", callId: callId, from: ringer, to: "did:peer:2.EzUs", ageMs: 1_000,
      ringID: ringID)
  }

  private func waitFor(_ record: Record, _ line: String) async {
    for _ in 0..<1_000 where !record.all.contains(line) {
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  @Test("a found start rings on as the group call, and Answer hands it over unended")
  func foundRingsAndAnswerHandsOver() async {
    let record = Record()
    let push = ring(record: record)

    await push.received(delivery)
    #expect(record.sessionHolds.withLock { $0 } == 1)
    await push.systemEvent(.answer(Self.uuid))

    #expect(record.all == ["ring true", "clear", "answered true"])
    await waitUntil { record.holds.withLock { $0 } == 0 }
    #expect(record.holds.withLock { $0 } == 0)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a ring declined while the system shows it as the group call leaves nothing behind")
  func declinedAsItIsShown() async throws {
    let record = Record()
    let push = ring(record: record, onRing: { await $0.systemEvent(.end(Self.uuid)) })

    await push.received(delivery)
    // A watch of the ring would hold the room's circuit by now
    try await Task.sleep(for: .milliseconds(50))

    #expect(await !push.isEngaged)
    #expect(record.all == ["ring true", "clear"])
    #expect(record.holds.withLock { $0 } == 0)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a delivery that comes again during the wait leaves the ring to the first")
  func deliveredTwice() async {
    let record = Record()
    let push = ring(
      record: record,
      onWait: { push in
        await push.received(delivery)
        record.add("taking \(await push.isTaking(Self.callId))")
      })

    await push.received(delivery)

    #expect(record.all.prefix(2) == ["taking true", "ring true"])
    await push.systemEvent(.end(Self.uuid))
  }

  @Test(
    "while the first waits or rings, another ring takes nothing over and its id is noted read",
    arguments: [true, false])
  func secondRing(duringTheWait: Bool) async {
    let record = Record()
    let second = CallController.GenericRing(uuid: UUID(), answered: false)
    let other = delivery(from: Self.member, callId: "other", ringID: "b0b1b2b3b4b5b6b7")
    let push = ring(
      second: second, record: record,
      onWait: { if duringTheWait { await $0.received(other) } })

    await push.received(delivery)
    if !duringTheWait { await push.received(other) }

    #expect(record.all == ["ring true", "clear"])
    #expect(record.read.withLock { $0 } == ["b0b1b2b3b4b5b6b7"])
    await push.appLocked()
    #expect(
      record.all == ["ring true", "clear", "end true remoteEnded", "notify missedGroupCall"])
  }

  @Test("a ring that comes right after a decline rings, and the declined one leaves it alone")
  func ringAfterADecline() async {
    let record = Record()
    let second = CallController.GenericRing(uuid: UUID(), answered: false)
    let other = delivery(from: Self.member, callId: "other")
    let push = ring(
      second: second, record: record,
      onWait: {
        await $0.systemEvent(.end(Self.uuid))
        await $0.received(other)
      })

    await push.received(delivery)

    #expect(record.all == ["ring false", "clear"])
    await push.appLocked()
    #expect(record.all.suffix(2) == ["end false remoteEnded", "notify missedGroupCall"])
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test(
    "a decline or a lock ends the wait at once, and only a declined call never rings again",
    arguments: [true, false])
  func waitIsOver(declined: Bool) async {
    let record = Record()
    let claims = GroupRingClaims()
    let push = ring(
      startAt: nil, record: record, claims: claims,
      onWait: { push in
        if declined { await push.systemEvent(.end(Self.uuid)) } else { await push.appLocked() }
        record.add("engaged \(await push.isEngaged)")
      })

    await push.received(delivery)

    #expect(record.all == (declined ? [] : ["end true remoteEnded"]) + ["engaged false"])
    #expect(claims.isClaimed(Self.callId) == declined)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a ring from a linked device of the starter rings as one from the starter")
  func linkedDeviceRings() async {
    let record = Record()
    let push = ring(record: record)

    await push.received(delivery(from: Self.memberLaptop))

    #expect(record.all == ["ring true", "clear"])
    await push.systemEvent(.end(Self.uuid))
  }

  /// How a ring that comes to nothing ends.
  struct Refusal: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var answered = false
    var muted = false
    var startAt: Int64? = 0
    var isOver = false
    let lines: [String]
  }

  @Test(
    "a refused ring ends unrung, and says that the call ended only when its end was read",
    arguments: [
      Refusal(testDescription: "no start", startAt: nil, lines: ["end true remoteEnded"]),
      Refusal(
        testDescription: "answered, no start", answered: true, startAt: nil,
        lines: ["end true failed", "failed unavailable"]),
      Refusal(
        testDescription: "answered, the end was read", answered: true, isOver: true,
        lines: ["end true remoteEnded", "failed gone"]),
    ])
  func refusedEnds(_ refusal: Refusal) async {
    let record = Record()

    await ring(
      generic: .init(uuid: Self.uuid, answered: refusal.answered),
      call: Self.call(endedAt: refusal.isOver ? Self.now : nil),
      startAt: refusal.startAt, muted: refusal.muted, stepMs: GroupPushRing.startWaitMs,
      record: record
    ).received(delivery)

    #expect(record.all == refusal.lines)
  }

  /// The wait for a start, with what the mediator's queue says at each time of it.
  struct StartWait: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var answered = true
    let startAt: Int64
    let lane: @Sendable (Int64) -> Int?
    let isFound: Bool
  }

  @Test(
    "the start is waited for while the queue still comes, for at most 45 s",
    arguments: [
      StartWait(
        testDescription: "a backlog", startAt: 35_000, lane: { Int(min($0, 30_000)) },
        isFound: true),
      StartWait(
        testDescription: "a late connection", startAt: 30_000, lane: { $0 < 25_000 ? nil : 1 },
        isFound: true),
      StartWait(
        testDescription: "a drained queue", startAt: 25_000, lane: { _ in 1 }, isFound: false),
      StartWait(
        testDescription: "a queue without end", startAt: 55_000, lane: { Int($0) }, isFound: false),
      StartWait(
        testDescription: "a ring nobody answered", answered: false, startAt: 50_000,
        lane: { Int($0) }, isFound: false),
    ])
  func waitsForTheStart(_ wait: StartWait) async {
    let record = Record()

    await ring(
      generic: .init(uuid: Self.uuid, answered: wait.answered), startAt: wait.startAt,
      stepMs: 5_000, lane: wait.lane, record: record
    ).received(delivery)

    #expect(record.all.contains("answered true") == wait.isFound)
    #expect(record.all.contains("failed unavailable") == (wait.answered && !wait.isFound))
  }

  @Test("a ring refused for another call leaves the chat's notice, unless it was declined")
  func refusedLeavesTheNotice() async {
    let record = Record()
    await ring(busy: true, record: record).received(delivery)
    #expect(record.all == ["end true remoteEnded", "notify chat"])

    let declined = Record()
    await ring(
      busy: true, record: declined, onWait: { await $0.systemEvent(.end(Self.uuid)) }
    ).received(delivery)
    #expect(declined.all.isEmpty)
  }

  /// Why a ring is not for this phone to take.
  enum NotTaken: CaseIterable { case muted, claimed, notOurs }

  @Test(
    "a ring of a muted chat, of a claimed call or to another DID takes nothing over, closes its id",
    arguments: NotTaken.allCases)
  func closesItsOwnID(why: NotTaken) async {
    let record = Record()
    let claims = GroupRingClaims()
    if why == .claimed { _ = claims.claim(Self.callId) }
    let push = ring(
      muted: why == .muted, record: record, claims: claims,
      ourDid: why == .notOurs ? "did:peer:2.EzOther" : "did:peer:2.EzUs")

    await push.received(delivery)

    #expect(record.all.isEmpty)
    #expect(record.read.withLock { $0 } == ["a0a1a2a3a4a5a6a7"])
    #expect(claims.isClaimed(Self.callId) == (why == .claimed))
  }

  @Test("a ring read while an older one of the group is taken waits its turn, and rings")
  func takenInTurn() async {
    let record = Record()
    let older = delivery(from: Self.member, callId: "other")
    let newerID = "b0b1b2b3b4b5b6b7"
    let newer = delivery(from: Self.member, ringID: newerID)
    let second = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    // The answered ring is the newer one's: the older call is over
    let push = ring(
      record: record, holds: [newerID],
      onTake: { push, id in
        guard id != newerID else { return }
        second.withLock { $0 = Task { await push.received(newer) } }
        // Until the newer ring waits behind this one, or was turned away
        while await !push.isTakeQueued, !record.read.withLock({ $0.contains(newerID) }) {
          await Task.yield()
        }
      })

    await push.received(older)
    await second.withLock { $0 }?.value

    #expect(record.all == ["ring true", "clear"])
    #expect(record.read.withLock { $0 }.isEmpty)
    await push.systemEvent(.end(Self.uuid))
  }

  @Test("a declined ring read while another waits for its start still claims its call")
  func declinedBesideARing() async {
    let claims = GroupRingClaims()
    let other = delivery(from: Self.member, callId: "other", ringID: "b0b1b2b3b4b5b6b7")
    let push = ring(
      record: Record(), claims: claims, isDeclined: true, onWait: { await $0.received(other) })

    await push.received(delivery)

    #expect(claims.isClaimed("other"))
    await push.systemEvent(.end(Self.uuid))
  }

  @Test("a ring answered behind the PIN is handed over as the group call once the start is read")
  func answeredBehindThePin() async {
    let record = Record()

    await ring(generic: .init(uuid: Self.uuid, answered: true), record: record).received(delivery)

    #expect(record.all == ["answered true", "ring true", "clear"])
  }

  @Test(
    "what the person does during the wait for the start is carried out after it",
    arguments: ["answer", "decline"])
  func actedDuringTheWait(action: String) async {
    let record = Record()
    let push = ring(
      record: record,
      onWait: { push in
        await push.systemEvent(action == "answer" ? .answer(Self.uuid) : .end(Self.uuid))
      })

    await push.received(delivery)

    #expect(record.all == (action == "answer" ? ["answered true", "ring true", "clear"] : []))
  }

  /// The IP question of an answered ring whose start is read after `onWait`, and what comes of it.
  struct Question: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var answered = true
    var isWarned = false
    var leavesTor = true
    var startAt: Int64? = 0
    var isOver = false
    /// Runs before the start is read, with the question as it is then.
    var onWait: @Sendable (GroupPushRing, GroupCallAnswer) async -> Void = { _, _ in }
    /// Each join, with whether the question was accepted.
    var joins: [Bool] = []
    /// Whether the question is open once the ring is worked out.
    var asks = false
  }

  @Test(
    "an answered ring asks the IP question before its start is read, and joins with what was said",
    arguments: [
      Question(testDescription: "accepted on the generic ring", isWarned: true, joins: [true]),
      Question(
        testDescription: "accepted before the start is read",
        onWait: { _, answer in await answer.confirm(callId: callId) }, joins: [true]),
      Question(testDescription: "still open as the start is read", asks: true),
      Question(
        testDescription: "answered during the wait", answered: false,
        onWait: { push, answer in
          await push.systemEvent(.answer(uuid))
          await answer.confirm(callId: callId)
        }, joins: [true]),
      Question(
        testDescription: "accepted for another call",
        onWait: { _, answer in await answer.confirm(callId: "other") }, asks: true),
      Question(
        testDescription: "the phone locks after it was accepted", isWarned: true,
        onWait: { _, answer in await answer.phoneLocked() }, asks: true),
      Question(
        testDescription: "turned down", onWait: { _, answer in await answer.decline() }),
      Question(testDescription: "no start", startAt: nil),
      Question(testDescription: "the end was read", isOver: true),
      Question(testDescription: "a level that needs none", leavesTor: false, joins: [false]),
    ])
  func asksBeforeTheStart(_ row: Question) async {
    let record = Record()
    let joins = OSAllocatedUnfairLock(initialState: [Bool]())
    let asked = OSAllocatedUnfairLock(initialState: false)
    let box = OSAllocatedUnfairLock<GroupPushRing?>(initialState: nil)
    let answer = GroupCallAnswer(
      ports: GroupCallAnswer.Ports(
        join: { callId, warned, _ in
          joins.withLock { $0.append(warned) }
          return .started(callId: callId)
        },
        isLive: { _ in true }, end: { _, _ in },
        hangUp: { uuid in await box.withLock { $0 }?.systemEvent(.end(uuid)) },
        leavesTor: { row.leavesTor }, isAppActive: { true }, showConfirmNeeded: { _ in },
        nowMs: { 0 }, sleep: { _ in try? await Task.sleep(for: .seconds(3_600)) }))
    let push = ring(
      generic: .init(uuid: Self.uuid, answered: row.answered, warned: row.isWarned),
      call: Self.call(endedAt: row.isOver ? Self.now : nil), startAt: row.startAt,
      stepMs: GroupPushRing.startWaitMs, record: record, answer: answer,
      onWait: { push in
        let isOpen = await answer.observe().first { _ in true }??.asks == true
        asked.withLock { $0 = isOpen }
        await row.onWait(push, answer)
      })
    box.withLock { $0 = push }

    await push.received(delivery)

    await waitUntil { joins.withLock { $0 } == row.joins }
    #expect(joins.withLock { $0 } == row.joins)
    #expect(asked.withLock { $0 } == (row.answered && !row.isWarned && row.leavesTor))
    let shown = await answer.observe().first { _ in true } ?? nil
    #expect(shown == (row.asks ? AnsweredGroupRing(callId: Self.callId, asks: true) : nil))
  }

  @Test("the call of a ring the person declined before it was read never rings")
  func declinedBeforeItWasRead() async {
    let claims = GroupRingClaims()

    await ring(generic: nil, record: Record(), claims: claims, isDeclined: true).received(delivery)

    #expect(claims.isClaimed(Self.callId))
  }

  @MainActor
  @Test("while a push's ring waits for its start, the in-app ring leaves that start to it")
  func inAppRingLeavesTheStart() async {
    let record = Record()
    let claims = GroupRingClaims()
    let (starts, start) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let looks = OSAllocatedUnfairLock(initialState: 0)
    let push = ring(
      record: record, claims: claims,
      onWait: { _ in
        start.yield(
          IncomingGroupCall(
            call: Self.start, memberCount: 3, silenced: false, receivedAt: Self.start.startedAt))
        await waitUntil { looks.withLock { $0 } > 0 }
      })
    let facade = IdleFacade()
    let model = GroupCallRingModel(
      incoming: { starts }, facade: facade, answers: .over(facade), groupName: { _ in "Family" },
      claim: { claims.claim($0) },
      inCall: {
        let isEngaged = await push.isEngaged
        looks.withLock { $0 += 1 }
        return isEngaged
      }, nowMs: { Self.now },
      ringSystem: GroupCallRingSystem(
        report: { _, _ in
          record.add("in-app ring")
          return true
        }, answer: { _ in }, end: { _ in }, events: { AsyncStream { $0.finish() } }))
    let observing = Task { await model.observe() }
    defer { observing.cancel() }

    await push.received(delivery)

    #expect(record.all == ["ring true", "clear"])
    #expect(await push.isEngaged)
    #expect(model.offer == nil)
    await push.systemEvent(.end(Self.uuid))
    #expect(await !push.isEngaged)
  }

  @Test("a join from the chat takes the ring over unended")
  func takenByTheChat() async {
    let record = Record()
    let push = ring(record: record)
    await push.received(delivery)

    #expect(await push.take("other") == nil)
    #expect(await push.take(Self.callId) == Self.uuid)

    #expect(await !push.isEngaged)
    #expect(record.all == ["ring true", "clear"])
    await waitUntil { record.holds.withLock { $0 } == 0 }
    #expect(record.holds.withLock { $0 } == 0)
  }

  @Test("the app lock ends the ring and gives back its circuit")
  func appLockEnds() async {
    let record = Record()
    let push = ring(record: record)
    await push.received(delivery)

    await push.appLocked()

    #expect(record.all == ["ring true", "clear", "end true remoteEnded", "notify missedGroupCall"])
    await waitUntil { record.holds.withLock { $0 } == 0 }
    #expect(record.holds.withLock { $0 } == 0)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a lock while the start is still awaited ends the ring as a missed call")
  func appLockDuringTheWait() async {
    let record = Record()

    await ring(record: record, onWait: { await $0.appLocked() }).received(delivery)

    #expect(record.all == ["end true remoteEnded", "notify missedGroupCall"])
  }

  @Test("an empty room ends the ring as ended by the caller, and its circuit is given back")
  func emptyRoomEnds() async {
    let record = Record()
    let push = ring(peek: GroupCallPeek(count: 0), record: record)

    await push.received(delivery)
    await waitFor(record, "notify missedGroupCall")

    #expect(record.all == ["ring true", "clear", "end true remoteEnded", "notify missedGroupCall"])
    await waitUntil { record.holds.withLock { $0 } == 0 }
    #expect(record.holds.withLock { $0 } == 0)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("with no generic ring on, a group ring changes nothing")
  func noGenericRing() async {
    let record = Record()

    await ring(generic: nil, record: record).received(delivery)

    #expect(record.all.isEmpty)
  }
}
