import Foundation
import NyxCallProtocol
import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// The ring wake of a group call (`docs/protocols/group-calls.md`, "Ring wake"): which members the
/// starter rings, and what a ring that woke this phone comes to.
@Suite("GroupCallRings")
struct GroupCallRingsTests {
  static let groupId = "group-1"
  static let callId = "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c"
  static let ours = "did:peer:2.EzOurGroupDid"
  static let ourLaptop = "did:peer:2.EzOurLaptop"
  static let member = "did:peer:2.EzMemberGroupDid"
  static let now: Int64 = 1_800_000_000_000

  private static let key = Data(repeating: 1, count: 32)

  /// The members rung for a start `ageMs` old, with the seconds each ring lasts.
  private func rung(
    members: Int, recipients: [String], ageMs: Int64 = 0, live: Bool = true, keyed: Bool = true
  ) async -> [String] {
    let rung = OSAllocatedUnfairLock(initialState: [String]())
    let ringer = GroupStartRinger(
      ports: GroupStartRinger.Ports(
        memberCount: { _ in members }, rootOf: { $0 == Self.ourLaptop ? Self.ours : $0 },
        isLive: { _ in live }, ringKey: { _, _ in keyed ? Self.key : nil },
        ring: { ring, ttlS in
          rung.withLock { $0.append("\(ring.member) \(ttlS)") }
          return true
        }, laterCall: { _, _, _ in false }, cancel: { _ in true }, nowMs: { Self.now },
        spreadMs: { 0 }, sleep: { _ in }))
    for recipient in recipients {
      await ringer.started(
        groupId: Self.groupId, callId: Self.callId, ourRoot: Self.ours, recipient: recipient,
        queuedAt: Self.now - ageMs)
    }
    return rung.withLock { $0 }
  }

  @Test(
    "each member's start rings that member once for what is left of the 45 s, never our own device, a member without a key, a group over 8 or an ended call"
  )
  func starterRings() async {
    let members = (1...7).map { "did:peer:2.EzMember\($0)" }
    let one = [members[0]]
    #expect(await rung(members: 8, recipients: members) == members.map { "\($0) 45" })
    #expect(await rung(members: 3, recipients: one + [Self.ourLaptop]) == ["\(one[0]) 45"])
    #expect(await rung(members: 9, recipients: members) == [])
    #expect(await rung(members: 2, recipients: one, ageMs: 13_500) == ["\(one[0]) 31"])
    #expect(await rung(members: 2, recipients: one, ageMs: 44_001) == [])
    #expect(await rung(members: 2, recipients: one, live: false) == [])
    #expect(await rung(members: 2, recipients: one, keyed: false) == [])
  }

