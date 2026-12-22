import GRDB
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// `InboxJournalStore` on a real SQLCipher database: the journal behind the inbound pipeline.
/// nyx-android's `InboxJournalDao`, one case per rule it states: a frame is admitted `PENDING` in
/// one transaction, each run of the handlers is counted when it is claimed, the fifth run's
/// failure dead-letters it, a settled row never moves again, and the prune keeps `PENDING` rows.
@Suite(.timeLimit(.minutes(1)))
struct InboxJournalStoreTests {
  private static let maxAttempts = AppConstants.WebSocket.inboxMaxHandlerAttempts

  private let storage: StoreDatabase
  private let journal: InboxJournalStore

  init() throws {
    storage = try StoreDatabase()
    journal = storage.inboxJournal
  }

  private func candidate(
    _ digest: String = "digest-1", sender: String = "did:peer:2.Sender", id: String = "m-1",
    receivedAt: Int64 = 1_000
  ) -> InboxJournalRecord {
    InboxJournalRecord(
      frameDigest: digest, senderDid: sender, messageId: id, payload: "{\"id\":\"\(id)\"}",
      state: InboxJournalState.pending.rawValue, receivedAt: receivedAt)
  }

  // MARK: - admit

  @Test("a new frame is written PENDING with its first run counted")
  func admitsANewFrame() async throws {
    let admission = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)

    #expect(admission.isNew)
    #expect(admission.row.state == InboxJournalState.pending.rawValue)
    #expect(admission.row.attempts == 1)
    #expect(try await journal.get("digest-1")?.payload != nil)
  }

  @Test("a frame admitted again is the same row, and a PENDING one counts another run")
  func admitsAgain() async throws {
    _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)

    let again = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)

    #expect(!again.isNew)
    #expect(again.row.attempts == 2)
    #expect(try await journal.count() == 1)
  }

  @Test("the same sender and message id under another digest lands on the first row")
  func sameSenderAndIdOtherDigest() async throws {
    _ = try await journal.admit(candidate("digest-1"), maxAttempts: Self.maxAttempts)

    let repacked = try await journal.admit(candidate("digest-2"), maxAttempts: Self.maxAttempts)

    #expect(!repacked.isNew)
    #expect(repacked.row.frameDigest == "digest-1")
    #expect(try await journal.count() == 1)
  }

  @Test("another sender's frame with the same message id is its own row")
  func sameIdOtherSender() async throws {
    _ = try await journal.admit(candidate("digest-1"), maxAttempts: Self.maxAttempts)

    let other = try await journal.admit(
      candidate("digest-2", sender: "did:peer:2.Other"), maxAttempts: Self.maxAttempts)

    #expect(other.isNew)
    #expect(try await journal.count() == 2)
  }

  @Test("a DONE row keeps its state and counts no run")
  func doneRowIsNotClaimed() async throws {
    _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)
    _ = try await journal.markDone("digest-1")

    let again = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)

    #expect(!again.isNew)
    #expect(again.row.state == InboxJournalState.done.rawValue)
    #expect(again.row.attempts == 1)
  }

  @Test("a candidate that is not PENDING is refused")
  func refusesANonPendingCandidate() async throws {
    var done = candidate()
    done.state = InboxJournalState.done.rawValue

    await #expect(throws: InboxJournalError.candidateNotPending) {
      _ = try await journal.admit(done, maxAttempts: Self.maxAttempts)
    }
  }

  // MARK: - Settling

  @Test("DONE drops the payload, and a settled row never moves again")
  func doneIsFinal() async throws {
    _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)

    #expect(try await journal.markDone("digest-1") == 1)
    #expect(try await journal.get("digest-1")?.payload == nil)
    // Late calls change nothing
    #expect(try await journal.markDone("digest-1") == 0)
    #expect(try await journal.markDead("digest-1") == 0)
    #expect(try await journal.get("digest-1")?.state == InboxJournalState.done.rawValue)
  }

  @Test("DEAD is final too, and cannot be revived by DONE")
  func deadIsFinal() async throws {
    _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)

    #expect(try await journal.markDead("digest-1") == 1)
    #expect(try await journal.markDone("digest-1") == 0)
    #expect(try await journal.get("digest-1")?.state == InboxJournalState.dead.rawValue)
  }

  // MARK: - The attempt budget

  @Test("a row is dead-lettered by the failure of its last run, and not before")
  func deadAfterTheLastRunFails() async throws {
    _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)

    // Runs 1 to 4 fail and leave the row PENDING; each next run is a delivery's admit
    for run in 1..<Self.maxAttempts {
      let failed = try #require(
        try await journal.recordFailure("digest-1", maxAttempts: Self.maxAttempts))
      #expect(failed.state == InboxJournalState.pending.rawValue, "run \(run)")
      #expect(failed.attempts == run)
      _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)
    }

    // The fifth run fails: given up
    let last = try #require(
      try await journal.recordFailure("digest-1", maxAttempts: Self.maxAttempts))
    #expect(last.state == InboxJournalState.dead.rawValue)
    #expect(last.attempts == Self.maxAttempts)
    #expect(last.payload == nil)
  }

  @Test("a row whose runs are all spent goes DEAD at the next claim without running again")
  func spentRowIsDeadAtTheNextClaim() async throws {
    // A process that died inside the handlers five times: each run was counted before it started
    _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)
    for _ in 1..<Self.maxAttempts { _ = try await journal.claim("digest-1", maxAttempts: 5) }

    let claimed = try #require(try await journal.claim("digest-1", maxAttempts: Self.maxAttempts))

    #expect(claimed.state == InboxJournalState.dead.rawValue)
  }

  @Test("releasing an attempt gives a run back, and never goes below zero")
  func releaseAttempt() async throws {
    _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)

    #expect(try await journal.releaseAttempt("digest-1") == 1)
    #expect(try await journal.get("digest-1")?.attempts == 0)
    #expect(try await journal.releaseAttempt("digest-1") == 0)
  }

  @Test("releasing the attempt of a settled row changes nothing")
  func releaseOfASettledRow() async throws {
    _ = try await journal.admit(candidate(), maxAttempts: Self.maxAttempts)
    _ = try await journal.markDone("digest-1")

    #expect(try await journal.releaseAttempt("digest-1") == 0)
    #expect(try await journal.get("digest-1")?.attempts == 1)
  }

  // MARK: - pending and prune

  @Test("pending lists the PENDING rows in the order they were taken in")
  func pendingInOrder() async throws {
    for index in 1...3 {
      _ = try await journal.admit(
        candidate("digest-\(index)", id: "m-\(index)"), maxAttempts: Self.maxAttempts)
    }
    _ = try await journal.markDone("digest-2")

    #expect(try await journal.pending().map(\.frameDigest) == ["digest-1", "digest-3"])
  }

  @Test("the prune deletes DONE and DEAD rows strictly before the cutoff and never a PENDING one")
  func pruneKeepsPending() async throws {
    for (digest, at) in [("old-done", 100), ("old-dead", 100), ("old-pending", 100), ("edge", 200)]
      as [(String, Int64)]
    {
      _ = try await journal.admit(
        candidate(digest, id: digest, receivedAt: at), maxAttempts: Self.maxAttempts)
    }
    _ = try await journal.markDone("old-done")
    _ = try await journal.markDead("old-dead")
    _ = try await journal.markDone("edge")

    let pruned = try await journal.pruneSettledBefore(200)

    #expect(pruned == 2)
    #expect(try await journal.get("old-pending") != nil)
    #expect(try await journal.get("edge") != nil)
  }
}
