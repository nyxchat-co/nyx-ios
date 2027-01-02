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
struct GroupRingsPushTests {
  private static let now: Int64 = 1_800_000_000_000
  private static let member = "did:peer:2.EzMember"
  private static let memberLaptop = "did:peer:2.EzMemberLaptop"
  private static let callId = "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c"
  private static let uuid = UUID()

  private final class Record: Sendable {
    let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    let holds = OSAllocatedUnfairLock(initialState: 0)
    /// The store has the end of every call from now on.
    let isEnded = OSAllocatedUnfairLock(initialState: false)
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
  /// the ring is asked for, `onReport` while the system is asked to ring.
  private func ring(
    generic: CallController.GenericRing? = .init(uuid: uuid, answered: false),
    second: CallController.GenericRing? = nil,
    call: GroupCall = start, startAt: Int64? = 0, muted: Bool = false, busy: Bool = false,
    stepMs: Int64 = 0, lane: @escaping @Sendable (Int64) -> Int? = { _ in 1 },
    peek: GroupCallPeek = GroupCallPeek(count: 2), record: Record,
    outcome: RingOutcome? = nil,
    isLocked: @escaping @Sendable () -> Bool = { false },
    nowMs: @escaping @Sendable () -> Int64 = { 100_000 },
    answer: GroupCallAnswer? = nil, ourDid: String = "did:peer:2.EzUs", held: Bool = false,
    holds: Set<String>? = nil,
    onTake: (@Sendable (GroupRings, String?) async -> Void)? = nil,
    onWait: (@Sendable (GroupRings) async -> Void)? = nil,
    onRing: (@Sendable (GroupRings) async -> Void)? = nil,
    onReport: (@Sendable (GroupRings) async -> Void)? = nil
  ) -> GroupRings {
    // Its own zero: no time of a row is held against it
    let clock = OSAllocatedUnfairLock<Int64>(initialState: 0)
    let waited = OSAllocatedUnfairLock(initialState: false)
    let generics = OSAllocatedUnfairLock(initialState: [generic, second])
    let box = OSAllocatedUnfairLock<GroupRings?>(initialState: nil)
    let rings = GroupRings(
      ports: .fake(
        takeRing: { id, onlyAnswered in
          if let onTake, let rings = box.withLock({ $0 }) { await onTake(rings, id) }
          guard holds?.contains(id ?? "") != false else { return nil }
          let next = generics.withLock { $0.first ?? nil }
          // As the controller: a ring that was not answered is left, and its id is noted read
          if onlyAnswered, let id, next?.answered == false {
            record.read.withLock { $0.append(id) }
            return nil
          }
          return generics.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        },
        ringOutcome: { _ in outcome },
        readRing: { id in record.read.withLock { $0.append(id) } },
        call: { id in
          if let onWait, !waited.withLock({ $0 }), let rings = box.withLock({ $0 }) {
            waited.withLock { $0 = true }
            await onWait(rings)
          }
          guard startAt.map({ $0 <= clock.withLock { $0 } }) == true else { return nil }
          if record.isEnded.withLock({ $0 }) { return Self.call(id, endedAt: Self.now) }
          return id == Self.callId ? call : Self.call(id, endedAt: nil)
        },
        queueSteps: { lane(clock.withLock { $0 }) },
        muted: muted, ourDid: ourDid, held: held,
        rootOf: { $0 == Self.memberLaptop ? Self.member : $0 },
        inGroupCall: { busy },
        isLocked: isLocked,
        report: { _, _ in
          record.add("in-app ring")
          if let onReport, let rings = box.withLock({ $0 }) { await onReport(rings) }
          return true
        },
        show: { uuid, _ in
          record.add("ring \(uuid == Self.uuid)")
          if let onRing, let rings = box.withLock({ $0 }) { await onRing(rings) }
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
        nowMs: nowMs,
        // Only an empty room is peeked in a row: any other would be asked over and over
        watchPeriodMs: { peek.count == 0 ? 0 : 60_000 }))
    box.withLock { $0 = rings }
    return rings
  }

  private var delivery: GroupRingDelivery { delivery(from: Self.member) }

  private func delivery(
    from ringer: String, callId: String = callId, ringID: String = "a0a1a2a3a4a5a6a7"
  ) -> GroupRingDelivery {
    GroupRingDelivery(
      groupId: "g1", callId: callId, from: ringer, to: "did:peer:2.EzUs", ageMs: 1_000,
      ringID: ringID)
  }

  @Test("a found start rings on as the group call, and Answer hands it over unended")
  func foundRingsAndAnswerHandsOver() async {
    let record = Record()
    let push = ring(record: record)

    await push.received(delivery)
    #expect(record.sessionHolds.withLock { $0 } == 1)
    // The watch takes the circuit in a task of its own, which may not have begun yet
    await waitUntil { record.holds.withLock { $0 } == 1 }
    await push.systemEvent(.answer(Self.uuid))

    #expect(record.all == ["ring true", "clear", "answered true"])
    await waitUntil { record.holds.withLock { $0 } == 0 }
    #expect(record.holds.withLock { $0 } == 0)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a group this device may not write in yet neither rings nor leaves a notice")
  func heldGroupStaysQuiet() async {
    let record = Record()
    let push = ring(record: record, held: true)

    await push.received(delivery)
    await push.started(
      IncomingGroupCall(
        call: Self.start, memberCount: 3, silenced: false, receivedAt: Self.start.startedAt))

    #expect(record.all == ["end true remoteEnded"])
    #expect(await !push.isEngaged)
  }

  @Test("a ring declined while the system shows it as the group call leaves nothing behind")
  func declinedAsItIsShown() async throws {
    let record = Record()
    let push = ring(
      record: record, onRing: { await $0.systemEvent(.end(Self.uuid, .unattributed)) })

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
        record.add("taking \(await push.taking.contains(Self.callId))")
      })

    await push.received(delivery)

    #expect(record.all.prefix(2) == ["taking true", "ring true"])
    await push.systemEvent(.end(Self.uuid, .unattributed))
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
        await $0.systemEvent(.end(Self.uuid, .unattributed))
        await $0.received(other)
      })

