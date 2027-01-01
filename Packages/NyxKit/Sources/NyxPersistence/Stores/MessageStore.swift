import Foundation
import GRDB
import NyxFoundation

/// The messages of the encrypted database and the recipient rows of our group messages:
/// nyx-android's `MessageDao`, one method per DAO
/// method, with its SQL.
///
/// Reads and writes run through `NyxDatabase`, so they join a transaction of
/// `GRDBTransactionRunner` that the calling task runs in; `getMessagesForConversation(_:)`,
/// `getMessagesWithAttachmentsForConversationWindow(_:limit:)` and
/// `getMessageHoldingAttachment(_:attachmentId:)` are streams (`StoreObservation`).
public struct MessageStore: Sendable {
  let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// The columns a write to a row that exists leaves as they are: the quote of a reply
  /// (`reply_to_message_id`, `reply_quote`), the link preview and the message's identity on the
  /// wire (`wire_id`, `wire_sender_id`). They are written once, when the row is created: a message
  /// read back, changed and written again has them as the row had them when it was read, and
  /// writing every column of it would undo whatever a restore or a second writer put there since.
  /// The identity never moves: peers hold the message under the pair, and `reassignSender(...)`
  /// moves only `sender_id`. The one writer of `wire_sender_id` after the insert is
  /// `reassignWireSender(...)`, for an organisation that moves its whistle thread to a new DID.
  /// The pin columns (`pinned_at`, `pinned_until`, `pinned_by`) are kept too: the domain message
  /// carries no pin, and only a pin frame writes them.
  /// iOS only: Room's `@Insert`/`@Update` write them from the entity (`parity.md`).
  static let columnsKeptOnUpdate: Set<String> = [
    MessageRecord.CodingKeys.replyToMessageId.rawValue,
    MessageRecord.CodingKeys.replyQuote.rawValue,
    MessageRecord.CodingKeys.linkPreview.rawValue,
    MessageRecord.CodingKeys.wireId.rawValue,
    MessageRecord.CodingKeys.wireSenderId.rawValue,
    MessageRecord.CodingKeys.pinnedAt.rawValue,
    MessageRecord.CodingKeys.pinnedUntil.rawValue,
    MessageRecord.CodingKeys.pinnedBy.rawValue,
    MessageRecord.CodingKeys.sentAt.rawValue,
  ]

  /// The columns an update of an existing row writes: every one but `columnsKeptOnUpdate`.
  private static let columnsWrittenOnUpdate: [String] = MessageRecord.CodingKeys.allCases
    .map(\.rawValue).filter { !columnsKeptOnUpdate.contains($0) }

  /// Writes one of our own messages: inserts it, or, when a row with its id exists, updates that
  /// row in place, keeping the columns of `columnsKeptOnUpdate` as they are. Never for a message
  /// received from a peer: `insertNewMessage(_:)` is that write.
  ///
  /// A row that collides on (`wire_sender_id`, `wire_id`) with another row is not inserted
  /// either: the upsert reads that as a row to update by primary key and finds none with this id,
  /// so the message is dropped without an error.
  ///
  /// An upsert rather than `INSERT OR REPLACE`: a replace deletes the old row before it inserts
  /// the new one, and that delete would take the message's `attachments` rows, the only copies of
  /// their keys, with it by the foreign key.
  public func insertMessage(_ message: MessageRecord) async throws {
    try await database.write { db in try Self.upsert(message, db) }
  }

  /// Inserts a message received from a peer, and throws a constraint error when its
  /// (`wire_sender_id`, `wire_id`) is already stored or its id is taken. The caller checks the
  /// pair (`findBySenderAndWireId(senderDid:wireId:)`) in the same transaction, so the throw is a
  /// bug, never a replay.
  public func insertNewMessage(_ message: MessageRecord) async throws {
    try await database.write { db in try message.insert(db, onConflict: .abort) }
  }

  /// Writes `messages` as `insertMessage(_:)` does each, in one transaction.
  public func insertMessages(_ messages: [MessageRecord]) async throws {
    try await database.write { db in
      for message in messages { try Self.upsert(message, db) }
    }
  }

  /// Writes every column of `message` but `columnsKeptOnUpdate` to the row with its id; no row
  /// changes when there is none.
  public func updateMessage(_ message: MessageRecord) async throws {
    try await database.write { db in _ = try Self.update(message, db) }
  }

