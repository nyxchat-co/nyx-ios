import NyxFoundation
import NyxNetwork
import NyxPersistence

/// The socket manager's inbound journal (`InboxJournaling`) on the database's
/// `InboxJournalStore`: the `InboxJournalDao` calls nyx-android's `WebSocketManager` makes, which
/// the manager reaches through this adapter on the first message that needs it. Every call hands
/// the store the attempt budget, `AppConstants.WebSocket.inboxMaxHandlerAttempts`.
public struct InboxJournalRecorder: InboxJournaling {
  private let store: InboxJournalStore
  private let maxAttempts: Int

  public init(store: InboxJournalStore, maxAttempts: Int) {
    self.store = store
    self.maxAttempts = maxAttempts
  }

  public func admit(_ candidate: InboxRow) async throws -> InboxAdmission {
    let admission = try await store.admit(Self.record(of: candidate), maxAttempts: maxAttempts)
    return InboxAdmission(row: try Self.row(of: admission.row), isNew: admission.isNew)
  }

  /// Whether the frame `digest` is in the journal, in any state: a frame that is has had its key
  /// spent, and is never decrypted again.
  public func isJournaled(_ digest: String) async throws -> Bool {
    try await store.get(digest) != nil
  }

  public func claim(_ digest: String) async throws -> InboxRow? {
    try await store.claim(digest, maxAttempts: maxAttempts).map(Self.row(of:))
  }

  public func pending() async throws -> [InboxRow] {
    try await store.pending().map(Self.row(of:))
  }

  public func markDone(_ digest: String) async throws -> Int {
    try await store.markDone(digest)
  }

  public func recordFailure(_ digest: String) async throws -> InboxRow? {
    try await store.recordFailure(digest, maxAttempts: maxAttempts).map(Self.row(of:))
  }

  public func releaseAttempt(_ digest: String) async throws -> Int {
    try await store.releaseAttempt(digest)
  }

  public func pruneSettled(before cutoffMillis: Int64) async throws -> Int {
    try await store.pruneSettledBefore(cutoffMillis)
  }

  private static func record(of row: InboxRow) -> InboxJournalRecord {
    InboxJournalRecord(
      frameDigest: row.frameDigest, senderDid: row.senderDid, messageId: row.messageId,
      payload: row.payload, state: row.state.rawValue, attempts: row.attempts,
      receivedAt: row.receivedAt)
  }

  /// The row `record` holds. A state this build does not know throws, as Kotlin's `valueOf`
  /// does, so a row is never taken for a state it is not in.
  private static func row(of record: InboxJournalRecord) throws -> InboxRow {
    guard let state = InboxState(rawValue: record.state) else {
      throw RecordMappingError.unknownEnumName(column: "inbox_journal.state")
    }
    return InboxRow(
      frameDigest: record.frameDigest, senderDid: record.senderDid, messageId: record.messageId,
      payload: record.payload, state: state, attempts: record.attempts,
      receivedAt: record.receivedAt)
  }
}
