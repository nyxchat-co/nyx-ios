import GRDB

/// The reminders of notes: the `remind_at` and `repeat` columns of `messages`.
extension MessageStore {
  /// Sets the reminder of `messageId` to `remindAt` and `repeat`, over its earlier one, or takes
  /// it off when both are nil. A reminder goes only on a live message of the Note to self chat.
  ///
  /// - Returns: 1 when the row changed, 0 when the message is gone or is not such a note.
  public func setReminder(messageId: String, remindAt: Int64?, repeat repetition: String?)
    async throws -> Int
  {
    try await change(
      """
      UPDATE messages SET remind_at = :remindAt, `repeat` = COALESCE(:repetition, 'none') \
      WHERE id = :messageId AND deleted_at IS NULL AND conversation_id IN \
      (SELECT id FROM conversations WHERE type = 'NOTE_TO_SELF')
      """,
      ["messageId": messageId, "remindAt": remindAt, "repetition": repetition])
  }

  /// Takes the reminder off every message that does not repeat and whose time is at or before
  /// `now`.
  public func clearFiredReminders(before now: Int64) async throws {
    try await execute(
      """
      UPDATE messages SET remind_at = NULL, `repeat` = 'none' \
      WHERE remind_at IS NOT NULL AND remind_at <= :now AND `repeat` = 'none'
      """,
      ["now": now])
  }

  /// Every reminder on a live message, the earliest first, and until when the Note to self chat
  /// is muted and whether it is hidden.
  public func getReminders() async throws -> ReminderRows {
    try await database.read { db in try Self.reminderRows(db) }
  }

  /// `getReminders()` now and again whenever a reminder, a message or the chat's mute changes.
  public func observeReminders() -> AsyncThrowingStream<ReminderRows, any Error> {
    database.observe { db in try Self.reminderRows(db) }
  }

  private static func reminderRows(_ db: Database) throws -> ReminderRows {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT id, conversation_id, remind_at, `repeat` FROM messages \
        WHERE remind_at IS NOT NULL AND deleted_at IS NULL ORDER BY remind_at, id
        """
    ).map {
      ReminderRow(
        messageId: $0["id"], conversationId: $0["conversation_id"], remindAt: $0["remind_at"],
        repeat: $0["repeat"])
    }
    let chat = try Row.fetchOne(
      db,
      sql: "SELECT muted_until, is_hidden FROM conversations WHERE type = 'NOTE_TO_SELF' LIMIT 1")
    let mutedUntil = chat.flatMap { (row: Row) -> Int64? in row["muted_until"] }
    let hidden = chat.map { (row: Row) -> Bool in row["is_hidden"] } ?? false
    return ReminderRows(rows: rows, mutedUntil: mutedUntil, hidden: hidden)
  }
}

/// A message with a reminder.
public struct ReminderRow: Sendable, Hashable {
  public let messageId: String
  public let conversationId: String
  public let remindAt: Int64
  public let `repeat`: String
}

/// The reminders and the mute of the Note to self chat, read together.
public struct ReminderRows: Sendable, Hashable {
  public let rows: [ReminderRow]
  public let mutedUntil: Int64?
  public let hidden: Bool
}
