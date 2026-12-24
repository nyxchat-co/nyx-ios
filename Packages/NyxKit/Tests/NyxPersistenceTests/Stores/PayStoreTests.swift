import Foundation
import NyxDomain
import Testing

@testable import NyxPersistence

/// The wallet of the payment tokens, on a real SQLCipher database.
@Suite(.timeLimit(.minutes(1)))
struct PayStoreTests {
  private let store: PayStore
  private let storage: StoreDatabase

  init() throws {
    storage = try StoreDatabase()
    store = storage.pay
  }

  private func tokens(_ count: Int) -> [Data] {
    (0..<count).map { Data([UInt8($0)]) }
  }

  @Test("a request kept before it is sent is the one sent again")
  func pendingKeepsTheFirstRequest() async throws {
    let first = PayStore.Pending(epoch: "2026-12", state: Data([1]), request: Data([2]))
    try await store.savePending(first)
    try await store.savePending(
      PayStore.Pending(epoch: "2026-12", state: Data([9]), request: Data([9])))

    #expect(try await store.pending() == [first])
  }

  @Test("an issued batch is kept, the pending request ends, and the month is known as issued")
  func completeIssue() async throws {
    try await store.savePending(
      PayStore.Pending(epoch: "2026-12", state: Data([1]), request: Data([2])))

    try await store.completeIssue(epoch: "2026-12", tokens: tokens(3))

    #expect(try await store.pending().isEmpty)
    #expect(try await store.epochsWithBatch() == ["2026-12"])
    #expect(try await store.freshCount(epoch: "2026-12") == 3)
  }

  @Test("a spent token is not asked for again and the month stays issued")
  func spending() async throws {
    try await store.completeIssue(epoch: "2026-12", tokens: tokens(2))
    let fresh = try await store.freshTokens(epoch: "2026-12", limit: 1)

    try await store.markSpent(ids: fresh.map(\.id))

    #expect(try await store.freshCount(epoch: "2026-12") == 1)
    #expect(try await store.freshTokens(epoch: "2026-12", limit: 5).map(\.bytes) == [Data([1])])
    try await store.markSpent(
      ids: try await store.freshTokens(epoch: "2026-12", limit: 5).map(\.id))
    #expect(try await store.epochsWithBatch() == ["2026-12"])
    #expect(try await store.hasEverHeldBatch())
  }

  @Test(
    "tokens are asked for by epoch and by how many",
    arguments: [("2026-12", 2, 2), ("2026-12", 9, 3), ("2027-01", 2, 1), ("2027-02", 2, 0)])
  func claims(epoch: String, limit: Int, expected: Int) async throws {
    try await store.completeIssue(epoch: "2026-12", tokens: tokens(3))
    try await store.completeIssue(epoch: "2027-01", tokens: tokens(1))

    #expect(try await store.freshTokens(epoch: epoch, limit: limit).count == expected)
  }

  @Test("a purge forgets months before the one before, and marks before this month")
  func purge() async throws {
    for epoch in ["2026-10", "2026-11", "2026-12"] {
      try await store.completeIssue(epoch: epoch, tokens: tokens(1))
      try await store.recordFunded(
        [PayMark(did: "did:peer:2.a", kind: .in)], epoch: epoch, on: .main)
    }

    try await store.purge(before: "2026-12")

    #expect(try await store.epochsWithBatch() == ["2026-11", "2026-12"])
    #expect(try await store.isFunded(PayMark(did: "did:peer:2.a", kind: .in), epoch: "2026-12"))
    #expect(try await !store.isFunded(PayMark(did: "did:peer:2.a", kind: .in), epoch: "2026-11"))
  }

  @Test("a mark is told apart by its DID, kind and month")
  func marks() async throws {
    try await store.recordFunded(
      [PayMark(did: "did:peer:2.a", kind: .in)], epoch: "2026-12", on: .main)

    #expect(try await store.isFunded(PayMark(did: "did:peer:2.a", kind: .in), epoch: "2026-12"))
    #expect(try await !store.isFunded(PayMark(did: "did:peer:2.a", kind: .ring), epoch: "2026-12"))
    #expect(try await !store.isFunded(PayMark(did: "did:peer:2.b", kind: .in), epoch: "2026-12"))
    #expect(try await !store.isFunded(PayMark(did: "did:peer:2.a", kind: .in), epoch: "2027-01"))
  }

  @Test("a mark keeps the socket it was put on, and one with no known socket is not kept")
  func marksKeepTheirSocket() async throws {
    let onMain = PayMark(did: "did:peer:2.a", kind: .in)
    let onMailbox = PayMark(did: "did:peer:2.b", kind: .in)
    let nowhere = PayMark(did: "did:peer:2.c", kind: .in)
    try await store.recordFunded([onMain], epoch: "2026-12", on: .main)
    try await store.recordFunded([onMailbox], epoch: "2026-12", on: .mailbox("did:peer:2.box"))
    try await store.recordFunded([nowhere], epoch: "2026-12", on: .unknown)

    #expect(
      try await store.fundedMarks(epoch: "2026-12") == [
        PayStore.FundedMark(mark: onMain, socket: .main),
        PayStore.FundedMark(mark: onMailbox, socket: .mailbox("did:peer:2.box")),
      ])
  }

  @Test("a mailbox due time is kept on its row, and a DID with no row has none")
  func renewDueIsKeptOnTheRow() async throws {
    let mailboxes = MailboxStore(database: storage.database)
    try await mailboxes.insert(
      MailboxRecord(did: "did:peer:2.box", wakeKey: Data(repeating: 1, count: 32)))

    #expect(try await mailboxes.renewDueAt(did: "did:peer:2.box") == 0)
    #expect(try await mailboxes.renewDueAt(did: "did:peer:2.none") == nil)

    try await mailboxes.setRenewDue(did: "did:peer:2.box", at: 1_798_000_000_000)

    #expect(try await mailboxes.renewDueAt(did: "did:peer:2.box") == 1_798_000_000_000)
  }

  @Test("redeemed codes come back oldest first, a code once")
  func codes() async throws {
    try await store.addCode("b-code", kind: "code")
    try await store.addCode("a-code", kind: "code")
    try await store.addCode("b-code", kind: "code")

    #expect(try await store.codes().map(\.value) == ["a-code", "b-code"])
  }

  @Test(
    "a slot is a code made for someone else: never a credential, listed by slotCodes, dropped by kind"
  )
  func slotCodes() async throws {
    try await store.addCode("activation", kind: "code")
    try await store.addCode("slot-a", kind: "slot")
    try await store.addCode("member", kind: "family")
    try await store.addCode("slot-b", kind: "slot")

    #expect(try await store.codes().map(\.value) == ["activation", "member"])
    #expect(try await store.slotCodes() == ["slot-a", "slot-b"])

    try await store.dropCode("slot-a", kind: "slot")
    try await store.dropCode("member", kind: "code")

    #expect(try await store.slotCodes() == ["slot-b"])
    #expect(try await store.codes().map(\.value) == ["activation", "member"])
  }
}