    await push.received(delivery)

    #expect(record.all == ["ring false", "clear"])
    await push.appLocked()
    #expect(record.all.suffix(2) == ["end false remoteEnded", "notify missedGroupCall"])
    // A decline's word holds the session until it has left
    await waitUntil { record.sessionHolds.withLock { $0 } == 0 }
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test(
    "a decline or a lock ends the wait at once, and only a declined call never rings again",
    arguments: [true, false])
  func waitIsOver(declined: Bool) async {
    let record = Record()
    let push = ring(
      startAt: nil, record: record,
      onWait: { push in
        if declined {
          await push.systemEvent(.end(Self.uuid, .unattributed))
        } else {
          await push.appLocked()
        }
        record.add("engaged \(await push.isEngaged)")
      })

    await push.received(delivery)

    #expect(record.all == (declined ? [] : ["end true remoteEnded"]) + ["engaged false"])
    #expect(await push.handled.contains(Self.callId) == declined)
    // A decline's word holds the session until it has left
    await waitUntil { record.sessionHolds.withLock { $0 } == 0 }
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a ring from a linked device of the starter rings as one from the starter")
  func linkedDeviceRings() async {
    let record = Record()
    let push = ring(record: record)

    await push.received(delivery(from: Self.memberLaptop))

    #expect(record.all == ["ring true", "clear"])
    await push.systemEvent(.end(Self.uuid, .unattributed))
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
      startAt: refusal.startAt, muted: refusal.muted, stepMs: GroupRings.startWaitMs,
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
      busy: true, record: declined, onWait: { await $0.systemEvent(.end(Self.uuid, .unattributed)) }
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
    let push = ring(
      muted: why == .muted, record: record,
      ourDid: why == .notOurs ? "did:peer:2.EzOther" : "did:peer:2.EzUs")
    if why == .claimed { await push.claim(Self.callId) }

    await push.received(delivery)

    #expect(record.all.isEmpty)
    #expect(record.read.withLock { $0 } == ["a0a1a2a3a4a5a6a7"])
    #expect(await push.handled.contains(Self.callId) == (why == .claimed))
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
        while await push.takeQueue.isEmpty, !record.read.withLock({ $0.contains(newerID) }) {
          await Task.yield()
        }
      })

