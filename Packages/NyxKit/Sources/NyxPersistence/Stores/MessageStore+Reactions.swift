import Foundation
import GRDB
import NyxFoundation

/// Reactions and edits.
extension MessageStore {
  /// `reactorDid`'s reaction row on `messageId`, a removal included, or nil when it has none.
  public func getReaction(messageId: String, reactorDid: String) async throws
    -> MessageReactionRecord?
  {
    try await database.read { db in
      try MessageReactionRecord.fetchOne(
        db,
        sql:
          "SELECT * FROM message_reactions WHERE message_id = :messageId AND reactor_did = :reactorDid",
        arguments: ["messageId": messageId, "reactorDid": reactorDid])
    }
  }

  /// The counter of `reactorDid`'s reaction row on `messageId`, or nil when it has none.
  public func reactionAt(messageId: String, reactorDid: String) async throws -> Int64? {
    try await getReaction(messageId: messageId, reactorDid: reactorDid)?.at
  }

  /// Writes the reaction row, replacing the reactor's earlier one; the caller has compared the
  /// counters.
  ///
  /// The conversation's row is written too, unchanged, so the chat list reads its preview again.
  public func upsertReaction(_ row: MessageReactionRecord) async throws {
    try await database.write { db in
      try row.upsert(db)
      try db.execute(
        sql: """
          UPDATE conversations SET id = id WHERE id = \
          (SELECT conversation_id FROM messages WHERE id = :messageId)
          """,
        arguments: ["messageId": row.messageId])
    }
  }

  /// The newest reaction held on the messages of `conversationId`, a removal left out, or nil when
  /// the chat holds none.
  public func getLatestReaction(conversationId: String) async throws -> LatestReaction? {
    try await database.read { db in
      try Row.fetchOne(
        db,
        sql: """
          SELECT message_reactions.reactor_did AS reactor_did, message_reactions.emoji AS emoji, \
          message_reactions.at AS at FROM message_reactions \
          INNER JOIN messages ON messages.id = message_reactions.message_id \
          WHERE messages.conversation_id = :conversationId AND message_reactions.emoji IS NOT NULL \
          AND messages.deleted_at IS NULL \
          ORDER BY message_reactions.at DESC, message_reactions.reactor_did ASC LIMIT 1
          """,
        arguments: ["conversationId": conversationId]
      ).map { LatestReaction(reactorDid: $0["reactor_did"], emoji: $0["emoji"], at: $0["at"]) }
    }
  }

  /// Removes every reaction on `messageId`, which a delete does: the message is not there to react
  /// to.
  @discardableResult
  public func deleteReactionsFor(messageId: String) async throws -> Int {
    try await change(
      "DELETE FROM message_reactions WHERE message_id = :messageId", ["messageId": messageId])
  }

  /// The reactions held on the messages of `conversationId`, oldest first; a removal is no
  /// reaction and is left out. It emits again as one changes.
  public func observeReactions(conversationId: String) -> AsyncThrowingStream<
    [MessageReactionRecord], any Error
  > {
    database.observe { db in
      try MessageReactionRecord.fetchAll(
        db,
        sql: """
          SELECT message_reactions.* FROM message_reactions \
          INNER JOIN messages ON messages.id = message_reactions.message_id \
          WHERE messages.conversation_id = :conversationId AND message_reactions.emoji IS NOT NULL \
          ORDER BY message_reactions.at ASC, message_reactions.reactor_did ASC
          """,
        arguments: ["conversationId": conversationId])
    }
  }

  /// Files every reaction of ours on the messages of `conversationId` under `toReactorDid`, as
  /// `reassignSender(...)` files our messages: after a rejoin the chat knows one DID as ours. A row
  /// the new DID already holds on the same message stays and the old one is left as it is.
  @discardableResult
  public func reassignReactor(
    conversationId: String, fromReactorDids: [String], toReactorDid: String
  ) async throws -> Int {
    if fromReactorDids.isEmpty { return 0 }
    let marks = fromReactorDids.map { _ in "?" }.joined(separator: ", ")
    return try await database.write { db in
      try db.execute(
        sql: """
          UPDATE OR IGNORE message_reactions SET reactor_did = ? WHERE reactor_did IN (\(marks)) \
          AND message_id IN (SELECT id FROM messages WHERE conversation_id = ?)
          """,
        arguments: StatementArguments([toReactorDid] + fromReactorDids + [conversationId]))
      return db.changesCount
    }
  }

  /// Sets the text, the link preview, the mentions and the edit counter of `messageId`, and nothing
  /// else: the
  /// status, the time, the unread state and the lifetime stay as they are. Only for a row that is
  /// not deleted and whose last edit is older than `at`, so an older edit never replaces a newer
  /// one.
  ///
  /// The text it replaces also stops waiting for another device (`SyncOutboxPurge.edited`), which
  /// is why this is the one way an edit is stored: only an edit accepted from its author gets here.
  ///
  /// - Returns: 1 when the row changed, 0 when the edit does not apply.
  @discardableResult
  public func applyEdit(
    messageId: String, text: String, linkPreview: String?, mentions: String? = nil,
    at: Int64
  ) async throws -> Int {
    try await database.write { db in
      // As it was, which tells its queued copies from those of another message
      let before = try MessageRecord.fetchOne(
        db, sql: "SELECT * FROM messages WHERE id = :id", arguments: ["id": messageId])
      try db.execute(
        sql: """
          UPDATE messages SET content = :text, link_preview = :linkPreview, mentions = :mentions, \
          edited_at = :at \
          WHERE id = :messageId AND deleted_at IS NULL AND (edited_at IS NULL OR edited_at < :at)
          """,
        arguments: [
          "messageId": messageId, "text": text, "linkPreview": linkPreview, "mentions": mentions,
          "at": at,
        ])
      let changed = db.changesCount
      if changed > 0, let before {
        try SyncOutboxPurge.edited(before, text: text, at: at, db)
      }
      return changed
    }
  }

  /// Whether `conversationId` is a group, the only chat whose messages keep mentions.
  public func isGroup(conversationId: String) async throws -> Bool {
    try await database.read { db in
      try String.fetchOne(
        db, sql: "SELECT type FROM conversations WHERE id = :conversationId",
        arguments: ["conversationId": conversationId]) == "GROUP"
    }
  }

  /// Our group DID in the group `conversationId`, nil where we have no member row there.
  public func ourGroupDid(conversationId: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db, sql: "SELECT group_did FROM group_members WHERE group_id = :id AND is_self = 1",
        arguments: ["id": conversationId])
    }
  }

  /// Marks `conversationId` as holding an unread mention of us, while something in it is unread.
  public func markUnreadMention(conversationId: String) async throws {
    _ = try await change(
      "UPDATE conversations SET unread_mention = 1 WHERE id = :id AND unread_count > 0",
      ["id": conversationId])
  }
}

/// The reactor, the emoji and the counter of a conversation's newest reaction.
public struct LatestReaction: Sendable, Hashable {
  public let reactorDid: String
  public let emoji: String
  public let at: Int64
}
