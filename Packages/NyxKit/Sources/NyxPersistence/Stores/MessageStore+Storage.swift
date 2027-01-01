import Foundation
import GRDB
import NyxFoundation

/// What the storage screen counts and clears, and the unread counts it clamps.
extension MessageStore {
  /// How many messages each conversation holds; a conversation with none has no entry.
  public func getMessageCounts() async throws -> [ConversationMessageCount] {
    try await database.read { db in
      try ConversationMessageCount.fetchAll(
        db,
        sql: """
          SELECT conversation_id AS conversationId, COUNT(*) AS messageCount FROM messages \
          GROUP BY conversation_id
          """)
    }
  }

  /// The items of `conversationId`'s messages that `deleteClearableMessages(_:now:)` deletes at
  /// `now`, those with a local file or a copy to encrypt again from, key columns included.
  public func getClearableItems(_ conversationId: String, now: Int64) async throws
    -> [AttachmentRecord]
  {
    try await database.read { db in
      try AttachmentRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM attachments \
          WHERE (local_file IS NOT NULL OR source_uri IS NOT NULL) AND message_id IN \
          (SELECT id FROM messages WHERE conversation_id = :conversationId \
          AND \(Self.clearableMessage))
          """,
        arguments: ["conversationId": conversationId, "now": now])
    }
  }

  /// The `FAILED` messages of `conversationId` with items that a clear cancels rather than
  /// deletes, so the blobs they uploaded are deleted on the mediator: not those with a recipient
  /// copy still owed.
  public func getFailedMessageIdsWithItems(_ conversationId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT id FROM messages WHERE conversation_id = :conversationId AND status = 'FAILED' \
          AND EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id) \
          AND \(Self.noOwedRecipient)
          """,
        arguments: ["conversationId": conversationId])
    }
  }

  /// The messages `deleteClearableMessages(_:now:)` deletes at `now`.
  public func clearableMessages(conversationId: String, now: Int64) async throws
    -> [DeletedMessageRow]
  {
    try await database.read { db in
      try DeletedMessageRow.fetchAll(
        db,
        sql: """
          SELECT id, wire_id AS wireId, wire_sender_id AS wireSenderId, \
          conversation_id AS conversationId, type FROM messages \
          WHERE conversation_id = :conversationId AND \(Self.clearableMessage)
          """,
        arguments: ["conversationId": conversationId, "now": now])
    }
  }

  /// Deletes the messages of `conversationId` a clear removes (`clearableMessage`) at `now`. Their
  /// items go with them by the foreign key. Returns how many it deleted.
  public func deleteClearableMessages(_ conversationId: String, now: Int64) async throws -> Int {
    try await database.write { db in
      try SyncOutboxPurge.messages(
        where: "conversation_id = :conversationId AND \(Self.clearableMessage)",
        ["conversationId": conversationId, "now": now], db)
      try db.execute(
        sql: """
          DELETE FROM messages WHERE conversation_id = :conversationId \
          AND \(Self.clearableMessage)
          """,
        arguments: ["conversationId": conversationId, "now": now])
      return db.changesCount
    }
  }

  /// The items of the messages `deleteAutoDeletableMessages(before:now:)` deletes at `now`, those
  /// with a local file or a copy to encrypt again from, key columns included.
  public func getAutoDeletableItems(before: Int64, now: Int64) async throws -> [AttachmentRecord] {
    try await database.read { db in
      try AttachmentRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM attachments \
          WHERE (local_file IS NOT NULL OR source_uri IS NOT NULL) AND message_id IN \
          (SELECT id FROM messages WHERE \(Self.autoDeletableMessage))
          """,
        arguments: ["before": before, "now": now])
    }
  }

  /// The messages `deleteAutoDeletableMessages(before:now:)` deletes at `now`.
  public func autoDeletableMessages(before: Int64, now: Int64) async throws -> [DeletedMessageRow] {
    try await database.read { db in
      try DeletedMessageRow.fetchAll(
        db,
        sql: """
          SELECT id, wire_id AS wireId, wire_sender_id AS wireSenderId, \
          conversation_id AS conversationId FROM messages WHERE \(Self.autoDeletableMessage)
          """,
        arguments: ["before": before, "now": now])
    }
  }

  /// Deletes the messages sent or received before `before` that auto-delete may take
  /// (`autoDeletableMessage`), at `now`. Returns how many it deleted.
  public func deleteAutoDeletableMessages(before: Int64, now: Int64) async throws -> Int {
    try await database.write { db in
      try SyncOutboxPurge.messages(
        where: Self.autoDeletableMessage, ["before": before, "now": now], db)
      try db.execute(
        sql: "DELETE FROM messages WHERE \(Self.autoDeletableMessage)",
        arguments: ["before": before, "now": now])
      return db.changesCount
    }
  }

  /// A message from someone else that is not read. Ours travel under their local id, and one that
  /// another device of ours sent is marked `from_sync`.
  private static let unreadReceived = """
    messages.status NOT IN ('READ', 'SENT') AND messages.wire_id <> messages.id \
    AND messages.from_sync = 0
    """

  /// Tells the conversation row that one of its messages was erased: takes one off the unread
  /// count when the message was an unread received one, never leaves it above the unread received
  /// messages the conversation still holds, and writes the row either way, so the
  /// observers of the chat list read the preview and the count again.
  public func noteErased(conversationId: String, wasUnread: Bool) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET unread_count = MIN(MAX(unread_count - :released, 0), \
          (SELECT COUNT(*) FROM messages WHERE messages.conversation_id = conversations.id \
          AND \(Self.unreadReceived) AND messages.deleted_at IS NULL)) \
          WHERE id = :conversationId
          """,
        arguments: ["conversationId": conversationId, "released": wasUnread ? 1 : 0])
    }
  }

  /// Lowers `conversationId`'s unread count to the received messages it still holds that are not
  /// read; never raises it.
  public func clampUnreadCount(_ conversationId: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET unread_count = MIN(unread_count, \
          (SELECT COUNT(*) FROM messages WHERE messages.conversation_id = conversations.id \
          AND \(Self.unreadReceived) AND messages.deleted_at IS NULL)) WHERE id = :conversationId
          """,
        arguments: ["conversationId": conversationId])
      return db.changesCount
    }
  }

  /// Lowers each conversation's unread count to the received messages it still holds that are not
  /// read; never raises it.
  public func clampUnreadCounts() async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET unread_count = MIN(unread_count, \
          (SELECT COUNT(*) FROM messages WHERE messages.conversation_id = conversations.id \
          AND \(Self.unreadReceived) AND messages.deleted_at IS NULL))
          """)
      return db.changesCount
    }
  }
}