  /// `PersistableRecord.upsertRow(_:)` with `update(_:_:)` for the row that exists.
  static func upsert(_ message: MessageRecord, _ db: Database) throws {
    do {
      try message.insert(db)
    } catch let error as DatabaseError
      where error.extendedResultCode == .SQLITE_CONSTRAINT_PRIMARYKEY
      || error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE
    {
      try update(message, db)
    }
  }

  /// The write of `columnsWrittenOnUpdate` by primary key; 0 rows when there is none.
  @discardableResult
  private static func update(_ message: MessageRecord, _ db: Database) throws -> Int {
    do {
      try message.update(db, columns: columnsWrittenOnUpdate)
      return db.changesCount
    } catch RecordError.recordNotFound {
      return 0
    }
  }

  /// The thumbnail of `messageId`'s link preview, or nil when it has none. A projection of the one
  /// column, so the picture is read for the one bubble that draws it.
  public func thumbOf(messageId: String) async throws -> Data? {
    try await database.read { db in
      try Data.fetchOne(
        db, sql: "SELECT thumb FROM link_preview_thumbs WHERE message_id = :messageId",
        arguments: ["messageId": messageId])
    }
  }

  /// Writes the thumbnail of `row`'s message, over the one it has. Call inside the transaction
  /// that writes the message.
  public func insertThumb(_ row: LinkPreviewThumbRecord) async throws {
    try await database.write { db in try row.upsert(db) }
  }

  /// Removes the thumbnail of `messageId`, when a rewrite of the message has none.
  public func deleteThumb(messageId: String) async throws {
    try await execute(
      "DELETE FROM link_preview_thumbs WHERE message_id = :messageId",
      ["messageId": messageId])
  }

  /// Deletes the row with `message`'s id, and its attachment and recipient rows by their foreign
  /// keys.
  public func deleteMessage(_ message: MessageRecord) async throws {
    try await database.write { db in _ = try message.delete(db) }
  }

