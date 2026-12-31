import GRDB

/// The `attachments` and `attachment_previews` tables of the encrypted database
/// (`docs/protocols/attachments.md`, "On the device"): nyx-android's `AttachmentDao`
/// (`data/local/database/dao/AttachmentDao.kt`), one method per DAO method, with its SQL.
///
/// Rows go with their message: deleting a message, or a conversation through its messages, deletes
/// its items and their previews by the foreign keys. The message list reads items through
/// `MessageStore.getMessagesWithAttachmentsForConversationWindow(_:limit:)`, which leaves the key
/// columns out.
public struct AttachmentStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Inserts new items, in one transaction. Their message must exist, and each (message, item
  /// index) takes one row: a second row for the same position fails, and so does an id that is
  /// already taken (`INSERT`, Room's `ABORT`), and then none of `attachments` is written.
  public func insertAttachments(_ attachments: [AttachmentRecord]) async throws {
    try await database.write { db in
      for attachment in attachments { try attachment.insert(db) }
    }
  }

  /// Writes an item's preview, replacing the one it had (`INSERT OR REPLACE`). Its item must
  /// exist.
  public func insertPreview(_ preview: AttachmentPreviewRecord) async throws {
    try await database.write { db in try preview.insert(db, onConflict: .replace) }
  }

  /// One item, key columns included, or nil when there is none with `attachmentId`.
  public func getAttachment(_ attachmentId: String) async throws -> AttachmentRecord? {
    try await database.read { db in
      try AttachmentRecord.fetchOne(
        db, sql: "SELECT * FROM attachments WHERE id = :attachmentId",
        arguments: ["attachmentId": attachmentId])
    }
  }

  /// The items of `messageId`, key columns included, in item order.
  public func getAttachmentsForMessage(_ messageId: String) async throws -> [AttachmentRecord] {
    try await database.read { db in
      try AttachmentRecord.fetchAll(
        db,
        sql: "SELECT * FROM attachments WHERE message_id = :messageId ORDER BY item_index ASC",
        arguments: ["messageId": messageId])
    }
  }

  /// Whether the account a chat runs on now may ask the mediator to delete an item's blob: not one
  /// another account uploaded, before the chat moved onto its mailbox or back off one
  /// (`MailboxStore` marks those `DONE`; the time of the move also tells them for a move made
  /// before there was a mark).
  static let deletableBlob = """
    attachments.blob_id IS NOT NULL AND attachments.peer_delete_state IS NOT 'DONE' \
    AND attachments.message_timestamp > IFNULL((SELECT MAX(confirmed_at) FROM mailboxes \
    WHERE mailboxes.conversation = attachments.conversation_id AND mailboxes.state = 'active' \
    AND mailboxes.moves_to IS NULL), 0)
    """

  /// The blobs of `messageId`'s items that the account its chat runs on may ask to delete
  /// (`deletableBlob`), in item order.
  public func getDeletableBlobIds(messageId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT blob_id FROM attachments WHERE message_id = :messageId \
          AND \(Self.deletableBlob) ORDER BY item_index ASC
          """,
        arguments: ["messageId": messageId])
    }
  }

  /// The preview of `attachmentId`, or nil when it has none.
  public func getPreview(_ attachmentId: String) async throws -> AttachmentPreviewRecord? {
    try await database.read { db in
      try AttachmentPreviewRecord.fetchOne(
        db, sql: "SELECT * FROM attachment_previews WHERE attachment_id = :attachmentId",
        arguments: ["attachmentId": attachmentId])
    }
  }

  /// Every file name a row references under the attachments directory: an item's own file, and
  /// the copy an item is encrypted again from, which its `source_uri` names until then
  /// (`docs/protocols/attachments.md`, "Lifetimes"). A picked source is a URI, with a scheme and so
  /// a `:`, and names no file there. The orphan sweep deletes every other file there that no voice
  /// draft holds.
  public func getLocalFileNames() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT local_file FROM attachments WHERE local_file IS NOT NULL \
          UNION ALL SELECT source_uri FROM attachments WHERE source_uri IS NOT NULL \
          AND source_uri NOT LIKE '%:%'
          """)
    }
  }

  /// The file names the items of `conversationId`'s messages reference, as `getLocalFileNames()`
  /// reads them, for deleting them with it.
  public func getLocalFileNamesForConversation(_ conversationId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT local_file FROM attachments WHERE local_file IS NOT NULL \
          AND message_id IN (SELECT id FROM messages WHERE conversation_id = :conversationId) \
          UNION ALL SELECT source_uri FROM attachments WHERE source_uri IS NOT NULL \
          AND source_uri NOT LIKE '%:%' \
          AND message_id IN (SELECT id FROM messages WHERE conversation_id = :conversationId)
          """,
        arguments: ["conversationId": conversationId])
    }
  }

  /// The picked sources the items of `conversationId` are still to be encrypted from: URIs, with a
  /// scheme and so a `:`, unlike this device's own copy. Encryption clears `source_uri`. A source
  /// an item of another chat is still to be read from, as of a share to several, is not one.
  public func getPickedSourcesForConversation(_ conversationId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT source_uri FROM attachments WHERE source_uri IS NOT NULL \
          AND source_uri LIKE '%:%' \
          AND message_id IN (SELECT id FROM messages WHERE conversation_id = :conversationId) \
          AND source_uri NOT IN (SELECT source_uri FROM attachments WHERE source_uri IS NOT NULL \
          AND message_id NOT IN (SELECT id FROM messages WHERE conversation_id = :conversationId))
          """,
        arguments: ["conversationId": conversationId])
    }
  }

  /// The `PREPARING` items still to be read from the picked source `sourceUri` as a `kind`, of
  /// messages that are sending or scheduled: the other chats of one share.
  public func getPreparingFrom(_ sourceUri: String, kind: String) async throws -> [AttachmentRecord]
  {
    try await database.read { db in
      try AttachmentRecord.fetchAll(
        db,
        sql: """
          SELECT attachments.* FROM attachments INNER JOIN messages \
          ON messages.id = attachments.message_id \
          WHERE attachments.source_uri = :sourceUri AND attachments.kind = :kind \
          AND attachments.transfer_state = 'PREPARING' AND messages.status IN ('SENDING', 'SCHEDULED') \
          ORDER BY messages.timestamp ASC, attachments.message_id ASC
          """,
        arguments: ["sourceUri": sourceUri, "kind": kind])
    }
  }

  /// Whether an item, in whatever state, is still to be read from `sourceUri`.
  public func isSourceNamed(_ sourceUri: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS(SELECT 1 FROM attachments WHERE source_uri = :sourceUri)",
        arguments: ["sourceUri": sourceUri]) ?? false
    }
  }

  /// How many items `messageId` has: none for a text message.
  public func countForMessage(_ messageId: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM attachments WHERE message_id = :messageId",
        arguments: ["messageId": messageId]) ?? 0
    }
  }

  /// The items in one of `states` of every `SENDING` message, the transfer queue
  /// (`docs/protocols/attachments.md`, "On the device"): the oldest message first, each message's
  /// items in item order.
  public func getItemsOfSendingMessages(states: [String]) async throws -> [AttachmentRecord] {
    try await database.read { db in
      let list = SQLListParameter("states", states)
      return try AttachmentRecord.fetchAll(
        db,
        sql: """
          SELECT attachments.* FROM attachments INNER JOIN messages \
          ON messages.id = attachments.message_id \
          WHERE messages.status = 'SENDING' AND attachments.transfer_state IN (\(list.placeholders)) \
          ORDER BY messages.timestamp ASC, attachments.message_id ASC, attachments.item_index ASC
          """,
        arguments: list.arguments)
    }
  }

  /// The items in one of `states` of every `SCHEDULED` message, the oldest first, each message's
  /// items in item order: what the preparation reads of a message that waits for its time. A
  /// scheduled message's items are prepared and kept, never uploaded; its send moves it to
  /// `SENDING`, where `getItemsOfSendingMessages(states:)` takes them.
  public func getItemsOfScheduledMessages(states: [String]) async throws -> [AttachmentRecord] {
    try await database.read { db in
      let list = SQLListParameter("states", states)
      return try AttachmentRecord.fetchAll(
        db,
        sql: """
          SELECT attachments.* FROM attachments INNER JOIN messages \
          ON messages.id = attachments.message_id \
          WHERE messages.status = 'SCHEDULED' AND attachments.transfer_state IN (\(list.placeholders)) \
          ORDER BY messages.timestamp ASC, attachments.message_id ASC, attachments.item_index ASC
          """,
        arguments: list.arguments)
    }
  }

  /// The items in one of `states`, whatever their message's status: the oldest message first, each
  /// message's items in item order. The receiver's download queue (`docs/protocols/attachments.md`,
  /// "On the device").
  public func getItemsInStates(states: [String]) async throws -> [AttachmentRecord] {
    try await database.read { db in
      let list = SQLListParameter("states", states)
      return try AttachmentRecord.fetchAll(
        db,
        sql: """
          SELECT attachments.* FROM attachments INNER JOIN messages \
          ON messages.id = attachments.message_id \
          WHERE attachments.transfer_state IN (\(list.placeholders)) \
          ORDER BY messages.timestamp ASC, attachments.message_id ASC, attachments.item_index ASC
          """,
        arguments: list.arguments)
    }
  }

  /// The ids of the `FAILED` messages with an item in one of `states` whose blob was uploaded at
  /// or before `uploadedBefore`, by the local clock, each once: the outbox replays these past their
  /// window (`docs/protocols/attachments.md`, "Lifetimes").
  public func getFailedMessagesUploadedBefore(uploadedBefore: Int64, states: [String])
    async throws -> [String]
  {
    try await database.read { db in
      let list = SQLListParameter("states", states)
      return try String.fetchAll(
        db,
        sql: """
          SELECT DISTINCT attachments.message_id FROM attachments INNER JOIN messages \
          ON messages.id = attachments.message_id \
          WHERE messages.status = 'FAILED' AND attachments.transfer_state IN (\(list.placeholders)) \
          AND attachments.blob_id IS NOT NULL \
          AND attachments.uploaded_at IS NOT NULL AND attachments.uploaded_at <= :uploadedBefore
          """,
        arguments: ["uploadedBefore": uploadedBefore] &+ list.arguments)
    }
  }

  /// Deletes the previews of `messageId`'s items, and returns how many went;
  /// `deleteForMessage(_:)` would take them by the foreign key as well.
  public func deletePreviewsForMessage(_ messageId: String) async throws -> Int {
    try await change(
      """
      DELETE FROM attachment_previews WHERE attachment_id IN \
      (SELECT id FROM attachments WHERE message_id = :messageId)
      """,
      ["messageId": messageId])
  }

  /// Deletes `messageId`'s items and keeps the message; returns how many went.
  public func deleteForMessage(_ messageId: String) async throws -> Int {
    try await change(
      "DELETE FROM attachments WHERE message_id = :messageId", ["messageId": messageId])
  }

  /// The items of `blobId` in one of `states`, other than `excludedId`: what this device already
  /// holds of a blob.
  public func getItemsOfBlob(blobId: String, states: [String], excludedId: String) async throws
    -> [AttachmentRecord]
  {
    try await database.read { db in
      let list = SQLListParameter("states", states)
      return try AttachmentRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM attachments WHERE blob_id = :blobId \
          AND transfer_state IN (\(list.placeholders)) AND id != :excludedId
          """,
        arguments: ["blobId": blobId, "excludedId": excludedId] &+ list.arguments)
    }
  }

  /// Writes the item's row as `attachment` now is, and returns how many rows changed: 0 when the
  /// row was deleted meanwhile, which stays deleted.
  public func updateAttachment(_ attachment: AttachmentRecord) async throws -> Int {
    try await database.write { db in try attachment.updateRow(db) }
  }

  /// Moves `messageId`'s items in one of `from` to `to`, by compare-and-set; returns how many
  /// moved.
  public func transitionItems(messageId: String, from: [String], to: String) async throws -> Int {
    try await database.write { db in
      let list = SQLListParameter("from", from)
      try db.execute(
        sql: """
          UPDATE attachments SET transfer_state = :to WHERE message_id = :messageId \
          AND transfer_state IN (\(list.placeholders))
          """,
        arguments: ["messageId": messageId, "to": to] &+ list.arguments)
      return db.changesCount
    }
  }

  /// Moves the item `attachmentId` from one of `from` to `to`, by compare-and-set; returns 1 when
  /// it moved.
  public func transitionItem(attachmentId: String, from: [String], to: String) async throws -> Int {
    try await database.write { db in
      let list = SQLListParameter("from", from)
      try db.execute(
        sql: """
          UPDATE attachments SET transfer_state = :to WHERE id = :attachmentId \
          AND transfer_state IN (\(list.placeholders))
          """,
        arguments: ["attachmentId": attachmentId, "to": to] &+ list.arguments)
      return db.changesCount
    }
  }

  /// Records what the organisation's gateway reported for item `itemIndex` of `messageId`
  /// (`fetch-status`, `docs/protocols/attachments.md`, "`delivered` and `fetch-status`"), once:
  /// only an item with no report yet moves, so a repeat changes nothing. An item that moves to
  /// `FETCHED` with a blob id has its blob marked for deletion (`peer_delete_state` `PENDING`) in
  /// the same statement. Returns 1 when it moved.
  public func setPeerFetchState(messageId: String, itemIndex: Int, state: String) async throws
    -> Int
  {
    try await change(
      """
      UPDATE attachments SET peer_fetch_state = :state, \
      peer_delete_state = CASE WHEN :state = 'FETCHED' AND blob_id IS NOT NULL THEN 'PENDING' \
      ELSE peer_delete_state END \
      WHERE message_id = :messageId AND item_index = :itemIndex \
      AND (peer_fetch_state IS NULL OR peer_fetch_state = 'NONE')
      """,
      ["messageId": messageId, "itemIndex": itemIndex, "state": state])
  }

  /// The items whose `peer_delete_state` is `state`, the oldest message first, each message's
  /// items in item order.
  public func getItemsInDeleteState(_ state: String) async throws -> [AttachmentRecord] {
    try await database.read { db in
      try AttachmentRecord.fetchAll(
        db,
        sql: """
          SELECT attachments.* FROM attachments INNER JOIN messages \
          ON messages.id = attachments.message_id \
          WHERE attachments.peer_delete_state = :state \
          ORDER BY messages.timestamp ASC, attachments.message_id ASC, attachments.item_index ASC
          """,
        arguments: ["state": state])
    }
  }

  /// Moves `attachmentId`'s `peer_delete_state` from `from` to `to`, by compare-and-set; returns 1
  /// when it moved.
  public func transitionDeleteState(attachmentId: String, from: String, to: String) async throws
    -> Int
  {
    try await change(
      """
      UPDATE attachments SET peer_delete_state = :to WHERE id = :attachmentId \
      AND peer_delete_state = :from
      """,
      ["attachmentId": attachmentId, "from": from, "to": to])
  }

  /// Whether `senderDid` has an item of `kind` in `conversationId`, in any state.
  public func hasItemOfKindFrom(conversationId: String, senderDid: String, kind: String)
    async throws -> Bool
  {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS(SELECT 1 FROM attachments INNER JOIN messages \
          ON messages.id = attachments.message_id \
          WHERE messages.conversation_id = :conversationId AND messages.sender_id = :senderDid \
          AND attachments.kind = :kind)
          """,
        arguments: ["conversationId": conversationId, "senderDid": senderDid, "kind": kind])
        ?? false
    }
  }

  /// Every local file an item names, with the conversation of its message, for what each chat
  /// takes on disk. The ciphertext's real length is read from the file, not from `padded_size`,
  /// which leaves out the envelope and a `.part`.
  public func getLocalFilesByConversation() async throws -> [ConversationFileRow] {
    try await database.read { db in
      try ConversationFileRow.fetchAll(
        db,
        sql: """
          SELECT messages.conversation_id AS conversationId, \
          attachments.local_file AS localFile FROM attachments \
          INNER JOIN messages ON messages.id = attachments.message_id \
          WHERE attachments.local_file IS NOT NULL
          """)
    }
  }

  /// The finished items of messages sent or received before `before` (of `conversationId` only,
  /// when it is not nil) whose files can be taken off the phone: they are in one of `states`
  /// (`fetchable` says whether the blob id, key and digest are kept to fetch them again, which a
  /// note to self never has), and no whistle blob
  /// is still owed a delete on the mediator (`peer_delete_state` `PENDING`). Items of a message
  /// still sending or failed, or with a recipient copy still owed, stay, and so does a whistle
  /// source's own item the organisation can still fetch at `now`
  /// (`MessageStore.whistleBlobFetchable`): moving it to `EXPIRED` would take away the state that
  /// a clear keeps the row by (`MessageStore.clearableMessage`).
  public func getRemovableMedia(
    before: Int64, states: [String], conversationId: String?, now: Int64
  ) async throws -> [RemovableMediaRow] {
    try await database.read { db in
      let list = SQLListParameter("states", states)
      return try RemovableMediaRow.fetchAll(
        db,
        sql: """
          SELECT attachments.id AS id, attachments.local_file AS localFile, \
          attachments.transfer_state AS transferState, attachments.uploaded_at AS uploadedAt, \
          (attachments.blob_id IS NOT NULL AND attachments.blob_key IS NOT NULL \
          AND attachments.digest IS NOT NULL) AS fetchable, \
          messages.timestamp AS messageTimestamp \
          FROM attachments INNER JOIN messages ON messages.id = attachments.message_id \
          WHERE attachments.local_file IS NOT NULL \
          AND attachments.transfer_state IN (\(list.placeholders)) \
          AND (attachments.peer_delete_state IS NULL OR attachments.peer_delete_state <> 'PENDING') \
          AND NOT (\(MessageStore.whistleBlobFetchable)) \
          AND messages.timestamp < :before \
          AND messages.status NOT IN ('SENDING', 'FAILED', 'SCHEDULED') \
          AND NOT EXISTS (SELECT 1 FROM message_recipients \
          WHERE message_recipients.message_id = messages.id \
          AND message_recipients.status IN ('SENDING', 'FAILED', 'AWAITING_SESSION')) \
          AND (:conversationId IS NULL OR messages.conversation_id = :conversationId)
          """,
        arguments: ["before": before, "conversationId": conversationId, "now": now]
          &+ list.arguments)
    }
  }

  /// Takes `attachmentId`'s file out of its row and moves the item to `to`: `REMOTE` for a
  /// received item the mediator still holds, so a tap downloads it again (the blob key stays), and
  /// `EXPIRED` ("no longer available") for the rest. By compare-and-set on the file name and the
  /// state, so an item that moved meanwhile is left alone. Returns 1 when it moved.
  /// `dropBlob` also clears the blob id, for an item with nothing to fetch again.
  public func markMediaRemoved(
    attachmentId: String, localFile: String, from: [String], to: String, dropBlob: Bool = false
  ) async throws -> Int {
    try await database.write { db in
      let list = SQLListParameter("from", from)
      try db.execute(
        sql: """
          UPDATE attachments SET transfer_state = :to, local_file = NULL, transferred_bytes = 0, \
          blob_id = CASE WHEN :dropBlob THEN NULL ELSE blob_id END \
          WHERE id = :attachmentId AND local_file = :localFile \
          AND transfer_state IN (\(list.placeholders))
          """,
        arguments: [
          "attachmentId": attachmentId, "localFile": localFile, "to": to, "dropBlob": dropBlob,
        ] &+ list.arguments)
      return db.changesCount
    }
  }

  // MARK: - Media screen

  /// Whether the bytes sniffed as the type an `attachments` row names still fit the kind it
  /// claims: the SQL form of `fitsKind` (`AttachmentUi.swift`), true while nothing was sniffed. An
  /// item that does not fit is shown as a file card, so the Files tab takes it and the Media tab
  /// leaves it.
  private static let imageFits = """
    (attachments.sniffed_type IS NULL OR (attachments.sniffed_type IN ('image/jpeg', 'image/png') \
    AND attachments.media_type = attachments.sniffed_type) \
    OR (attachments.sniffed_type = 'image/gif' AND attachments.media_type = 'image/gif') \
    OR (attachments.sniffed_type = 'image/webp' AND attachments.media_type = 'image/webp') \
    OR (attachments.sniffed_type = 'image/png' AND attachments.media_type = 'image/apng'))
    """
  private static let videoFits = """
    (attachments.sniffed_type IS NULL OR (attachments.sniffed_type = 'video/mp4' \
    AND attachments.media_type = 'video/mp4'))
    """
  private static let voiceFits = """
    (attachments.sniffed_type IS NULL OR (attachments.sniffed_type IN ('video/mp4', 'audio/mp4') \
    AND attachments.media_type = 'audio/mp4'))
    """

  /// A picture or a video that is shown as one: its kind, and bytes that fit it.
  static let mediaItem = """
    ((attachments.kind = 'IMAGE' AND \(imageFits)) OR (attachments.kind = 'VIDEO' AND \(videoFits)))
    """

  /// A file as the chat shows it: any kind but the three that have a tile of their own, which an
  /// unknown kind reads as, and a picture, video or voice note whose bytes do not fit its kind. A
  /// voice note that fits is neither media nor a file.
  static let fileItem = """
    (NOT \(mediaItem) AND NOT (attachments.kind = 'VOICE' AND \(voiceFits)))
    """

  /// The messages a conversation's media screen lists items of: not deleted for everyone, not view
  /// once (such an item opens once, from its bubble, and is never listed), and not past its time at
  /// `:now` (a message the sweep has not reached yet, or one held back by a transfer, is as good as
  /// gone), and not one that is only scheduled (it is not sent yet) or failed to send (the other
  /// side never got it). Reads the `messages` row it is used under.
  static let listedMessage = """
    messages.deleted_at IS NULL AND messages.view_once = 0 \
    AND messages.status NOT IN ('SCHEDULED', 'FAILED') \
    AND (messages.expires_at IS NULL OR messages.expires_at > :now)
    """

  private static let conversationItemColumns = """
    attachments.id AS id, attachments.message_id AS messageId, \
    attachments.item_index AS itemIndex, attachments.kind AS kind, \
    attachments.media_type AS mediaType, attachments.sniffed_type AS sniffedType, \
    attachments.filename AS filename, attachments.size AS size, attachments.width AS width, \
    attachments.height AS height, attachments.duration_ms AS durationMs, \
    attachments.transfer_state AS transferState, \
    attachments.transferred_bytes AS transferredBytes, \
    attachments.peer_fetch_state AS peerFetchState, messages.timestamp AS timestamp, \
    messages.sender_id AS senderId, messages.status AS messageStatus, \
    messages.expires_at AS expiresAt
    """

  /// The items of one conversation that a tab lists, newest message first. They are read from
  /// `attachments` by its `(conversation_id, message_timestamp DESC, message_id DESC, item_index)`
  /// index, whose order is the order asked for, so there is no sort and a limit stops the read: the
  /// rows read are the conversation's items up to the limit's last match, however many text
  /// messages the conversation holds. Each item's message is then found by its primary key, for
  /// the columns that tell a listed message from one that is not. `CROSS JOIN` keeps the order of
  /// the loops, since the planner has no statistics to choose by.
  private static let itemsFrom = """
    FROM attachments CROSS JOIN messages ON messages.id = attachments.message_id \
    WHERE attachments.conversation_id = :conversationId AND \(listedMessage) AND
    """
  private static let itemsOrder = """
    ORDER BY attachments.message_timestamp DESC, attachments.message_id DESC, \
    attachments.item_index ASC LIMIT :limit
    """

  /// The Media tab's query: the `mediaItem`s of the conversation.
  static let mediaItemsSql =
    "SELECT \(conversationItemColumns) \(itemsFrom) \(mediaItem) \(itemsOrder)"

  /// The Files tab's query: the `fileItem`s of the conversation.
  static let fileItemsSql =
    "SELECT \(conversationItemColumns) \(itemsFrom) \(fileItem) \(itemsOrder)"

  /// The Links tab's query: the messages of the conversation whose text can hold a link, which the
  /// detector then finds links in. A web link has a `://` or a dot in it, so no message without one
  /// is read; a system line is the device's own text and never a message of the conversation's
  /// people, and only a listed message is read (`listedMessage`). Read by the conversation's
  /// message index, in its order, with no sort.
  static let linkMessagesSql = """
    SELECT messages.id AS id, messages.content AS content, messages.timestamp AS timestamp, \
    messages.expires_at AS expiresAt, messages.link_preview AS linkPreview FROM messages \
    WHERE messages.conversation_id = :conversationId AND messages.type <> 'SYSTEM' \
    AND \(listedMessage) AND (messages.content LIKE '%://%' OR messages.content LIKE '%.%') \
    ORDER BY messages.timestamp DESC, messages.id DESC LIMIT :limit
    """

  /// The newest `limit` pictures and videos of `conversationId` that its Media tab lists, newest
  /// message first and each message's items in item order. The stream emits again when a message
  /// or an item changes; the read itself stops at the limit's last match, by the index of
  /// `attachments`. A message whose time ran out at `now`, one deleted for everyone and a
  /// view-once one are not in it.
  public func observeMediaItems(conversationId: String, now: Int64, limit: Int)
    -> AsyncThrowingStream<[ConversationItemRow], any Error>
  {
    observeRows(Self.mediaItemsSql, conversationId: conversationId, now: now, limit: limit)
  }

  /// The newest `limit` files of `conversationId` that its Files tab lists, in the order and with
  /// the exclusions of `observeMediaItems(conversationId:now:limit:)`.
  public func observeFileItems(conversationId: String, now: Int64, limit: Int)
    -> AsyncThrowingStream<[ConversationItemRow], any Error>
  {
    observeRows(Self.fileItemsSql, conversationId: conversationId, now: now, limit: limit)
  }

  /// The newest `limit` messages of `conversationId` whose text may hold a web link: the
  /// candidates the Links tab reads its links out of, in the order and with the exclusions of
  /// `observeMediaItems(conversationId:now:limit:)`.
  public func observeLinkMessages(conversationId: String, now: Int64, limit: Int)
    -> AsyncThrowingStream<[LinkMessageRow], any Error>
  {
    observeRows(Self.linkMessagesSql, conversationId: conversationId, now: now, limit: limit)
  }

  private func observeRows<Row: FetchableRecord & Sendable>(
    _ sql: String, conversationId: String, now: Int64, limit: Int
  ) -> AsyncThrowingStream<[Row], any Error> {
    database.observe { db in
      try Row.fetchAll(
        db, sql: sql,
        arguments: ["conversationId": conversationId, "now": now, "limit": limit])
    }
  }

  // MARK: - Statements

  /// Runs the write `sql` with `arguments`, and returns how many rows it changed.
  private func change(_ sql: String, _ arguments: StatementArguments) async throws -> Int {
    try await database.write { db in
      try db.execute(sql: sql, arguments: arguments)
      return db.changesCount
    }
  }
}
