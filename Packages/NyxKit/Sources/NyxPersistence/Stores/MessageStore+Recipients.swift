import Foundation
import GRDB
import NyxFoundation

/// The per-recipient rows of a group message.
extension MessageStore {
  /// Group messages of ours that reached somebody, `SENT` or `DELIVERED`, and still owe a copy to
  /// a recipient who is a member now: a `FAILED` row in `message_recipients` whose DID is a member
  /// of the message's group without `left_at` (`docs/protocols/groups.md`, "Reliability"), the
  /// newest first.
  ///
  /// A direct chat is listed for a failed copy to a device of its peer. A recipient who left keeps their `FAILED` row and no longer counts. A message without
  /// recipient rows is never listed. The `CLOSED` and pre-membership skips are those of
  /// `getFailedMessages()`.
  public func getMessagesWithFailedRecipients() async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE status IN ('SENT', 'DELIVERED') AND deleted_at IS NULL
          AND (EXISTS (
              SELECT 1 FROM message_recipients
              INNER JOIN group_members
                  ON group_members.group_id = messages.conversation_id
                  AND group_members.group_did = message_recipients.recipient_did
              WHERE message_recipients.message_id = messages.id
              AND message_recipients.status = 'FAILED'
              AND group_members.left_at IS NULL
          ) OR EXISTS (
              SELECT 1 FROM message_recipients
              WHERE message_recipients.message_id = messages.id
              AND message_recipients.status = 'FAILED'
              AND messages.conversation_id IN (SELECT id FROM conversations WHERE type = 'DIRECT')
          ))
          AND conversation_id NOT IN (SELECT id FROM conversations WHERE status = 'CLOSED')
          AND NOT EXISTS (
              SELECT 1 FROM group_members
              WHERE group_members.group_id = messages.conversation_id
              AND group_members.is_self = 1
              AND messages.timestamp < group_members.added_at
          )
          ORDER BY timestamp DESC
          """)
    }
  }

  /// Writes a recipient row for each of `rows`, and leaves a recipient who already has one as it
  /// is (`INSERT OR IGNORE`), in one transaction.
  public func insertRecipients(_ rows: [MessageRecipientRecord]) async throws {
    try await database.write { db in
      for row in rows { try row.insert(db, onConflict: .ignore) }
    }
  }

  /// The recipient rows of `messageId`; none for a direct or whistle message.
  public func getRecipients(_ messageId: String) async throws -> [MessageRecipientRecord] {
    try await database.read { db in
      try MessageRecipientRecord.fetchAll(
        db, sql: "SELECT * FROM message_recipients WHERE message_id = :messageId",
        arguments: ["messageId": messageId])
    }
  }

  /// Moves the row of `recipientDid` for `messageId` to `to`, stamped `now`, only while its status
  /// is one of `from`: a compare-and-set in one statement, like `transitionStatus(messageId:from:to:)`.
  ///
  /// - Returns: 1 when the row moved, 0 when it was in another status or does not exist.
  public func transitionRecipientStatus(
    messageId: String, recipientDid: String, from: [String], to: String, now: Int64
  ) async throws -> Int {
    try await database.write { db in
      let statuses = SQLListParameter("from", from)
      try db.execute(
        sql: """
          UPDATE message_recipients SET status = :to, updated_at = :now, \
          sent_at = CASE WHEN :to = 'SENT' OR (:to = 'DELIVERED' AND sent_at IS NULL) \
          THEN :now ELSE sent_at END \
          WHERE message_id = :messageId AND recipient_did = :recipientDid \
          AND status IN (\(statuses.placeholders))
          """,
        arguments: [
          "messageId": messageId, "recipientDid": recipientDid, "to": to, "now": now,
        ] &+ statuses.arguments)
      return db.changesCount
    }
  }

  /// Moves every recipient row of `messageId` still in `SENDING` to `FAILED`, stamped `now`: an
  /// attempt that ends, or is found abandoned, leaves no copy it did not settle in `SENDING`.
  ///
  /// - Returns: How many rows moved.
  public func failSendingRecipients(messageId: String, now: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE message_recipients SET status = 'FAILED', updated_at = :now \
          WHERE message_id = :messageId AND status = 'SENDING'
          """,
        arguments: ["messageId": messageId, "now": now])
      return db.changesCount
    }
  }

  /// `failSendingRecipients(messageId:now:)` for the rows in `SENDING` since before `before`: an
  /// attempt that started since keeps its own.
  ///
  /// - Returns: How many rows moved.
  public func failStaleSendingRecipients(messageId: String, before: Int64, now: Int64)
    async throws -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE message_recipients SET status = 'FAILED', updated_at = :now \
          WHERE message_id = :messageId AND status = 'SENDING' AND updated_at < :before
          """,
        arguments: ["messageId": messageId, "before": before, "now": now])
      return db.changesCount
    }
  }

  /// The ids of the messages with a recipient row left in `SENDING` since before `before`, each
  /// once.
  ///
  /// A process death in the middle of a fan-out strands those rows, and the message itself may be
  /// `SENT` already, so the stale sweep of messages never reaches them.
  public func getMessagesWithStaleSendingRecipients(before: Int64) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT DISTINCT message_id FROM message_recipients WHERE status = 'SENDING' \
          AND updated_at < :before
          """,
        arguments: ["before": before])
    }
  }

  /// Has the observers of `conversationId` read its messages that still wait to go again; nothing
  /// of a row changes.
  public func touchSending(conversationId: String) async throws {
    _ = try await change(
      """
      UPDATE messages SET status = status \
      WHERE conversation_id = :conversationId AND status = 'SENDING'
      """,
      ["conversationId": conversationId])
  }

  /// How many recipient rows of `messageId` wait for an Olm session (`AWAITING_SESSION`).
  public func countAwaitingRecipients(_ messageId: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) FROM message_recipients \
          WHERE message_id = :messageId AND status = 'AWAITING_SESSION'
          """,
        arguments: ["messageId": messageId]) ?? 0
    }
  }

  /// Every recipient row waiting for a session, whoever the recipient is.
  public func getAllAwaitingRecipientRows() async throws -> [MessageRecipientRecord] {
    try await database.read { db in
      try MessageRecipientRecord.fetchAll(
        db, sql: "SELECT * FROM message_recipients WHERE status = 'AWAITING_SESSION'")
    }
  }

  /// The recipient rows waiting for a session with `recipientDid`, across every message.
  public func getAwaitingRecipientRows(recipientDid: String) async throws
    -> [MessageRecipientRecord]
  {
    try await database.read { db in
      try MessageRecipientRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM message_recipients \
          WHERE recipient_did = :recipientDid AND status = 'AWAITING_SESSION'
          """,
        arguments: ["recipientDid": recipientDid])
    }
  }

  /// The recipient rows of `recipientDid` in one of `statuses` whose message is newer than `after`
  /// and whose copy left the device after `leftAfter`,
  /// and those in one of `heldStatuses` whose copy left the device after `heldAfter`, oldest first
  /// under one `limit`: what a peer that lost its sessions may have missed. The two halves have
  /// their own bounds because a row not yet delivered is owed whatever its age (within `after`),
  /// while a delivered one is owed only past what the peer says it holds. A deleted message and a
  /// view-once message whose item was consumed have nothing left to send and are not among them,
  /// and neither is one another device of the account sent: that device repeats it.
  public func getRecipientRowsSince(
    recipientDid: String, statuses: [String], after: Int64, leftAfter: Int64,
    heldStatuses: [String], heldAfter: Int64, limit: Int
  ) async throws -> [MessageRecipientRecord] {
    try await database.read { db in
      let list = SQLListParameter("status", statuses)
      let held = SQLListParameter("heldStatus", heldStatuses)
      return try MessageRecipientRecord.fetchAll(
        db,
        sql: """
          SELECT r.* FROM message_recipients r JOIN messages m ON m.id = r.message_id \
          WHERE r.recipient_did = :recipientDid AND m.from_sync = 0 \
          AND ((r.status IN (\(list.placeholders)) AND m.timestamp > :after \
          AND COALESCE(r.sent_at, m.timestamp) > :leftAfter) \
          OR (r.status IN (\(held.placeholders)) \
          AND COALESCE(r.sent_at, m.timestamp) > :heldAfter)) \
          AND m.deleted_at IS NULL \
          AND NOT (m.view_once = 1 AND NOT EXISTS \
          (SELECT 1 FROM attachments WHERE attachments.message_id = m.id)) \
          ORDER BY m.timestamp ASC LIMIT :limit
          """,
        arguments: [
          "recipientDid": recipientDid, "after": after, "leftAfter": leftAfter,
          "heldAfter": heldAfter, "limit": limit,
        ] &+ list.arguments &+ held.arguments)
    }
  }

  /// The messages of `conversationId` in one of `statuses` newer than `after` and that left the
  /// device after `leftAfter`, and those in one of
  /// `heldStatuses` that left the device after `heldAfter`, that `peerDid` did not send, oldest first under one
  /// `limit`: our own messages of a direct or whistle conversation (the two halves are bounded
  /// apart as in `getRecipientRowsSince`). A system line is the device's own and has no sender, so
  /// it is never one of them, and neither is one our other device sent (it resends that), nor a
  /// deleted message nor a view-once message whose item was consumed: it has nothing left to send.
  public func getOwnMessagesSince(
    conversationId: String, peerDid: String, statuses: [String], after: Int64,
    leftAfter: Int64, heldStatuses: [String], heldAfter: Int64, limit: Int
  ) async throws -> [MessageRecord] {
    try await database.read { db in
      let list = SQLListParameter("status", statuses)
      let held = SQLListParameter("heldStatus", heldStatuses)
      return try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE conversation_id = :conversationId \
          AND sender_id != :peerDid AND type <> 'SYSTEM' AND deleted_at IS NULL AND from_sync = 0 \
          AND ((status IN (\(list.placeholders)) AND timestamp > :after \
          AND COALESCE(sent_at, timestamp) > :leftAfter) \
          OR (status IN (\(held.placeholders)) \
          AND COALESCE(sent_at, timestamp) > :heldAfter)) \
          AND NOT (view_once = 1 AND NOT EXISTS \
          (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id)) \
          ORDER BY timestamp ASC LIMIT :limit
          """,
        arguments: [
          "conversationId": conversationId, "peerDid": peerDid, "after": after,
          "leftAfter": leftAfter, "heldAfter": heldAfter, "limit": limit,
        ] &+ list.arguments &+ held.arguments)
    }
  }

  /// Marks the message under `senderDid` and `wireId` as one our other device sent.
  public func markFromSync(senderDid: String, wireId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql:
          "UPDATE messages SET from_sync = 1 WHERE wire_sender_id = :senderDid AND wire_id = :wireId",
        arguments: ["senderDid": senderDid, "wireId": wireId])
    }
  }

  /// When the newest message of `conversationId` that `peerDid` did not send and that is
  /// DELIVERED or READ left the device (`sent_at`, its composing time for a row without one): the
  /// last proof that the peer took one of our messages in its session. Not the time it was
  /// composed: a message composed earlier can leave later.
  public func getLatestAcknowledgedAt(conversationId: String, peerDid: String) async throws
    -> Int64?
  {
    try await database.read { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT MAX(COALESCE(sent_at, timestamp)) FROM messages WHERE conversation_id = :conversationId \
          AND sender_id != :peerDid AND type <> 'SYSTEM' AND deleted_at IS NULL \
          AND status IN ('DELIVERED', 'READ')
          """,
        arguments: ["conversationId": conversationId, "peerDid": peerDid])
    }
  }

  /// When the newest DELIVERED copy that `recipientDid` holds left the device.
  public func getLatestAcknowledgedAt(recipientDid: String) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT MAX(COALESCE(r.sent_at, m.timestamp)) FROM message_recipients r JOIN messages m ON m.id = r.message_id \
          WHERE r.recipient_did = :recipientDid AND r.status = 'DELIVERED' AND m.deleted_at IS NULL
          """,
        arguments: ["recipientDid": recipientDid])
    }
  }
}
