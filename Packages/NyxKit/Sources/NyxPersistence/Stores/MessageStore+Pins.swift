import GRDB

/// Pinned messages: the `pinned_at`, `pinned_until` and `pinned_by` columns of `messages`.
extension MessageStore {
  /// The pin of `messageId`, an unpin included, or nil when it never had one.
  public func getPin(messageId: String) async throws -> MessagePinRecord? {
    try await database.read { db in
      try MessagePinRecord.fetchOne(
        db,
        sql: """
          SELECT \(MessagePinRecord.columns) FROM messages \
          WHERE id = :messageId AND pinned_at IS NOT NULL
          """,
        arguments: ["messageId": messageId])
    }
  }

  /// Writes the pin of the message `row` names, over its earlier one; the caller has compared the
  /// counters.
  public func upsertPin(_ row: MessagePinRecord) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE messages SET pinned_at = :at, pinned_until = :until, pinned_by = :by \
          WHERE id = :messageId
          """,
        arguments: [
          "at": row.at, "until": row.until, "by": row.by, "messageId": row.messageId,
        ])
    }
  }

  /// The messages of `conversationId` pinned at `now`, oldest pin first: by counter, then by the
  /// DID the message was sent under, then by its wire id, so every device drops the same one. A
  /// pin whose `until` has passed is not one.
  public func activePins(conversationId: String, now: Int64) async throws -> [MessagePinRecord] {
    try await database.read { db in
      try MessagePinRecord.fetchAll(
        db,
        sql: """
          SELECT \(MessagePinRecord.columns) FROM messages \
          WHERE conversation_id = :conversationId AND pinned_until IS NOT NULL \
          AND (pinned_until = 0 OR pinned_until > :now) \
          AND (expires_at IS NULL OR expires_at > :now) \
          ORDER BY pinned_at ASC, wire_sender_id ASC, wire_id ASC
          """,
        arguments: ["conversationId": conversationId, "now": now])
    }
  }

  /// Takes the pin off `messageId`, keeping the counter and the actor that ordered it.
  public func clearPin(messageId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE messages SET pinned_until = NULL WHERE id = :messageId",
        arguments: ["messageId": messageId])
    }
  }

  /// The pins of the messages of `conversationId` that are not past their time, the ones whose
  /// pin has run out included: the reader tells them apart by the clock. Newest pin first, in the reverse of `activePins`'
  /// order; it emits again as one changes.
  public func observePins(conversationId: String) -> AsyncThrowingStream<
    [PinnedMessageRow], any Error
  > {
    database.observe { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT messages.id AS message_id, messages.pinned_at AS at, \
          messages.pinned_until AS until, messages.sender_id AS sender_id, \
          messages.content AS content, \
          (SELECT kind FROM attachments WHERE attachments.message_id = messages.id \
          ORDER BY item_index LIMIT 1) AS attachment_kind \
          FROM messages \
          WHERE conversation_id = :conversationId AND pinned_until IS NOT NULL \
          AND deleted_at IS NULL AND (expires_at IS NULL OR expires_at > \(Self.sqlNowMs)) \
          ORDER BY pinned_at DESC, wire_sender_id DESC, wire_id DESC
          """,
        arguments: ["conversationId": conversationId]
      ).map {
        PinnedMessageRow(
          messageId: $0["message_id"], at: $0["at"], until: $0["until"], senderId: $0["sender_id"],
          content: $0["content"], attachmentKind: $0["attachment_kind"])
      }
    }
  }
}

/// A pinned message with what the banner shows of it: `attachmentKind` is the `AttachmentKind`
/// name of its first item, nil for a text.
public struct PinnedMessageRow: Sendable, Hashable {
  public let messageId: String
  public let at: Int64
  public let until: Int64
  public let senderId: String
  public let content: String
  public let attachmentKind: String?
}
