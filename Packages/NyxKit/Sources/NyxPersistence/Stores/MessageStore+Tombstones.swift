import Foundation
import GRDB
import NyxFoundation

/// Tombstones of deleted messages, and the operations parked for a message that has not arrived.
extension MessageStore {
  /// The rows of `conversationId` that quote the message with the wire id `wireId`; the caller
  /// checks the quoted sender.
  public func getQuotingRows(conversationId: String, wireId: String) async throws
    -> [MessageRecord]
  {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE conversation_id = :conversationId \
          AND reply_to_message_id = :wireId
          """,
        arguments: ["conversationId": conversationId, "wireId": wireId])
    }
  }

  /// The rows of `conversationId` that carry a quote; the caller reads whom each one names.
  public func getQuotingRowsOf(conversationId: String) async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE conversation_id = :conversationId \
          AND reply_quote IS NOT NULL
          """,
        arguments: ["conversationId": conversationId])
    }
  }

  /// Sets the stored quote of `messageId`, the `reply_to` JSON, or clears it.
  @discardableResult
  public func updateReplyQuote(messageId: String, quote: String?) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE messages SET reply_quote = :quote WHERE id = :messageId",
        arguments: ["messageId": messageId, "quote": quote])
      return db.changesCount
    }
  }

  /// Whether a message from `senderDid` with the wire id `wireId` was deleted or expired here and
  /// its tombstone still gates at `now`: one past its `purge_at` no longer does.
  public func isTombstoned(senderDid: String, wireId: String, now: Int64) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS (SELECT 1 FROM message_tombstones WHERE sender_did = :senderDid \
          AND message_id = :wireId AND (purge_at IS NULL OR purge_at > :now))
          """,
        arguments: ["senderDid": senderDid, "wireId": wireId, "now": now]) ?? false
    }
  }

  /// Files the tombstones of `conversationId` written under `from` under `to`, so a message the
  /// user deleted or let expire stays stopped when its resend comes from the new DID of a whistle's
  /// organisation. A tombstone `to` already holds for the same id is kept and the old one stays.
  /// Returns how many moved.
  @discardableResult
  public func reassignTombstoneSender(conversationId: String, from: String, to: String)
    async throws -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE OR IGNORE message_tombstones SET sender_did = :to \
          WHERE conversation_id = :conversationId AND sender_did = :from
          """,
        arguments: ["conversationId": conversationId, "from": from, "to": to])
      return db.changesCount
    }
  }

  /// Writes a tombstone; one that exists is left as it is.
  public func insertTombstone(_ row: MessageTombstoneRecord) async throws {
    try await database.write { db in try row.insert(db, onConflict: .ignore) }
  }

  /// Removes the tombstones whose `purge_at` is before `now`; returns how many.
  @discardableResult
  public func pruneTombstones(now: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM message_tombstones WHERE purge_at IS NOT NULL AND purge_at < :now",
        arguments: ["now": now])
      return db.changesCount
    }
  }

  /// Removes the parked control ops that arrived before `before`; returns how many.
  @discardableResult
  public func prunePendingOps(before: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM message_pending_ops WHERE received_at < :before",
        arguments: ["before": before])
      return db.changesCount
    }
  }

  /// The stored messages an op is still parked for: those that were filed and not received.
  public func getMessagesWithPendingOps() async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE EXISTS (SELECT 1 FROM message_pending_ops \
          WHERE target_sender_did = messages.wire_sender_id AND target_wire_id = messages.wire_id)
          """)
    }
  }

  /// The parked ops waiting for the message `targetSenderDid` sent as `targetWireId`.
  public func getPendingOpsFor(targetSenderDid: String, targetWireId: String) async throws
    -> [MessagePendingOpRecord]
  {
    try await database.read { db in
      try MessagePendingOpRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM message_pending_ops WHERE target_sender_did = :targetSenderDid \
          AND target_wire_id = :targetWireId
          """,
        arguments: ["targetSenderDid": targetSenderDid, "targetWireId": targetWireId])
    }
  }

  /// The counter of the parked op with this key, or nil when there is none.
  public func pendingOpAt(
    targetSenderDid: String, targetWireId: String, kind: String, actorDid: String
  ) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT at FROM message_pending_ops WHERE target_sender_did = :targetSenderDid \
          AND target_wire_id = :targetWireId AND kind = :kind AND actor_did = :actorDid
          """,
        arguments: [
          "targetSenderDid": targetSenderDid, "targetWireId": targetWireId, "kind": kind,
          "actorDid": actorDid,
        ])
    }
  }

  /// Writes a parked op over the one with its key; the caller has compared the counters.
  public func upsertPendingOp(_ row: MessagePendingOpRecord) async throws {
    try await database.write { db in try row.upsert(db) }
  }

  @discardableResult
  public func deletePendingOpsFor(targetSenderDid: String, targetWireId: String) async throws
    -> Int
  {
    try await change(
      """
      DELETE FROM message_pending_ops WHERE target_sender_did = :targetSenderDid \
      AND target_wire_id = :targetWireId
      """,
      ["targetSenderDid": targetSenderDid, "targetWireId": targetWireId])
  }

  public func countPendingOps(conversationId: String, actorDid: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) FROM message_pending_ops WHERE conversation_id = :conversationId \
          AND actor_did = :actorDid
          """,
        arguments: ["conversationId": conversationId, "actorDid": actorDid]) ?? 0
    }
  }

  /// Drops the `count` oldest parked ops of `actorDid` in `conversationId`, by arrival.
  @discardableResult
  public func dropOldestPendingOps(conversationId: String, actorDid: String, count: Int)
    async throws -> Int
  {
    try await change(
      """
      DELETE FROM message_pending_ops WHERE rowid IN (SELECT rowid FROM message_pending_ops \
      WHERE conversation_id = :conversationId AND actor_did = :actorDid \
      ORDER BY received_at ASC, rowid ASC LIMIT :count)
      """,
      ["conversationId": conversationId, "actorDid": actorDid, "count": count])
  }
}
