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

  /// The `removal` of the queued `devices` row of `recipientDid`, or nil when there is none.
  public func removalOf(conversationId: String, recipientDid: String) async throws -> Int? {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT removal FROM message_control_outbox WHERE kind = 'DEVICES' \
          AND conversation_id = :conversationId AND recipient_did = :recipientDid
          """, arguments: ["conversationId": conversationId, "recipientDid": recipientDid])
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
