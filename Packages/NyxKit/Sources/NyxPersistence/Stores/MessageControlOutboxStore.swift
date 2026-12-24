import GRDB

/// The shared outbox of the control frames about a chat or a message: nyx-android's
/// `MessageControlOutboxDao`, one method per DAO method, with its SQL.
///
/// A row is "recipient R is owed the current state of target T": queuing it again moves `queued_at`
/// on, and the flusher removes a row only if `queued_at` is still what it read
/// (`removeIfUnchanged`), so a change queued while a frame was in flight stays owed. Each write is
/// a transaction of its own, or part of the `GRDBTransactionRunner` transaction the caller runs in.
public struct MessageControlOutboxStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Queues `row`, or moves the queued row with the same key on to its new `queued_at` and payload.
  public func enqueue(_ row: MessageControlOutboxRecord) async throws {
    try await database.write { db in try row.upsert(db) }
  }

  /// When the row with this key was queued, or nil when there is none. A caller that queues the
  /// key again takes the later of now and this plus one, so no two queuings of a key share a
  /// `queued_at` and `removeIfUnchanged(...)` can tell them apart.
  public func queuedAt(
    kind: String, conversationId: String, targetSenderDid: String, targetWireId: String,
    recipientDid: String
  ) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT queued_at FROM message_control_outbox WHERE kind = :kind \
          AND conversation_id = :conversationId AND target_sender_did = :targetSenderDid \
          AND target_wire_id = :targetWireId AND recipient_did = :recipientDid
          """,
        arguments: [
          "kind": kind, "conversationId": conversationId, "targetSenderDid": targetSenderDid,
          "targetWireId": targetWireId, "recipientDid": recipientDid,
        ])
    }
  }

  /// The chat `conversationId` goes on with the DIDs `ours` and `peer` instead of `oldOurs` and
  /// `oldPeer`, and takes over what the chat `fresh` owes. What it owes that only makes sense on the
  /// DIDs it had is dropped; the state of its messages and its timer follows the DIDs.
  public func mend(
    conversationId: String, fresh: String, from old: (ours: String, peer: String),
    to new: (ours: String, peer: String)
  ) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM message_control_outbox WHERE conversation_id = :conversationId \
          AND kind NOT IN ('DELETE', 'EDIT', 'REACTION', 'PIN', 'TIMER')
          """,
        arguments: ["conversationId": conversationId])
      try db.execute(
        sql: """
          UPDATE OR IGNORE message_control_outbox SET recipient_did = :peer, target_sender_did = \
          CASE target_sender_did WHEN :oldOurs THEN :ours WHEN :oldPeer THEN :peer \
          ELSE target_sender_did END WHERE conversation_id = :conversationId
          """,
        arguments: [
          "conversationId": conversationId, "oldOurs": old.ours, "oldPeer": old.peer,
          "ours": new.ours, "peer": new.peer,
        ])
      try db.execute(
        sql: """
          UPDATE OR IGNORE message_control_outbox SET conversation_id = :conversationId \
          WHERE conversation_id = :fresh
          """,
        arguments: ["conversationId": conversationId, "fresh": fresh])
    }
  }

  /// Every queued row, the oldest first.
  public func getAll() async throws -> [MessageControlOutboxRecord] {
    try await database.read { db in
      try MessageControlOutboxRecord.fetchAll(
        db, sql: "SELECT * FROM message_control_outbox ORDER BY queued_at ASC")
    }
  }

  /// Removes the row with this key if it was queued at `queuedAt`.
  ///
  /// - Returns: 1 when it was removed, 0 when it is gone or was queued again since.
  public func removeIfUnchanged(
    kind: String, conversationId: String, targetSenderDid: String, targetWireId: String,
    recipientDid: String, queuedAt: Int64
  ) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM message_control_outbox WHERE kind = :kind \
          AND conversation_id = :conversationId AND target_sender_did = :targetSenderDid \
          AND target_wire_id = :targetWireId AND recipient_did = :recipientDid \
          AND queued_at = :queuedAt
          """,
        arguments: [
          "kind": kind, "conversationId": conversationId, "targetSenderDid": targetSenderDid,
          "targetWireId": targetWireId, "recipientDid": recipientDid, "queuedAt": queuedAt,
        ])
      return db.changesCount
    }
  }

  /// How many rows are queued.
  public func count() async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message_control_outbox") ?? 0
    }
  }
}
