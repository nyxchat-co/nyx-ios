import Foundation
import NyxFoundation
import NyxNetwork
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `InboxJournalRecorder`, the socket manager's inbound journal on a real SQLCipher database: the
/// admission of a frame, the attempt budget it hands the store, and the mapping of a stored row.
@Suite(.timeLimit(.minutes(1)))
struct InboxJournalRecorderTests {
  let storage: TestDatabase
  let journal: any InboxJournaling

  init() throws {
    storage = try TestDatabase()
    journal = InboxJournalRecorder(
      store: storage.inboxJournal, maxAttempts: AppConstants.WebSocket.inboxMaxHandlerAttempts)
  }

  private func row(_ digest: String = "digest-1", id: String = "m-1") -> InboxRow {
    InboxRow(
      frameDigest: digest, senderDid: "did:peer:2.Sender", messageId: id, payload: "{}",
      state: .pending, receivedAt: 1_000)
  }

  @Test("should admit a frame once and hand the same row to a redelivery")
  func admitsOnce() async throws {
    let first = try await journal.admit(row())
    let again = try await journal.admit(row())

    #expect(first.isNew)
    #expect(first.row.attempts == 1)
    #expect(!again.isNew)
    #expect(again.row.attempts == 2)
  }

  @Test("should keep a DONE row DONE across a redelivery")
  func doneStaysDone() async throws {
    _ = try await journal.admit(row())
    #expect(try await journal.markDone("digest-1") == 1)

    let again = try await journal.admit(row())

    #expect(again.row.state == .done)
    #expect(again.row.payload == nil)
  }

  @Test("should dead-letter a frame on its fifth failed run, as the app's budget says")
  func deadAfterTheBudget() async throws {
    _ = try await journal.admit(row())
    for _ in 1..<AppConstants.WebSocket.inboxMaxHandlerAttempts {
      #expect(try await journal.recordFailure("digest-1")?.state == .pending)
      _ = try await journal.admit(row())
    }

    #expect(try await journal.recordFailure("digest-1")?.state == .dead)
  }

  @Test("should list the PENDING rows oldest first and prune only settled ones")
  func pendingAndPrune() async throws {
    _ = try await journal.admit(row("digest-1", id: "m-1"))
    _ = try await journal.admit(row("digest-2", id: "m-2"))
    _ = try await journal.markDone("digest-1")

    #expect(try await journal.pending().map(\.frameDigest) == ["digest-2"])
    #expect(try await journal.pruneSettled(before: 5_000) == 1)
    #expect(try await journal.pending().count == 1)
  }

  @Test("should refuse to read a state this build does not know")
  func unknownState() async throws {
    try await storage.database.write { db in
      try db.execute(
        sql: """
          INSERT INTO inbox_journal (frame_digest, sender_did, message_id, payload, state, \
          attempts, received_at) VALUES ('d', 's', 'm', NULL, 'SOMETHING', 0, 1)
          """)
    }

    await #expect(throws: (any Error).self) { _ = try await journal.claim("d") }
  }

  @Test("should name the state and the counts of a row and nothing that identifies it")
  func descriptionIsRedacted() {
    let text = "\(row())"

    #expect(text == "InboxRow(state=PENDING, attempts=0, hasPayload=true)")
  }
}
