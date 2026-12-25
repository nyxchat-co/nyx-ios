import Foundation
import NyxCallProtocol
import Testing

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

  private final class Rung: @unchecked Sendable {
    var dids: [String] = []
  }

  private func rung(members: Int, recipients: [String], ageMs: Int64 = 0) async -> [String] {
    let rung = Rung()
    let ringer = GroupStartRinger(
      memberCount: { _ in members }, rootOf: { $0 == Self.ourLaptop ? Self.ours : $0 },
      ring: { _, _, _, to in
        rung.dids.append(to)
        return true
      }, nowMs: { Self.now })
    for recipient in recipients {
      await ringer.started(
        groupId: Self.groupId, callId: Self.callId, ourRoot: Self.ours, recipient: recipient,
        queuedAt: Self.now - ageMs)
    }
    return rung.dids
  }

  @Test(
    "each member's start rings that member once, never our own device, a group over 8 or a start over 45 s"
  )
  func starterRings() async {
    let members = (1...7).map { "did:peer:2.EzMember\($0)" }
    #expect(await rung(members: 8, recipients: members) == members)
    #expect(
      await rung(members: 3, recipients: [members[0], Self.ourLaptop]) == [members[0]])
    #expect(await rung(members: 9, recipients: members) == [])
    #expect(await rung(members: 2, recipients: [members[0]], ageMs: 45_000) == [members[0]])
    #expect(await rung(members: 2, recipients: [members[0]], ageMs: 45_001) == [])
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
      ringAgeMs: ringAgeMs, nowMs: now, answered: answered)
  }

  @Test("a ring rings only for a fresh start from the member that rang; anything else ends at once")
  func verdicts() {
    let cases: [(String, GroupPushRingVerdict.Facts, GroupPushRingVerdict)] = [
      ("found", Self.facts(Self.call()), .ring),
      ("a start of exactly 45 s", Self.facts(Self.call(startedAt: Self.now - 45_000)), .ring),
      ("no start within the wait", Self.facts(nil), .end(.notFound)),
      ("a start from another member", Self.facts(Self.call(from: Self.ours)), .end(.notFound)),
      ("a start of another group", Self.facts(Self.call(), groupId: "group-2"), .end(.notFound)),
      ("a call that ended", Self.facts(Self.call(live: false)), .end(.notFound)),
      ("muted or hidden", Self.facts(Self.call(), silenced: true), .end(.silenced)),
      ("our own call", Self.facts(Self.call(own: true)), .end(.own)),
      ("declined or rung here", Self.facts(Self.call(), handled: true), .end(.handled)),
      ("a ring that waited too long", Self.facts(Self.call(), ringAgeMs: 45_001), .end(.tooOld)),
      ("a start too old", Self.facts(Self.call(startedAt: Self.now - 45_001)), .end(.tooOld)),
      (
        "a start that got too old behind the PIN",
        Self.facts(Self.call(startedAt: Self.now - 45_001), ringAgeMs: 45_001, answered: true),
        .ring
      ),
      ("a group of 9", Self.facts(Self.call(), members: 9), .end(.tooLarge)),
      ("another call on", Self.facts(Self.call(), busy: true), .end(.busy)),
    ]
    for (name, facts, verdict) in cases {
      #expect(GroupPushRingVerdict.of(facts) == verdict, "\(name)")
    }
  }
}
