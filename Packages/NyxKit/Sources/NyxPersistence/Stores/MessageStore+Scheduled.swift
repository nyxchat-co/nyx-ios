import Foundation
import GRDB
import NyxFoundation

/// Scheduled sends.
extension MessageStore {
  /// Takes `messageId`, a scheduled message, to `SENDING` at `at`: the time it is sent, which is
  /// the row's time from now on, under the lifetime `ttlSecs` the chat gives a message sent now,
  /// whose clock starts when the mediator takes it. The time it waited for goes in the same
  /// statement, so the row is never `SENDING` with a schedule, nor scheduled with a time that
  /// passed. A compare-and-set on `SCHEDULED`: of two sends of one row, the alarm and a "Send
  /// now", one wins.
  ///
  /// The time the message's items keep of it (`message_timestamp`, which the media screen reads
  /// them by) moves with it, in the same transaction.
  ///
  /// - Returns: 1 when this call claimed the row, 0 when it was in another status or is gone.
  public func claimScheduled(messageId: String, at: Int64, ttlSecs: Int?) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE messages SET status = 'SENDING', timestamp = :at, scheduled_at = NULL, \
          ttl_secs = :ttlSecs WHERE id = :messageId AND status = 'SCHEDULED' AND deleted_at IS NULL
          """,
        arguments: ["messageId": messageId, "at": at, "ttlSecs": ttlSecs])
      let claimed = db.changesCount
      if claimed > 0 { try Self.moveItems(of: messageId, to: at, db) }
      return claimed
    }
  }

  /// The scheduled messages whose time is at or before `now`, in the order they were scheduled to
  /// go, ties by id: the order the send path takes them in.
  public func getDueScheduled(now: Int64) async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE status = 'SCHEDULED' AND deleted_at IS NULL \
          AND scheduled_at <= :now ORDER BY scheduled_at ASC, id ASC
          """,
        arguments: ["now": now])
    }
  }

  /// The time of the next scheduled send, nil while nothing is scheduled. It emits again whenever
  /// a message is scheduled, moved, sent or deleted, which keeps the timer on the earliest time.
  public func observeNextScheduledAt() -> AsyncThrowingStream<Int64?, any Error> {
    database.observe { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT MIN(scheduled_at) FROM messages WHERE status = 'SCHEDULED' AND deleted_at IS NULL
          """)
    }
  }

  /// Moves `messageId`, a scheduled message, to `at`, its row time with it, so the bubble keeps its
  /// place at the bottom of the chat in the new order, and so do its items' copies of it. A
  /// compare-and-set on `SCHEDULED`.
  ///
  /// - Returns: 1 when it moved, 0 when the message was sent, deleted or never scheduled.
  public func rescheduleScheduled(messageId: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE messages SET scheduled_at = :at, timestamp = :at \
          WHERE id = :messageId AND status = 'SCHEDULED'
          """,
        arguments: ["messageId": messageId, "at": at])
      let moved = db.changesCount
      if moved > 0 { try Self.moveItems(of: messageId, to: at, db) }
      return moved
    }
  }

  private static func moveItems(of messageId: String, to at: Int64, _ db: Database) throws {
    try db.execute(
      sql: "UPDATE attachments SET message_timestamp = :at WHERE message_id = :messageId",
      arguments: ["messageId": messageId, "at": at])
  }

  /// Replaces the text of `messageId`, a scheduled message, and the link preview it carries
  /// (`linkPreview`, the stored JSON, nil for none). The mentions go with the old text. The edit is
  /// not marked: the message was never sent. A compare-and-set on `SCHEDULED`.
  ///
  /// - Returns: 1 when it changed, 0 when the message was sent, deleted or never scheduled.
  public func updateScheduledText(messageId: String, text: String, linkPreview: String?)
    async throws -> Int
  {
    try await change(
      """
      UPDATE messages SET content = :text, link_preview = :linkPreview, mentions = NULL \
      WHERE id = :messageId AND status = 'SCHEDULED'
      """,
      ["messageId": messageId, "text": text, "linkPreview": linkPreview])
  }

  /// Deletes `messageId` while it is scheduled; its link preview thumbnail goes by the foreign
  /// key. A message with attachment items is cancelled through the transfer layer, which takes
  /// its files.
  ///
  /// - Returns: 1 when it went, 0 when the message was sent, deleted or never scheduled.
  public func deleteScheduled(messageId: String) async throws -> Int {
    try await change(
      "DELETE FROM messages WHERE id = :messageId AND status = 'SCHEDULED'",
      ["messageId": messageId])
  }

  /// Fails `messageId`, a scheduled message whose attachment could not be prepared or whose chat
  /// closed, at `now` at the latest: its time, still to come, would otherwise sit above everything
  /// sent after it. It keeps its `scheduled_at`: a failed row with one is the user's to retry, and
  /// the outbox leaves it out (`getFailedMessages()`), so it does not go ahead of its time. A
  /// compare-and-set on `SCHEDULED`.
  ///
  /// - Returns: 1 when it failed, 0 when the message was in another status.
  public func failScheduled(messageId: String, now: Int64) async throws -> Int {
    try await change(
      """
      UPDATE messages SET status = 'FAILED', timestamp = MIN(timestamp, :now) \
      WHERE id = :messageId AND status = 'SCHEDULED'
      """,
      ["messageId": messageId, "now": now])
  }

  /// The messages left in `SENDING` from before `before`, the oldest first.
  ///
  /// A row moves to `SENDING` before any network work, so the app ending in that window strands
  /// it there: it is not `FAILED`, so the outbox never sees it, and the chat shows it sending
  /// forever. The outbox sweep settles these.
  public func getStaleSendingMessages(before: Int64) async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE status = 'SENDING' AND deleted_at IS NULL \
          AND timestamp < :before \
          ORDER BY timestamp ASC
          """,
        arguments: ["before": before])
    }
  }

  /// The `type` of the conversation `messageId` is in, or nil when the message or its
  /// conversation is gone.
  public func getConversationTypeOfMessage(_ messageId: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db,
        sql: """
          SELECT conversations.type FROM conversations INNER JOIN messages \
          ON messages.conversation_id = conversations.id WHERE messages.id = :messageId
          """,
        arguments: ["messageId": messageId])
    }
  }
}
