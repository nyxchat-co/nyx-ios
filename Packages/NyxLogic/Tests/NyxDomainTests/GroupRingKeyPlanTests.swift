import Foundation
import Testing

@testable import NyxDomain

/// The reconcile of our ring key in a group (`docs/protocols/group-calls.md`, "Ring wake"): who is
/// queued the key, and when a new one is made.
@Suite("GroupRingKeyPlan")
struct GroupRingKeyPlanTests {
  struct Row: Sendable, CustomTestStringConvertible {
    let name: String
    let own: Int64?
    let sent: [String: Int64?]
    let recipients: [String]
    let members: Int
    let n: Int64
    let renewed: Bool
    let delete: [String]
    let queue: [String]

    var testDescription: String { name }
  }

  static let old = Data(repeating: 1, count: 32)
  static let new = Data(repeating: 2, count: 32)
  static let now: Int64 = 1_000

  static let rows: [Row] = [
    Row(
      name: "the first reconcile makes a key and queues it to every recipient", own: nil,
      sent: [:], recipients: ["a", "b"], members: 3, n: now, renewed: true, delete: [],
      queue: ["a", "b"]),
    Row(
      name: "a newcomer is queued the same key, nobody else", own: 5,
      sent: ["a": 5, "b": 5], recipients: ["a", "b", "c"], members: 4, n: 5, renewed: false,
      delete: [], queue: ["c"]),
    Row(
      name: "a peer whose sent_n was cleared by its init is queued again", own: 5,
      sent: ["a": 5, "b": nil], recipients: ["a", "b"], members: 3, n: 5, renewed: false,
      delete: [], queue: ["b"]),
    Row(
      name: "a leaver that held the key gives a new key, a higher n and a re-queue to the rest",
      own: 5_000, sent: ["a": 5_000, "b": 5_000, "c": 5_000], recipients: ["a", "b"], members: 3,
      n: 5_001, renewed: true, delete: ["c"], queue: ["a", "b"]),
    Row(
      name: "a leaver that never got the key only loses its row", own: 5,
      sent: ["a": 5, "c": nil], recipients: ["a"], members: 2, n: 5, renewed: false,
      delete: ["c"], queue: []),
    Row(
      name: "a group of nine queues nothing", own: 5, sent: [:],
      recipients: ["a", "b", "c", "d", "e", "f", "g", "h"], members: 9, n: 5, renewed: false,
      delete: [], queue: []),
    Row(
      name: "back to eight, everyone is queued", own: 5, sent: [:],
      recipients: ["a", "b", "c", "d", "e", "f", "g"], members: 8, n: 5, renewed: false,
      delete: [], queue: ["a", "b", "c", "d", "e", "f", "g"]),
  ]

  @Test("a key taken back leaves its n, and the next one is above it")
  func afterAWithdraw() {
    let plan = GroupRingKeyPlan.of(
      own: (key: nil, n: 5_000), sent: ["a": 5_000], recipients: ["a"], members: 2, now: Self.now,
      newKey: { Self.new })
    #expect(plan.renewed)
    #expect(plan.n == 5_001)
    #expect(plan.queue == ["a"])
  }

  @Test(arguments: rows)
  func reconcile(_ row: Row) {
    let plan = GroupRingKeyPlan.of(
      own: row.own.map { (Self.old, $0) }, sent: row.sent, recipients: row.recipients,
      members: row.members, now: Self.now, newKey: { Self.new })
    #expect(plan.n == row.n)
    #expect(plan.renewed == row.renewed)
    #expect(plan.key == (row.renewed ? Self.new : Self.old))
    #expect(plan.delete == row.delete)
    #expect(plan.queue == row.queue)
  }
}