  struct Ending: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let atMs: Int64
    var ringTakesMs: Int64 = 0
    /// When another call of the group that is still open reached this phone.
    var otherAtMs: Int64?
    /// How many cancels get no answer.
    var unanswered = 0
    let sent: [String]
  }

  static let endings: [Ending] = {
    let both = ["ring for 44 s a 1", "ring for 42 s b 3"]
    return [
      Ending(testDescription: "ended before the first left", atMs: 500, sent: []),
      Ending(
        testDescription: "ended between the two", atMs: 2_500,
        sent: ["ring for 44 s a 1", "cancel a 2"]),
      Ending(
        testDescription: "ended after both", atMs: 10_000,
        sent: both + ["cancel a 10", "cancel b 12"]),
      Ending(testDescription: "ended when no ring lasts any more", atMs: 45_001, sent: both),
      Ending(
        testDescription: "ended while the first was on its way", atMs: 1_500, ringTakesMs: 2_000,
        sent: ["ring for 44 s a 3", "cancel a 3"]),
      Ending(
        testDescription: "ended, with an older call of the group still open", atMs: 10_000,
        otherAtMs: -60_000, sent: both + ["cancel a 10", "cancel b 12"]),
      Ending(
        testDescription: "ended, and a later call of the group began", atMs: 10_000,
        otherAtMs: 5_000, sent: both),
      Ending(
        testDescription: "ended with no connection for a while", atMs: 10_000, unanswered: 3,
        sent: both + ["cancel a 10", "cancel a 12", "cancel b 12", "cancel a 14", "cancel b 14"]),
      Ending(
        testDescription: "a later call began while the cancel waited for a connection",
        atMs: 10_000, otherAtMs: 11_000, unanswered: 1, sent: both + ["cancel a 10"]),
      Ending(
        testDescription: "no connection until the rings are over", atMs: 41_500, unanswered: 9,
        sent: both + ["cancel a 41", "cancel a 43", "cancel b 43"]),
    ]
  }()

  /// What leaves for two members, with the second of the call each left in.
  @Test(
    "rings leave apart, stop leaving when the call ends, and those that left are cancelled while they last",
    arguments: endings)
  func endedRings(row: Ending) async {
    let clock = TestClock()
    let sent = OSAllocatedUnfairLock(initialState: [String]())
    let unanswered = OSAllocatedUnfairLock(initialState: row.unanswered)
    let waits = OSAllocatedUnfairLock<[Int64]>(initialState: [1_000, 3_000, 0, 2_000])
    let passed: @Sendable () -> Int64 = { clock.now.offset.wholeMilliseconds }
    let sleep: @Sendable (Int64) async -> Void = { try? await clock.sleep(for: .milliseconds($0)) }
    let ringer = GroupStartRinger(
      ports: GroupStartRinger.Ports(
        memberCount: { _ in 3 }, rootOf: { $0 }, isLive: { _ in true },
        ringKey: { _, _ in Self.key },
        ring: { ring, ttlS in
          await sleep(row.ringTakesMs)
          sent.withLock { $0.append("ring for \(ttlS) s \(ring.member) \(passed() / 1_000)") }
          return true
        },
        laterCall: { _, _, sinceMs in
          guard let at = row.otherAtMs, at <= passed() else { return false }
          return Self.now + at >= sinceMs
        },
        cancel: { ring in
          sent.withLock { $0.append("cancel \(ring.member) \(passed() / 1_000)") }
          return unanswered.withLock { left in
            left -= 1
            return left < 0
          }
        },
        nowMs: { Self.now + passed() }, spreadMs: { waits.withLock { $0.removeFirst() } },
        sleep: sleep))
    let run: (Int64) async -> Void = { until in
      let end = TestClock.Instant(offset: .milliseconds(until))
      while let next = clock.deadlines.first, next <= end {
        clock.advance(to: next)
        try? await Task.sleep(for: .milliseconds(30))
      }
      clock.advance(to: end)
    }
    var tasks: [Task<Void, Never>] = []
    for (index, member) in ["a", "b"].enumerated() {
      tasks.append(
        Task {
          await ringer.started(
            groupId: Self.groupId, callId: Self.callId, ourRoot: Self.ours, recipient: member,
            queuedAt: Self.now)
        })
      while clock.sleeperCount <= index { await Task.yield() }
    }

    await run(row.atMs)
    tasks.append(Task { await ringer.ended(Self.callId) })
    try? await Task.sleep(for: .milliseconds(30))
    await run(60_000)
    for task in tasks { await task.value }

    // Two that leave at one moment have no order
    #expect(sent.withLock { $0 }.sorted() == row.sent.sorted())
  }

  private static func call(
    from starter: String = member, own: Bool = false, startedAt: Int64 = now, live: Bool = true
  ) -> GroupCall {
    GroupCall(
      callId: callId, groupId: groupId, starterDid: starter,
      secret: GroupCallSecret(bytes: Data(repeating: 7, count: 32)), video: false,
      startedAt: startedAt, endedAt: live ? nil : now, own: own)
  }

  private static func facts(
    _ call: GroupCall?, groupId: String = groupId, silenced: Bool = false, members: Int = 4,
    handled: Bool = false, busy: Bool = false, ringAgeMs: Int64 = 1_000, answered: Bool = false
  ) -> GroupPushRingVerdict.Facts {
    GroupPushRingVerdict.Facts(
      call: call, starterRoot: call?.starterDid, ringerRoot: member, groupId: groupId,
      silenced: silenced, memberCount: members, handled: handled, busy: busy,
      ringAgeMs: ringAgeMs, answered: answered)
  }

  @Test("a ring rings only for a fresh start from the member that rang; anything else ends at once")
  func verdicts() {
    let cases: [(String, GroupPushRingVerdict.Facts, GroupPushRingVerdict)] = [
      ("found", Self.facts(Self.call()), .ring),
      ("a ring of exactly 45 s", Self.facts(Self.call(), ringAgeMs: 45_000), .ring),
      (
        "a start stored by a clock 5 min slow",
        Self.facts(Self.call(startedAt: Self.now - 300_000)), .ring
      ),
      ("no start within the wait", Self.facts(nil), .end(.notFound)),
      ("a start from another member", Self.facts(Self.call(from: Self.ours)), .end(.notFound)),
      ("a start of another group", Self.facts(Self.call(), groupId: "group-2"), .end(.notFound)),
      ("a call that ended", Self.facts(Self.call(live: false)), .end(.notFound)),
      ("muted or hidden", Self.facts(Self.call(), silenced: true), .end(.silenced)),
      ("our own call", Self.facts(Self.call(own: true)), .end(.own)),
      ("declined or rung here", Self.facts(Self.call(), handled: true), .end(.handled)),
      ("a ring that waited too long", Self.facts(Self.call(), ringAgeMs: 45_001), .end(.tooOld)),
      (
        "a ring that got too old behind the PIN",
        Self.facts(Self.call(), ringAgeMs: 45_001, answered: true), .ring
      ),
      ("a group of 9", Self.facts(Self.call(), members: 9), .end(.tooLarge)),
      ("another call on", Self.facts(Self.call(), busy: true), .end(.busy)),
    ]
    for (name, facts, verdict) in cases {
      #expect(GroupPushRingVerdict.of(facts) == verdict, "\(name)")
    }
  }
}