    await push.received(older)
    await second.withLock { $0 }?.value

    #expect(record.all == ["ring true", "clear"])
    #expect(record.read.withLock { $0 }.isEmpty)
    await push.systemEvent(.end(Self.uuid, .unattributed))
  }

  @Test("a declined ring read while another waits for its start still claims its call")
  func declinedBesideARing() async {
    let other = delivery(from: Self.member, callId: "other", ringID: "b0b1b2b3b4b5b6b7")
    let declined = RingOutcome(outcome: .declined, answered: false)
    let push = ring(record: Record(), outcome: declined, onWait: { await $0.received(other) })

    await push.received(delivery)

    #expect(await push.handled.contains("other"))
    await push.systemEvent(.end(Self.uuid, .unattributed))
  }

  @Test("an answered push ring ends the watch of a declined ring")
  func answeredPushRingEndsADeclinedWatch() async {
    let record = Record()
    let rings = ring(generic: .init(uuid: Self.uuid, answered: true), record: record)
    await rings.started(
      IncomingGroupCall(
        call: Self.call("other", endedAt: nil), memberCount: 3, silenced: false,
        receivedAt: 100_000))
    await rings.dismiss("other")
    #expect(record.sessionHolds.withLock { $0 } == 1)

    await rings.received(delivery)

    await waitUntil { record.holds.withLock { $0 } == 0 }
    #expect(record.sessionHolds.withLock { $0 } == 0)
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
        await push.systemEvent(
          action == "answer" ? .answer(Self.uuid) : .end(Self.uuid, .unattributed))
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
    var onWait: @Sendable (GroupRings, GroupCallAnswer) async -> Void = { _, _ in }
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
    let box = OSAllocatedUnfairLock<GroupRings?>(initialState: nil)
    let answer = GroupCallAnswer(
      ports: GroupCallAnswer.Ports(
        join: { callId, warned, _ in
          joins.withLock { $0.append(warned) }
          return .started(callId: callId)
        },
        isLive: { _ in true }, isLocked: { false }, end: { _, _ in },
        hangUp: { uuid in await box.withLock { $0 }?.systemEvent(.end(uuid, .system)) },
        leavesTor: { row.leavesTor }, isAppActive: { true }, showConfirmNeeded: { _ in },
        nowMs: { 0 }, sleep: { _ in try? await Task.sleep(for: .seconds(3_600)) }))
    let push = ring(
      generic: .init(uuid: Self.uuid, answered: row.answered, warned: row.isWarned),
      call: Self.call(endedAt: row.isOver ? Self.now : nil), startAt: row.startAt,
      stepMs: GroupRings.startWaitMs, record: record, answer: answer,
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

  @Test(
    "a ring over before its gcall-ring was read never rings its call, unless it was answered",
    arguments: [
      RingOutcome(outcome: .declined, answered: false),
      RingOutcome(outcome: .declined, answered: true),
      RingOutcome(outcome: .missed, answered: false),
      RingOutcome(outcome: .missed, answered: true),
    ])
  func overBeforeItWasRead(outcome: RingOutcome) async {
    let record = Record()
    let push = ring(generic: nil, record: record, outcome: outcome)

    await push.received(delivery)
    await push.started(recordedStart)

    let declined = outcome.outcome == .declined
    let rings = !declined && outcome.answered
    let left: [String] = rings ? ["in-app ring", "clear"] : declined ? [] : ["notify chat"]
    #expect(record.all == left)
    let offer = await push.currentOffer
    #expect((offer != nil) == rings)
    await push.dismiss(Self.callId)
  }

  /// What the call had before the push that comes now: a ring from its start or from another push,
  /// or one that was over before it was read.
  enum Before: CaseIterable { case itsStart, aPush, aRingGoneUnread }
  /// What the person did about it.
  enum Since: CaseIterable { case answeredThisOne, nothing, turnedItDown, joined }

  struct SecondPush: Sendable {
    let before: Before
    let since: Since
  }

  @Test(
    "an answered push joins a call that only rang here, none one that was turned down or joined",
    arguments: [
      SecondPush(before: .itsStart, since: .answeredThisOne),
      SecondPush(before: .itsStart, since: .nothing),
      SecondPush(before: .itsStart, since: .turnedItDown),
      SecondPush(before: .itsStart, since: .joined),
      SecondPush(before: .aPush, since: .answeredThisOne),
      SecondPush(before: .aPush, since: .nothing),
      SecondPush(before: .aPush, since: .turnedItDown),
      SecondPush(before: .aPush, since: .joined),
      SecondPush(before: .aRingGoneUnread, since: .answeredThisOne),
      SecondPush(before: .aRingGoneUnread, since: .nothing),
    ])
  func secondPush(row: SecondPush) async {
    let record = Record()
    let earlier = UUID()
    let second = "c0c1c2c3c4c5c6c7"
    let this = CallController.GenericRing(uuid: Self.uuid, answered: row.since != .nothing)
    let push =
      switch row.before {
      case .itsStart: ring(generic: this, record: record)
      case .aPush:
        ring(generic: .init(uuid: earlier, answered: false), second: this, record: record)
      case .aRingGoneUnread:
        ring(
          generic: nil, second: this, record: record,
          outcome: .init(outcome: .missed, answered: false))
      }
    if row.before == .itsStart {
      await push.started(recordedStart)
    } else {
      await push.received(delivery)
    }
    switch row.since {
    // The controller says so as the Answer is taken
    case .answeredThisOne: await push.missRinging()
    case .nothing: break
    case .turnedItDown:
      if row.before == .itsStart {
        await push.dismiss(Self.callId)
      } else {
        await push.systemEvent(.end(earlier, .unattributed))
      }
    case .joined:
      _ = await push.take(Self.callId)
      await push.joined(Self.callId)
    }

    await push.received(delivery(from: Self.member, ringID: second))

    let joins = row.since == .answeredThisOne
    #expect(record.all.contains("answered true") == joins)
    // A call that never rang here rings from a new push, answered or not
    let isNew = row.before == .aRingGoneUnread
    let left: [String] = joins || isNew ? [] : [second]
    #expect(record.read.withLock { $0 } == left)
    if isNew { #expect(record.all.contains("ring true")) }
    await push.appLocked()
  }

  /// The ring that sounds as a one-to-one ring is answered.
  enum Sounding: CaseIterable { case fromItsStart, waitingForItsStart, fromAPush }

  @Test(
    "an answered one-to-one ring ends the group ring that sounds, as one missed call for good",
    arguments: Sounding.allCases)
  func missedForAnAnswer(sounding: Sounding) async {
    let record = Record()
    let start = recordedStart
    let push =
      sounding == .waitingForItsStart
      ? ring(startAt: nil, record: record, onWait: { await $0.missRinging() })
      : ring(record: record)

    switch sounding {
    case .fromItsStart: await push.started(start)
    case .waitingForItsStart, .fromAPush: await push.received(delivery)
    }
    if sounding != .waitingForItsStart { await push.missRinging() }
    await push.started(start)

    let rung =
      switch sounding {
      case .fromItsStart: ["in-app ring", "clear", "end false unanswered"]
      case .waitingForItsStart: ["end true unanswered"]
      case .fromAPush: ["ring true", "clear", "end true unanswered"]
      }
    let expected = rung + ["notify missedGroupCall"]
    #expect(record.all == expected)
    #expect(await !push.isEngaged)
    #expect(await push.currentOffer == nil)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("an answered one-to-one ring leaves a group ring that was answered already")
  func answeredRingGoesOn() async {
    let record = Record()
    let push = ring(
      record: record,
      onWait: {
        await $0.systemEvent(.answer(Self.uuid))
        await $0.missRinging()
      })

    await push.received(delivery)

    #expect(record.all == ["answered true", "ring true", "clear"])
  }

  private var recordedStart: IncomingGroupCall {
    IncomingGroupCall(
      call: Self.start, memberCount: 3, silenced: false, receivedAt: Self.start.startedAt,
      notice: .chat)
  }

  @Test("while a push's ring waits for its start, that start rings nothing of its own")
  func startLeftToThePush() async {
    let record = Record()
    let start = recordedStart
    let push = ring(record: record, onWait: { await $0.started(start) })

    await push.received(delivery)

    #expect(record.all == ["ring true", "clear"])
    #expect(await push.currentOffer == nil)
    await push.systemEvent(.end(Self.uuid, .unattributed))
    #expect(await !push.isEngaged)
  }

  @Test("a join from the chat takes the ring over unended")
  func takenByTheChat() async {
    let record = Record()
    let push = ring(record: record)
    await push.received(delivery)
    await waitUntil { record.holds.withLock { $0 } == 1 }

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
    await waitUntil { record.holds.withLock { $0 } == 1 }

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

  @Test("a reset of the system's calls takes the ring down and ends nothing there")
  func systemReset() async {
    let record = Record()
    let push = ring(record: record)
    await push.received(delivery)
    await waitUntil { record.holds.withLock { $0 } == 1 }

    await push.systemEvent(.reset)

    #expect(record.all == ["ring true", "clear", "notify missedGroupCall"])
    await waitUntil { record.holds.withLock { $0 } == 0 }
    #expect(record.holds.withLock { $0 } == 0)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a reset while the start is still awaited leaves a missed call, and ends nothing there")
  func systemResetDuringTheWait() async {
    let record = Record()

    await ring(record: record, onWait: { await $0.systemEvent(.reset) }).received(delivery)

    #expect(record.all == ["notify missedGroupCall"])
  }

  @Test("a reset after an Answer tells the person the call cannot start")
  func systemResetAfterTheAnswer() async {
    let record = Record()

    await ring(
      generic: .init(uuid: Self.uuid, answered: true), record: record,
      onWait: { await $0.systemEvent(.reset) }
    ).received(delivery)

    #expect(record.all == ["failed unavailable"])
  }

  @Test("a ring the system takes after a reset is ended")
  func systemResetDuringTheReport() async {
    let record = Record()
    let push = ring(record: record, onReport: { await $0.systemEvent(.reset) })

    await push.started(recordedStart)

    #expect(
      record.all == ["in-app ring", "notify missedGroupCall", "end false unanswered", "clear"])
  }

  @Test("an empty room ends the ring as ended by the caller, and its circuit is given back")
  func emptyRoomEnds() async {
    let record = Record()
    let push = ring(peek: GroupCallPeek(count: 0), record: record)

    await push.received(delivery)
    await waitUntil { record.all.contains("notify missedGroupCall") }

    #expect(record.all == ["ring true", "clear", "end true remoteEnded", "notify missedGroupCall"])
    await waitUntil { record.holds.withLock { $0 } == 0 }
    #expect(record.holds.withLock { $0 } == 0)
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a push's ring takes the place of the ring of an earlier start, which is missed")
  func replacesTheRingOfAStart() async {
    let record = Record()
    let push = ring(record: record)
    let earlier = IncomingGroupCall(
      call: Self.call("earlier", endedAt: nil), memberCount: 3, silenced: false,
      receivedAt: 100_000, notice: .chat)
    await push.started(earlier)

    await push.received(delivery)

    #expect(await push.currentOffer == nil)
    #expect(
      record.all == [
        "in-app ring", "clear", "end false unanswered", "notify missedGroupCall", "ring true",
        "clear",
      ])
    await push.systemEvent(.end(Self.uuid, .unattributed))
  }

  @Test(
    "the end of the call takes a push's ring down as a missed call, told or read",
    arguments: [true, false])
  func callEndedWhileRinging(isTold: Bool) async {
    let record = Record()
    let push = ring(record: record)
    await push.received(delivery)

    if isTold {
      await push.callEnded(Self.callId)
    } else {
      record.isEnded.withLock { $0 = true }
      await waitUntil { record.all.contains("notify missedGroupCall") }
    }

    #expect(record.all == ["ring true", "clear", "end true remoteEnded", "notify missedGroupCall"])
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("a push's ring read under a lock is not put up, and leaves a missed call")
  func readUnderALock() async {
    let record = Record()
    let push = ring(record: record, isLocked: { true })

    await push.received(delivery)

    #expect(record.all == ["end true remoteEnded", "notify missedGroupCall"])
    #expect(record.sessionHolds.withLock { $0 } == 0)
  }

  @Test("an answer given at the PIN pad is handed over once the app is open, and no sooner")
  func answeredAtThePinPad() async {
    let record = Record()
    let asked = OSAllocatedUnfairLock(initialState: 0)
    // The queue is idle and each look is 10 s on: a start that is there is not given up for that
    let push = ring(
      generic: .init(uuid: Self.uuid, answered: true), stepMs: GroupRings.startWaitMs,
      record: record,
      isLocked: {
        asked.withLock {
          $0 += 1
          return $0 <= 2
        }
      })

    await push.received(delivery)

    #expect(asked.withLock { $0 } > 2)
    #expect(record.all == ["answered true", "ring true", "clear"])
  }

  @Test("a call that ended meanwhile is told at the PIN pad, with no wait for the PIN")
  func endedAtThePinPad() async {
    let record = Record()
    record.isEnded.withLock { $0 = true }
    let push = ring(
      generic: .init(uuid: Self.uuid, answered: true), stepMs: GroupRings.startWaitMs,
      record: record, isLocked: { true })

    await push.received(delivery)

    #expect(record.all.contains("end true remoteEnded"))
  }

  private var earlierStart: IncomingGroupCall {
    IncomingGroupCall(
      call: Self.call("earlier", endedAt: nil), memberCount: 3, silenced: false,
      receivedAt: 100_000, notice: .chat)
  }

  @Test("an answered push ring ends the in-app ring of an earlier start before it is handed over")
  func answeredOverTheRingOfAStart() async {
    let record = Record()
    let push = ring(generic: .init(uuid: Self.uuid, answered: true), record: record)
    await push.started(earlierStart)

    await push.received(delivery)

    #expect(await push.currentOffer == nil)
    #expect(
      record.all == [
        "in-app ring", "clear", "end false unanswered", "notify missedGroupCall", "answered true",
        "ring true", "clear",
      ])
  }

  @Test("a start read while its gcall-ring still looks for a generic ring is not busy with it")
  func startBesideItsRing() async {
    let record = Record()
    let start = recordedStart
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let looking = OSAllocatedUnfairLock(initialState: false)
    let asked = OSAllocatedUnfairLock(initialState: false)
    let push = ring(
      generic: nil, record: record,
      nowMs: {
        asked.withLock { $0 = true }
        return 100_000
      },
      onTake: { _, _ in
        looking.withLock { $0 = true }
        for await _ in gate { break }
      })
    let receiving = Task { [delivery] in await push.received(delivery) }
    await waitUntil { looking.withLock { $0 } }
    let starting = Task { await push.started(start) }
    await waitUntil { asked.withLock { $0 } }
    // Behind the start on the actor, so it has got as far as it gets before the answer
    _ = await push.isEngaged

    open.finish()
    await receiving.value
    await starting.value

    #expect(record.all == ["in-app ring", "clear"])
    await push.dismiss(Self.callId)
  }

  @Test("with no generic ring on, a group ring changes nothing")
  func noGenericRing() async {
    let record = Record()

    await ring(generic: nil, record: record).received(delivery)

    #expect(record.all.isEmpty)
  }
}