  /// Every message of `conversationId`, the oldest first, read again whenever they change.
  public func getMessagesForConversation(_ conversationId: String) -> AsyncThrowingStream<
    [MessageRecord], any Error
  > {
    database.observe { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE conversation_id = :conversationId ORDER BY timestamp ASC
          """,
        arguments: ["conversationId": conversationId])
    }
  }

  /// The newest `limit` messages of `conversationId` with their attachment items, newest first.
  ///
  /// Ties on the timestamp are broken by id, so the cut is stable, and the order is the one the
  /// `(conversation_id, timestamp, id)` index holds, so no sort runs: the caller reverses the rows
  /// into display order. The items carry their display columns only (no key, digest or blob id).
  /// The stream emits again when a message or an item changes, so a transfer's progress reaches
  /// the chat, and a window's cost does not grow with the history. The items are loaded for the
  /// window's rows only.
  public func getMessagesWithAttachmentsForConversationWindow(_ conversationId: String, limit: Int)
    -> AsyncThrowingStream<[MessageWithAttachments], any Error>
  {
    database.observe { db in
      try MessageWithAttachments.fetchWindow(db, conversationId: conversationId, limit: limit)
    }
  }

  /// The message of `conversationId` that holds the attachment item `attachmentId`, with its
  /// items, or nil when there is none. The viewer reads this rather than the chat's window, so an
  /// item stays reachable however old its message is.
  public func getMessageHoldingAttachment(_ conversationId: String, attachmentId: String)
    -> AsyncThrowingStream<MessageWithAttachments?, any Error>
  {
    database.observe { db in
      try MessageWithAttachments.fetchHolding(
        db, conversationId: conversationId, attachmentId: attachmentId)
    }
  }

  /// How many messages of `conversationId` are newer than `messageId` in the display order
  /// (timestamp, then id): 0 for the newest. Nil when the conversation holds no such message, so a
  /// deleted original is told from the newest one.
  public func positionOf(conversationId: String, messageId: String) async throws -> Int? {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT CASE WHEN EXISTS (SELECT 1 FROM messages WHERE id = :messageId \
          AND conversation_id = :conversationId) \
          THEN (SELECT COUNT(*) FROM messages m WHERE m.conversation_id = :conversationId AND \
          (m.timestamp > (SELECT timestamp FROM messages WHERE id = :messageId) OR \
          (m.timestamp = (SELECT timestamp FROM messages WHERE id = :messageId) \
          AND m.id > :messageId))) \
          END
          """,
        arguments: ["conversationId": conversationId, "messageId": messageId])
    }
  }

  /// The time of the oldest message of `conversationId`, nil when it holds none.
  public func oldestMessageTime(conversationId: String) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT MIN(timestamp) FROM messages WHERE conversation_id = :conversationId",
        arguments: ["conversationId": conversationId])
    }
  }

  /// The id of the oldest message of `conversationId` from someone other than `currentUserId`
  /// that is not `READ`, and how many such messages there are: those the chat draws, so system
  /// notices and expired ones are left out, and a message deleted for everyone counts as its
  /// placeholder row. Nil when all are read.
  public func getUnreadAnchor(conversationId: String, currentUserId: String) async throws
    -> (id: String, count: Int)?
  {
    try await database.read { db in
      let unread = """
        FROM messages WHERE conversation_id = :conversationId AND sender_id <> :currentUserId \
        AND status <> 'READ' AND type <> 'SYSTEM' \
        AND (expires_at IS NULL OR expires_at > \(Self.sqlNowMs))
        """
      let arguments: StatementArguments = [
        "conversationId": conversationId, "currentUserId": currentUserId,
      ]
      guard
        let id = try String.fetchOne(
          db, sql: "SELECT id \(unread) ORDER BY timestamp ASC, id ASC LIMIT 1",
          arguments: arguments)
      else { return nil }
      let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(unread)", arguments: arguments)
      return (id, count ?? 1)
    }
  }

  /// One page of the text a search can match, oldest first, starting after the message at
  /// (`afterTimestamp`, `afterId`): id, content and timestamp, with no attachment items. System
  /// notices are left out. A keyset page, so a long history is scanned in bounded steps, and it
  /// reads the `(conversation_id, timestamp, id)` index in order, so no sort runs.
  public func getSearchablePage(
    conversationId: String, afterTimestamp: Int64, afterId: String, limit: Int
  ) async throws -> [SearchableMessageRow] {
    try await database.read { db in
      try SearchableMessageRow.fetchAll(
        db, sql: Self.searchablePageSQL,
        arguments: [
          "conversationId": conversationId, "afterTimestamp": afterTimestamp,
          "afterId": afterId, "limit": limit,
        ])
    }
  }

  /// The statement of `getSearchablePage(conversationId:afterTimestamp:afterId:limit:)`.
  static let searchablePageSQL = """
    SELECT id, content, timestamp FROM messages WHERE conversation_id = :conversationId \
    AND type != 'SYSTEM' AND deleted_at IS NULL \
    AND (expires_at IS NULL OR expires_at > \(Self.sqlNowMs)) \
    AND (timestamp > :afterTimestamp OR (timestamp = :afterTimestamp AND id > :afterId)) \
    ORDER BY timestamp ASC, id ASC LIMIT :limit
    """

  /// The messages of `conversationId` that carry one of `wireIds`, as (local id, wire sender, wire
  /// id). A quote names an original by the DID it travelled under and its wire id, and one older
  /// than the chat's window is told from a deleted one by this; the caller matches the sender,
  /// since two senders may hold the same wire id.
  public func resolveWireIds(conversationId: String, wireIds: [String]) async throws
    -> [MessageRefRow]
  {
    try await database.read { db in
      let list = SQLListParameter("wireIds", wireIds)
      return try MessageRefRow.fetchAll(
        db,
        sql: """
          SELECT id, wire_sender_id AS senderId, wire_id AS wireId FROM messages \
          WHERE conversation_id = :conversationId AND wire_id IN (\(list.placeholders))
          """,
        arguments: ["conversationId": conversationId] &+ list.arguments)
    }
  }

  /// The wire ids of every message stored in `conversationId` under `authorDid`: the ids a
  /// `message-delete` frame of that author could name.
  public func getWireIdsBy(conversationId: String, authorDid: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT wire_id FROM messages \
          WHERE conversation_id = :conversationId AND wire_sender_id = :authorDid
          """,
        arguments: ["conversationId": conversationId, "authorDid": authorDid])
    }
  }

  /// The blob ids of the items of our own messages in `conversationId` (a message of ours travels
  /// under its local id), the blobs a delete of the conversation asks the mediator to drop: those
  /// the account the chat runs on may ask for (`AttachmentStore.deletableBlob`).
  public func getOwnBlobIds(conversationId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT blob_id FROM attachments WHERE message_id IN \
          (SELECT id FROM messages WHERE conversation_id = :conversationId AND wire_id = id) \
          AND \(AttachmentStore.deletableBlob)
          """,
        arguments: ["conversationId": conversationId])
    }
  }

  /// When the newest message of `senderDid` that `conversationId` still holds was sent.
  public func lastMessageAt(conversationId: String, senderDid: String) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT MAX(timestamp) FROM messages WHERE conversation_id = :conversationId \
          AND sender_id = :senderDid
          """,
        arguments: ["conversationId": conversationId, "senderDid": senderDid])
    }
  }

  /// The message with the local id `messageId`, or nil. Never with a value read from a frame:
  /// that is `findBySenderAndWireId(senderDid:wireId:)`.
  public func getMessageById(_ messageId: String) async throws -> MessageRecord? {
    try await database.read { db in
      try MessageRecord.fetchOne(
        db, sql: "SELECT * FROM messages WHERE id = :messageId",
        arguments: ["messageId": messageId])
    }
  }

  /// The message that travelled under `senderDid` with `wireId`, the identity a frame's id names;
  /// nil when there is none. Matches `wire_sender_id`, which `reassignSender(...)` never moves, so
  /// a peer's reference to one of our messages from before we joined a group again still finds it
  /// by the DID it was sent from. `reassignWireSender(...)` moves it, for a whistle organisation's
  /// new thread DID.
  public func findBySenderAndWireId(senderDid: String, wireId: String) async throws
    -> MessageRecord?
  {
    try await database.read { db in
      try MessageRecord.fetchOne(
        db,
        sql: "SELECT * FROM messages WHERE wire_sender_id = :senderDid AND wire_id = :wireId",
        arguments: ["senderDid": senderDid, "wireId": wireId])
    }
  }

  /// The newest message of `conversationId`, for the conversation list, or nil. A system line (a
  /// code, not text) is never the preview, and neither is a deleted message or one whose time has
  /// run out and that the sweep has not removed yet.
  public func getLatestMessageForConversation(_ conversationId: String) async throws
    -> MessageRecord?
  {
    try await database.read { db in
      try MessageRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM messages WHERE conversation_id = :conversationId AND type <> 'SYSTEM' \
          AND deleted_at IS NULL AND status <> 'SCHEDULED' \
          AND (expires_at IS NULL OR expires_at > \(Self.sqlNowMs)) \
          ORDER BY timestamp DESC LIMIT 1
          """,
        arguments: ["conversationId": conversationId])
    }
  }

  /// Sets the status of `messageId`, a `MessageStatus` name. A message with a lifetime whose clock
  /// has not started starts it when it reaches `SENT`, `DELIVERED` or `READ`: ours at the send,
  /// which a delivery receipt that beat the send's own settle also is, and a received one when it
  /// is read.
  public func updateMessageStatus(messageId: String, status: String) async throws {
    try await execute(
      """
      UPDATE messages SET status = :status, \
      sent_at = CASE WHEN :status = 'SENT' OR (:status IN ('DELIVERED', 'READ') AND sent_at IS NULL) \
      THEN \(Self.sqlNowMs) ELSE sent_at END, expires_at = CASE WHEN expires_at IS NULL \
      AND ttl_secs IS NOT NULL AND :status IN ('SENT', 'DELIVERED', 'READ') \
      THEN \(Self.sqlNowMs) + ttl_secs * 1000 ELSE expires_at END WHERE id = :messageId
      """,
      ["messageId": messageId, "status": status])
  }

  /// Moves `messageId` to `to` only while its status is one of `from`, a compare-and-set in one
  /// statement.
  ///
  /// The send path and the `delivered` receipt path both write the same row. Guarding each write
  /// with the status it expects lets a receipt that lands mid-send stick: the send path settles
  /// only from `SENDING`, so it finds a `DELIVERED` row already past it and leaves it there
  /// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet").
  ///
  /// - Returns: The number of rows moved: 1 when the row was in one of `from`, 0 when it was in
  ///   another status or does not exist.
  public func transitionStatus(messageId: String, from: [String], to: String) async throws -> Int {
    try await database.write { db in
      let statuses = SQLListParameter("from", from)
      try db.execute(
        sql: """
          UPDATE messages SET status = :to, scheduled_at = NULL, \
          sent_at = CASE WHEN :to = 'SENT' OR (:to IN ('DELIVERED', 'READ') AND sent_at IS NULL) \
          THEN \(Self.sqlNowMs) ELSE sent_at END, \
          expires_at = CASE WHEN expires_at IS NULL \
          AND ttl_secs IS NOT NULL AND :to IN ('SENT', 'DELIVERED') \
          THEN \(Self.sqlNowMs) + ttl_secs * 1000 ELSE expires_at END WHERE id = :messageId \
          AND status IN (\(statuses.placeholders))
          """,
        arguments: ["messageId": messageId, "to": to] &+ statuses.arguments)
      return db.changesCount
    }
  }

  /// The number of messages of `conversationId` that are not `READ` and that `currentUserId` did
  /// not send. Read is local only: it is never sent back to the sender.
  public func getUnreadMessageCount(conversationId: String, currentUserId: String) async throws
    -> Int
  {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) FROM messages WHERE conversation_id = :conversationId \
          AND status <> 'READ' AND sender_id <> :currentUserId AND deleted_at IS NULL
          """,
        arguments: ["conversationId": conversationId, "currentUserId": currentUserId]) ?? 0
    }
  }

  /// Marks every message from someone else in `conversationId` read, whatever its age, and
  /// returns how many it marked. Opening a chat does this, so the unread count does not depend on
  /// how many messages the chat window holds. It starts the clock of every one of them that has a
  /// lifetime and no clock yet.
  ///
  /// With `until`, only the messages written at or before it and those `named`, and their clocks
  /// start at `until`: another device of the account read the chat then (navia's
  /// `docs/protocol.md`, 7.7). It names them because their time here can be later than that.
  public func markIncomingAsRead(
    conversationId: String, currentUserId: String, until: Int64? = nil, named: [String] = []
  ) async throws -> Int {
    try await database.write { db in
      var arguments: StatementArguments = [
        "conversationId": conversationId, "currentUserId": currentUserId,
      ]
      var start = Self.sqlNowMs
      var bound = ""
      if let until {
        arguments += ["until": until]
        start = ":until"
        bound = " AND timestamp <= :until"
        if !named.isEmpty {
          let list = SQLListParameter("named", named)
          arguments = arguments &+ list.arguments
          bound = " AND (timestamp <= :until OR id IN (\(list.placeholders)))"
        }
      }
      try db.execute(
        sql: """
          UPDATE messages SET status = 'READ', expires_at = CASE WHEN expires_at IS NULL \
          AND ttl_secs IS NOT NULL THEN \(start) + ttl_secs * 1000 \
          ELSE expires_at END WHERE conversation_id = :conversationId \
          AND sender_id <> :currentUserId AND status <> 'READ'\(bound)
          """,
        arguments: arguments)
      return db.changesCount
    }
  }

  /// The wire ids of the newest `limit` unread messages from others, the newest last.
  public func unreadIncomingWireIds(
    conversationId: String, currentUserId: String, limit: Int
  ) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT wire_id FROM messages WHERE conversation_id = :conversationId \
          AND sender_id <> :currentUserId AND status <> 'READ' AND type <> 'SYSTEM' \
          ORDER BY timestamp DESC, id DESC LIMIT :limit
          """,
        arguments: [
          "conversationId": conversationId, "currentUserId": currentUserId, "limit": limit,
        ]
      ).reversed()
    }
  }

  /// The message from someone else stamped nearest to `at`, no further from it than `within`.
  public func nearestIncoming(
    conversationId: String, currentUserId: String, at: Int64, within: Int64
  ) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db,
        sql: """
          SELECT id FROM messages WHERE conversation_id = :conversationId \
          AND sender_id <> :currentUserId AND type <> 'SYSTEM' \
          AND timestamp BETWEEN :at - :within AND :at + :within \
          ORDER BY ABS(timestamp - :at), timestamp LIMIT 1
          """,
        arguments: [
          "conversationId": conversationId, "currentUserId": currentUserId, "at": at,
          "within": within,
        ])
    }
  }

  /// Sets every message of `conversationId` to `read`, in lower case as Android's statement writes
  /// it, which is not a `MessageStatus` name (`MessageMapper` refuses it). Nothing calls it on
  /// Android.
  public func markConversationAsRead(_ conversationId: String) async throws {
    try await execute(
      """
      UPDATE messages SET status = 'read' WHERE conversation_id = :conversationId \
      AND status != 'read'
      """,
      ["conversationId": conversationId])
  }

  /// The messages whose content contains `searchQuery`, the newest first, the expired ones left
  /// out. `%` and `_` in the query are characters to find, not wildcards, and a letter matches its
  /// other case and its accents (`nyx_contains`, see `DatabaseFunction.nyxContains`).
  public func searchMessages(_ searchQuery: String) async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE nyx_contains(content, :searchQuery) \
          AND type <> 'SYSTEM' AND status <> 'SCHEDULED' AND deleted_at IS NULL \
          AND (expires_at IS NULL OR expires_at > \(Self.sqlNowMs)) \
          ORDER BY timestamp DESC
          """,
        arguments: ["searchQuery": searchQuery])
    }
  }

  /// Deletes every message of `conversationId`, when the conversation is deleted.
  public func deleteMessagesForConversation(_ conversationId: String) async throws {
    try await database.write { db in
      try SyncOutboxPurge.chat(conversationId, db)
      try db.execute(
        sql: "DELETE FROM messages WHERE conversation_id = :conversationId",
        arguments: ["conversationId": conversationId])
    }
  }

  /// Files every message of `fromConversationId` under `toConversationId`.
  ///
  /// A leftover `PENDING` direct conversation is folded into the one that went `ACTIVE` for the
  /// same peer this way, so a message routed into the leftover is kept rather than deleted with
  /// it. `toConversationId` must exist: the foreign key refuses the move otherwise. The items of
  /// the messages are refiled with them, in the same transaction, since `attachments` keeps a copy
  /// of its message's conversation (nyx-android's `moveAttachmentsToConversation`).
  ///
  /// - Returns: How many messages moved.
  public func moveMessagesToConversation(fromConversationId: String, toConversationId: String)
    async throws -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE attachments SET conversation_id = :toConversationId \
          WHERE conversation_id = :fromConversationId
          """,
        arguments: [
          "fromConversationId": fromConversationId, "toConversationId": toConversationId,
        ])
      // Their queued copies move with them, so that a later delete still finds them. A received
      // copy keeps naming the peer DID the folded chat had: a linked device that has not folded its
      // own rows drops it
      try db.execute(
        sql: """
          UPDATE sync_outbox SET conversation_id = :toConversationId, \
          body = json_set(body, '$.conv', :toConversationId) \
          WHERE conversation_id = :fromConversationId AND kind IN ('sent', 'recv')
          """,
        arguments: [
          "fromConversationId": fromConversationId, "toConversationId": toConversationId,
        ])
      try db.execute(
        sql: """
          UPDATE messages SET conversation_id = :toConversationId \
          WHERE conversation_id = :fromConversationId
          """,
        arguments: [
          "fromConversationId": fromConversationId, "toConversationId": toConversationId,
        ])
      return db.changesCount
    }
  }

  /// Files every message of `conversationId` sent from one of `fromSenderIds` under
  /// `toSenderId`.
  ///
  /// When we join a group we left again, our messages from before the leave were sent from the
  /// group DID we left from, and the new group DID is the one the conversation knows as ours.
  /// Only `sender_id`, who the message is attributed to here, moves; `wire_sender_id` stays the
  /// DID peers hold the message under.
  ///
  /// - Returns: How many messages changed.
  public func reassignSender(conversationId: String, fromSenderIds: [String], toSenderId: String)
    async throws -> Int
  {
    try await database.write { db in
      let senders = SQLListParameter("fromSenderIds", fromSenderIds)
      try db.execute(
        sql: """
          UPDATE messages SET sender_id = :toSenderId WHERE conversation_id = :conversationId \
          AND sender_id IN (\(senders.placeholders))
          """,
        arguments: ["conversationId": conversationId, "toSenderId": toSenderId]
          &+ senders.arguments)
      return db.changesCount
    }
  }

  /// Files every message of `conversationId` that travelled under `from` under `to`, in both
  /// columns: who the message is attributed to (`sender_id`) and the DID peers hold it under
  /// (`wire_sender_id`), which an inbound frame's dedupe and a reference to it read.
  ///
  /// Used when a whistle's organisation moves its thread to a new DID
  /// (`docs/protocols/whistles.md`, "Handshake messages"): what the organisation wrote under the
  /// old DID is the same thread's, and a resend of it from the new DID must find it stored.
  /// `reassignSender` leaves `wire_sender_id` alone on purpose, since a group rejoin keeps the DID
  /// peers know a message by; here the sender is the same party, so both move.
  ///
  /// - Returns: How many messages changed.
  public func reassignWireSender(conversationId: String, from: String, to: String) async throws
    -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE messages SET sender_id = :to, wire_sender_id = :to \
          WHERE conversation_id = :conversationId AND wire_sender_id = :from
          """,
        arguments: ["conversationId": conversationId, "from": from, "to": to])
      return db.changesCount
    }
  }

  /// When we last wrote in the chat from `ownDid`, since `since`, counting only what the mediator
  /// took; nil for never.
  public func lastSent(conversationId: String, from ownDid: String, since: Int64) async throws
    -> Int64?
  {
    try await database.read { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT MAX(timestamp) FROM messages WHERE conversation_id = :conversationId \
          AND wire_sender_id = :ownDid AND status IN ('SENT', 'DELIVERED', 'READ') \
          AND timestamp >= :since
          """,
        arguments: ["conversationId": conversationId, "ownDid": ownDid, "since": since])
    }
  }

  /// The messages that failed to send, the newest first, for the outbox to retry.
  ///
  /// A `CLOSED` conversation is left out: a closed whistle and a group we left take no new
  /// messages, so their unsent messages stay `FAILED` rather than being replayed on every
  /// reconnect only to be refused again. So is a group message older than our membership of its
  /// group, one that failed before we left a group we have since joined again: it was written for
  /// the members of back then, and replaying it would send it to the group as it is now,
  /// newcomers included.
  ///
  /// A deleted message is left out as well, here and in the replay queries below: its content is
  /// gone, and its peers are told to remove it by the control outbox instead.
  public func getSendingMessages(conversationId: String) async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE conversation_id = ? AND status = 'SENDING' \
          AND scheduled_at IS NULL AND deleted_at IS NULL ORDER BY timestamp, rowid
          """,
        arguments: [conversationId])
    }
  }

  public func getFailedMessages() async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE status = 'FAILED' AND scheduled_at IS NULL \
          AND deleted_at IS NULL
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

  // MARK: - Statement parts

  /// The wall clock in epoch milliseconds, as SQLite reads it, for the statements that start a
  /// message's countdown in the same write that moves its status: a send that settles and a chat
  /// that is read. Whole seconds, which a lifetime of at least 30 s does not notice.
  static let sqlNowMs = "(CAST(strftime('%s', 'now') AS INTEGER) * 1000)"

  /// The transfer states of an item that is on its way: a message holding one is not removed by
  /// the expiry sweep until the transfer ends.
  static let inTransfer = "('PREPARING', 'ENCRYPTED', 'UPLOADING', 'DOWNLOADING')"

  /// A view-once message that was opened and still holds an item, none of them downloading. Reads
  /// the `messages` row it is used under.
  static let viewOnceOpenedWithItems = """
    view_once = 1 AND viewed_at IS NOT NULL \
    AND EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id) \
    AND NOT EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id \
    AND attachments.transfer_state = 'DOWNLOADING')
    """

  /// A view-once message of ours of a direct or group chat that the mediator took, whose items are
  /// all uploaded and with no recipient copy owed or waiting for a session. Reads the `messages`
  /// row it is used under.
  static let viewOnceSentAndDone = """
    view_once = 1 AND status IN ('SENT', 'DELIVERED') \
    AND conversation_id IN (SELECT id FROM conversations WHERE type IN ('DIRECT', 'GROUP')) \
    AND EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id) \
    AND NOT EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id \
    AND attachments.transfer_state <> 'UPLOADED') \
    AND \(noOwedRecipient) \
    AND NOT EXISTS (SELECT 1 FROM message_recipients \
    WHERE message_recipients.message_id = messages.id \
    AND message_recipients.status = 'AWAITING_SESSION')
    """

  /// No recipient copy of the message is still owed: a group message's `SENDING`, `FAILED` or
  /// `AWAITING_SESSION` row is a copy to come.
  static let noOwedRecipient = """
    NOT EXISTS (SELECT 1 FROM message_recipients \
    WHERE message_recipients.message_id = messages.id \
    AND message_recipients.status IN ('SENDING', 'FAILED', 'AWAITING_SESSION'))
    """

  /// An item of a whistle source's own that the organisation can still fetch, so its blob may
  /// still be owed a delete on the mediator: uploaded, no fetch report yet (`NONE` is none), and
  /// within what the mediator keeps (`blobRetention` from the upload, or from the message when no
  /// upload time is kept) at `:now`. A refused, expired or corrupt report ends it, and so does the
  /// blob's age: no fetch or blob delete can follow, so nothing is left to keep the row for. Reads
  /// the `attachments` and `messages` rows it is used under.
  static let whistleBlobFetchable = """
    attachments.transfer_state = 'UPLOADED' \
    AND (attachments.peer_fetch_state IS NULL OR attachments.peer_fetch_state = 'NONE') \
    AND COALESCE(attachments.uploaded_at, messages.timestamp) \
    > :now - \(AppConstants.Attachments.blobRetention.wholeMilliseconds) \
    AND messages.conversation_id IN (SELECT id FROM conversations WHERE type = 'WHISTLE')
    """

  /// The message holds no whistle source's own item the organisation can still fetch
  /// (`whistleBlobFetchable`): the row is what the delete is owed from, and an item the org has not
  /// fetched yet is the source's only way to take it back.
  static let noFetchableWhistleSourceItem = """
    NOT EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id \
    AND \(whistleBlobFetchable))
    """

  /// The messages a clear takes: not one still sending or scheduled (a message that waits for its
  /// time is not history: the clear leaves it to be sent or deleted from its own menu), not a
  /// failed one with items (the clear
  /// cancels those, which deletes their uploaded blobs), not one with a recipient copy still
  /// owed, not one with an item whose whistle blob is still owed a delete on the mediator
  /// (deleting the row would lose the debt), and not a whistle source's own item the organisation
  /// can still fetch (`whistleBlobFetchable`).
  static let clearableMessage = """
    status NOT IN ('SENDING', 'SCHEDULED') AND \(noOwedRecipient) \
    AND NOT (status = 'FAILED' AND EXISTS \
    (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id)) \
    AND NOT EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id \
    AND attachments.peer_delete_state = 'PENDING') \
    AND \(noFetchableWhistleSourceItem)
    """

  /// The messages auto-delete takes: older than `:before`, and none of
  /// - a message sending, scheduled or failed, with a recipient copy still owed, or with an item in transfer
  ///   or failed;
  /// - a `PENDING` whistle's messages, or a message whose whistle blob is owed a delete on the
  ///   mediator;
  /// - a whistle source's own item the organisation can still fetch (`whistleBlobFetchable`), as
  ///   a clear keeps it;
  /// - a `SYSTEM` message, which carries group and roster state the chat shows.
  static let autoDeletableMessage = """
    timestamp < :before AND status NOT IN ('SENDING', 'FAILED', 'SCHEDULED') \
    AND type <> 'SYSTEM' \
    AND \(noOwedRecipient) \
    AND conversation_id NOT IN (SELECT id FROM conversations WHERE status = 'PENDING') \
    AND NOT EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id AND \
    (attachments.transfer_state IN \
    ('PREPARING', 'ENCRYPTED', 'UPLOADING', 'DOWNLOADING', 'FAILED', 'EXPIRED_BEFORE_SENDING') \
    OR attachments.peer_delete_state = 'PENDING')) \
    AND \(noFetchableWhistleSourceItem)
    """

  // MARK: - Statements

  /// Runs the write `sql` with `arguments`.
  func execute(_ sql: String, _ arguments: StatementArguments) async throws {
    try await database.write { db in try db.execute(sql: sql, arguments: arguments) }
  }

  /// Runs the write `sql` with `arguments` and returns how many rows it changed.
  func change(_ sql: String, _ arguments: StatementArguments) async throws -> Int {
    try await database.write { db in
      try db.execute(sql: sql, arguments: arguments)
      return db.changesCount
    }
  }
}

/// A message's local id with its identity, `senderId` being the wire sender: nyx-android's
/// `MessageRefRow`. A description names nothing: the DIDs and ids are the metadata this app
/// protects.
public struct MessageRefRow: Sendable, Hashable, Decodable, FetchableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public var id: String
  public var senderId: String
  public var wireId: String

  public var description: String { "MessageRefRow(redacted)" }
  public var debugDescription: String { description }
}

/// What a search reads of a message.
public struct SearchableMessageRow: Sendable, Hashable, Decodable, FetchableRecord {
  public var id: String
  public var content: String
  public var timestamp: Int64

  public init(id: String, content: String, timestamp: Int64) {
    self.id = id
    self.content = content
    self.timestamp = timestamp
  }
}
