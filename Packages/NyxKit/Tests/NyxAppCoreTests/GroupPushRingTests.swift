import Foundation
import NyxCall
import NyxCallProtocol
import NyxDomain
import NyxGroupCall
import Testing
import os

@testable import NyxAppCore

/// The ring a VoIP push woke the phone for, once the call lane said it is a group call's: the
/// generic call is rung on as the group call, or ended at once, and Answer joins.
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
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
  }

  private static let start = GroupCall(
    callId: callId, groupId: "g1", starterDid: member,
    secret: GroupCallSecret(bytes: Data(repeating: 7, count: 32)), video: false,
    startedAt: now - 2_000, endedAt: nil, own: false)

  /// `onWait` runs once, at the first look for the start, as a person acting on the call while the
  /// app waits for it.
  private func ring(
    generic: CallController.GenericRing? = .init(uuid: uuid, answered: false),
    call: GroupCall? = start, muted: Bool = false,
    joined: GroupCallEntry = .started(callId: callId),
    peek: GroupCallPeek = GroupCallPeek(count: 2), record: Record,
    onJoin: @escaping @Sendable () async -> Void = {},
    isOver: @escaping @Sendable () -> Bool = { false },
    onWait: (@Sendable (GroupPushRing) async -> Void)? = nil
  ) -> GroupPushRing {
    let clock = OSAllocatedUnfairLock(initialState: Self.now)
    let waited = OSAllocatedUnfairLock(initialState: false)
    let box = OSAllocatedUnfairLock<GroupPushRing?>(initialState: nil)
    let push = GroupPushRing(
      ports: GroupPushRing.Ports(
        takeRing: { generic },
        call: { _ in
          if let onWait, !waited.withLock({ $0 }), let push = box.withLock({ $0 }) {
            waited.withLock { $0 = true }
            await onWait(push)
          }
          return isOver() ? nil : call
        },
        chat: { _ in (muted, 3) },
        rootOf: { $0 == Self.memberLaptop ? Self.member : $0 },
        busy: { false }, claims: GroupRingClaims(),
        ring: { uuid, _ in record.add("ring \(uuid == Self.uuid)") },
        end: { uuid, reason in record.add("end \(uuid == Self.uuid) \(reason)") },
        join: { callId in
          record.add("join \(callId == Self.callId)")
          await onJoin()
          return joined
        },
        askIpWarning: { record.add("warn \($0 == Self.callId)") },
        peek: { _ in peek },
        holdRoute: { _ in record.holds.withLock { $0 += 1 } },
        releaseRoute: { _ in record.holds.withLock { $0 -= 1 } },
        // With no start every reading is past the wait for it, so it is not waited for
        nowMs: {
          clock.withLock { now in
            defer { if call == nil { now += GroupPushRing.startWaitMs } }
            return now
          }
        },
        watchPeriodMs: { 0 }))
    box.withLock { $0 = push }
    return push
  }

  private var delivery: GroupRingDelivery { delivery(from: Self.member) }

  private func delivery(from ringer: String) -> GroupRingDelivery {
    GroupRingDelivery(
      groupId: "g1", callId: Self.callId, from: ringer, to: "did:peer:2.EzUs", ageMs: 1_000)
  }

  private func waitFor(_ record: Record, _ line: String) async {
    for _ in 0..<1_000 where !record.all.contains(line) {
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  @Test("a found start rings on as the group call and Answer joins it")
  func foundRingsAndAnswerJoins() async {
    let record = Record()
    let push = ring(record: record)

    await push.received(delivery)
    await push.systemEvent(.answer(Self.uuid))
    await waitFor(record, "join true")

    #expect(record.all == ["ring true", "end true unanswered", "join true"])
    #expect(record.holds.withLock { $0 } == 0)
  }

  @Test("a ring from a linked device of the starter rings as one from the starter")
  func linkedDeviceRings() async {
    let record = Record()
    let push = ring(record: record)

    await push.received(delivery(from: Self.memberLaptop))

    #expect(record.all == ["ring true"])
    await push.systemEvent(.end(Self.uuid))
  }

  @Test(
    "a refused ring ends the reported call at once as ended by the caller, unrung",
    arguments: [(true, Self.start), (false, nil)] as [(Bool, GroupCall?)])
  func refusedEnds(muted: Bool, call: GroupCall?) async {
    let record = Record()

    await ring(call: call, muted: muted, record: record).received(delivery)

    #expect(record.all == ["end true remoteEnded"])
  }

  @Test("a muted chat is refused before the start is waited for")
  func mutedIsRefusedFirst() async {
    let record = Record()
    let push = ring(
      muted: true, record: record, onWait: { _ in record.add("waited") })

    await push.received(delivery)

    #expect(record.all == ["end true remoteEnded"])
  }

  @Test("a ring answered behind the PIN joins once the start is read, and no ring is left")
  func answeredJoins() async {
    let record = Record()

    await ring(generic: .init(uuid: Self.uuid, answered: true), record: record).received(delivery)

    #expect(record.all == ["end true unanswered", "join true"])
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

    #expect(record.all == (action == "answer" ? ["end true unanswered", "join true"] : []))
  }

  @Test("an Answer whose join needs the IP warning hands it to the app")
  func answerNeedsTheWarning() async {
    let record = Record()
    let push = ring(joined: .needsIpWarning, record: record)

    await push.received(delivery)
    await push.systemEvent(.answer(Self.uuid))
    await waitFor(record, "warn true")

    #expect(record.all == ["ring true", "end true unanswered", "join true", "warn true"])
  }

  @Test("the system's events go on while a join waits, and a call over by then asks for nothing")
  func joinWaitsApart() async {
    let record = Record()
    let over = OSAllocatedUnfairLock(initialState: false)
    let (question, reply) = AsyncStream<Void>.makeStream()
    let push = ring(
      joined: .needsIpWarning, record: record, onJoin: { for await _ in question {} },
      isOver: { over.withLock { $0 } })
    await push.received(delivery)

    await push.systemEvent(.answer(Self.uuid))
    await waitFor(record, "join true")
    over.withLock { $0 = true }
    reply.finish()
    try? await Task.sleep(for: .milliseconds(50))

    #expect(record.all == ["ring true", "end true unanswered", "join true"])
  }

  @Test("the app lock ends the ring and gives back its circuit")
  func appLockEnds() async {
    let record = Record()
    let push = ring(record: record)
    await push.received(delivery)

    await push.appLocked()

    #expect(record.all == ["ring true", "end true remoteEnded"])
    #expect(record.holds.withLock { $0 } == 0)
  }

  @Test("an empty room ends the ring as ended by the caller, and its circuit is given back")
  func emptyRoomEnds() async {
    let record = Record()
    let push = ring(peek: GroupCallPeek(count: 0), record: record)

    await push.received(delivery)
    await waitFor(record, "end true remoteEnded")

    #expect(record.all == ["ring true", "end true remoteEnded"])
    #expect(record.holds.withLock { $0 } == 0)
  }

  @Test("with no generic ring on, a group ring changes nothing")
  func noGenericRing() async {
    let record = Record()

    await ring(generic: nil, record: record).received(delivery)

    #expect(record.all.isEmpty)
  }
}
