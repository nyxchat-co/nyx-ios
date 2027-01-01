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
  static let hour: Int64 = 60 * 60 * 1_000
  static let now = 5 * hour + 123

  static let rows: [Row] = [
    Row(
      name: "the first reconcile makes a key and queues it to every recipient", own: nil,
      sent: [:], recipients: ["a", "b"], members: 3, n: 29 * hour + 1, renewed: true, delete: [],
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
      n: 5 * hour, renewed: true, delete: ["c"], queue: ["a", "b"]),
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

  /// The `n` of the key before, if any, and of the one made now.
  static let numbers: [(Int64?, Int64)] = [
    // The first one here, above a raised number of before a restore
    (nil, 29 * hour + 1),
    // The hour, not the millisecond the clock is at
    (5_000, 5 * hour),
    // A second key within the hour, and one after an `n` that still had its milliseconds
    (5 * hour, 5 * hour + 1), (5 * hour + 7, 5 * hour + 8), (9 * hour, 9 * hour + 1),
  ]

  @Test(
    "the n of a new key is the hour and above the one before, the first a day on",
    arguments: numbers)
  func newNumber(previous: Int64?, n: Int64) {
    let plan = GroupRingKeyPlan.of(
      own: previous.map { (key: nil, n: $0) }, sent: ["a": previous], recipients: ["a"],
      members: 2, now: Self.now, newKey: { Self.new })
    #expect(plan.renewed)
    #expect(plan.n == n)
    #expect(plan.queue == ["a"])
  }

  @Test("a raise keeps the key, goes a day past the hour and owes everyone again")
  func raised() {
    let plan = GroupRingKeyPlan.of(
      own: (key: Self.old, n: Self.hour), sent: ["a": Self.hour], recipients: ["a"], members: 2,
      now: Self.now, raise: true, newKey: { Self.new })
    #expect(!plan.renewed)
    #expect(plan.key == Self.old)
    #expect(plan.n == 29 * Self.hour)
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
