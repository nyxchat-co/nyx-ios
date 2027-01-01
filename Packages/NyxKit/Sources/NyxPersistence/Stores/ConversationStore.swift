import Foundation
import GRDB
import NyxDomain

/// The conversations of the encrypted database: nyx-android's `ConversationDao`
/// (`data/local/database/dao/ConversationDao.kt`), one method per DAO method, with its SQL.
///
/// Reads and writes run through `NyxDatabase`, so they join a transaction of
/// `GRDBTransactionRunner` that the calling task runs in; `getAllConversations()`,
/// `getActiveConversations()` and `observeUnreadCount()` are streams (`StoreObservation`).
public struct ConversationStore: Sendable {
  /// A conversation row with what the user calls its contact and draws them with.
  public struct Nicknamed: Sendable, Hashable, FetchableRecord {
    public var record: ConversationRecord
    public var local: ContactLocal

    public init(row: Row) throws {
      record = try ConversationRecord(row: row)
      local = ContactLocal(nickname: row["nickname"], pictureRev: row["picture_rev"])
    }
  }

  /// `Nicknamed` rows, for the clauses that follow.
  static let nicknamedSQL = """
    SELECT conversations.*, contacts.nickname AS nickname, contact_pictures.rev AS picture_rev \
    FROM conversations LEFT JOIN contacts ON contacts.id = conversations.id \
    LEFT JOIN contact_pictures ON contact_pictures.conversation_id = conversations.id
    """

  let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Inserts `conversation`, replacing the one with the same id (`INSERT OR REPLACE`). The row it
  /// replaces is deleted first, so its messages go with it by the foreign key, as on Android.
  public func insertConversation(_ conversation: ConversationRecord) async throws {
    try await database.write { db in
      try conversation.insert(db, onConflict: .replace)
      try Self.bindMailbox(db, to: conversation)
    }
  }

  /// Inserts `conversation` only when no row has its id, and leaves an existing row as it is.
  ///
  /// Not `insertConversation(_:)`: REPLACE deletes the old row first, and the `messages` foreign key
  /// cascades that delete to every message of the conversation.
  public func insertConversationIfAbsent(_ conversation: ConversationRecord) async throws {
    try await database.write { db in
      try conversation.insert(db, onConflict: .ignore)
      try Self.bindMailbox(db, to: conversation)
    }
  }

  /// Inserts `conversations` as `insertConversation(_:)` does each, in one transaction.
  public func insertConversations(_ conversations: [ConversationRecord]) async throws {
    try await database.write { db in
      for conversation in conversations {
        try conversation.insert(db, onConflict: .replace)
        try Self.bindMailbox(db, to: conversation)
      }
    }
  }

  /// A mailbox DID of ours that a new conversation names as our own is the mailbox of that chat: it
  /// is bound and active from then on.
  private static func bindMailbox(_ db: Database, to conversation: ConversationRecord) throws {
    for did in ConversationMapper.currentUserIds(conversation.participants) {
      try db.execute(
        sql: """
          UPDATE mailboxes SET conversation = :conversation, state = :state \
          WHERE did = :did AND conversation IS NULL
          """,
        arguments: [
          "conversation": conversation.id, "state": MailboxState.active.rawValue, "did": did,
        ])
    }
  }

  /// Writes every column of `conversation` to the row with its id; no row changes when there is
  /// none.
  public func updateConversation(_ conversation: ConversationRecord) async throws {
    try await database.write { db in _ = try conversation.updateRow(db) }
  }

  /// Deletes the row with `conversation`'s id, and its messages by the foreign key.
  public func deleteConversation(_ conversation: ConversationRecord) async throws {
    try await database.write { db in _ = try conversation.delete(db) }
  }

  /// Every conversation that is not hidden, pinned ones first, then the most recent first, read
  /// again whenever they change.
  public func getVisibleConversations() -> AsyncThrowingStream<[ConversationRecord], any Error> {
    database.observe { db in
      try ConversationRecord.fetchAll(
        db,
        sql:
          "SELECT * FROM conversations WHERE is_hidden = 0 ORDER BY is_pinned DESC, timestamp DESC"
      )
    }
  }

  /// The conversation with `conversationId`, or nil.
  public func getConversationById(_ conversationId: String) async throws -> ConversationRecord? {
    try await database.read { db in
      try ConversationRecord.fetchOne(
        db, sql: "SELECT * FROM conversations WHERE id = :conversationId",
        arguments: ["conversationId": conversationId])
    }
  }

  /// The conversations whose display name contains `searchQuery`, the most recent first. `%` and
  /// `_` in the query are characters to find, and a letter matches its other case in any script
  /// (`nyx_contains`, see `DatabaseFunction.nyxContains`).
  public func searchConversations(_ searchQuery: String) async throws -> [ConversationRecord] {
    try await database.read { db in
      try ConversationRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM conversations WHERE nyx_contains(display_name, :searchQuery) \
          ORDER BY timestamp DESC
          """,
        arguments: ["searchQuery": searchQuery])
    }
  }

  /// Sets the unread count of `conversationId`.
  public func updateUnreadCount(conversationId: String, unreadCount: Int) async throws {
    try await execute(
      "UPDATE conversations SET unread_count = :unreadCount WHERE id = :conversationId",
      ["conversationId": conversationId, "unreadCount": unreadCount])
  }

  /// Sets the unread count of `conversationId` to what its messages say, in one statement, so an
  /// incoming message counted meanwhile is not overwritten: the messages from anyone but
  /// `currentUserId` that are not read and not deleted. The mention mark stays only while such a
  /// message is left. A count that is right is not written, so an open chat that counts again does
  /// not answer its own write.
  public func recountUnread(conversationId: String, currentUserId: String) async throws {
    let unread = """
      (SELECT COUNT(*) FROM messages WHERE conversation_id = :conversationId \
      AND status <> 'READ' AND sender_id <> :currentUserId AND deleted_at IS NULL)
      """
    try await execute(
      """
      UPDATE conversations SET unread_count = \(unread), \
      unread_mention = unread_mention AND \(unread) > 0 WHERE id = :conversationId \
      AND (unread_count <> \(unread) OR unread_mention > (\(unread) > 0))
      """,
      ["conversationId": conversationId, "currentUserId": currentUserId])
  }

  /// Takes `read` messages off the unread count of `conversationId`, and the mention mark with the
  /// last one.
  public func lowerUnread(conversationId: String, by read: Int) async throws {
    try await execute(
      """
      UPDATE conversations SET unread_count = MAX(unread_count - :read, 0), \
      unread_mention = unread_mention AND unread_count > :read WHERE id = :conversationId
      """,
      ["conversationId": conversationId, "read": read])
  }

  /// Moves the last activity of `conversationId` forward to `timestamp`, never back. A message
  /// that waited in the mediator's queue is stamped with when it was sent, which can be older than
  /// a message already here, and must not pull the chat down the list. A stored time already past
  /// `now` (a clock that was ahead once) is pulled back to `now` first, so it cannot hold the chat
  /// at the top for good.
  public func updateTimestamp(conversationId: String, timestamp: Int64, now: Int64) async throws {
    try await execute(
      "UPDATE conversations SET timestamp = MAX(MIN(timestamp, :now), :timestamp) WHERE id = :conversationId",
      ["conversationId": conversationId, "timestamp": timestamp, "now": now])
  }

  /// Sets the disappearing-messages setting of `conversationId` to (`secs`, `rev`), when it still
  /// holds (`expectedSecs`, `expectedRev`): the caller compared against what it read, and a setting
  /// that moved since is left alone.
  ///
  /// - Returns: 1 when the setting changed, 0 when it did not.
  public func updateDisappear(
    conversationId: String, secs: Int, rev: Int64, expectedSecs: Int, expectedRev: Int64
  ) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET disappear_secs = :secs, disappear_rev = :rev \
          WHERE id = :conversationId AND disappear_secs = :expectedSecs \
          AND disappear_rev = :expectedRev
          """,
        arguments: [
          "conversationId": conversationId, "secs": secs, "rev": rev,
          "expectedSecs": expectedSecs, "expectedRev": expectedRev,
        ])
      return db.changesCount
    }
  }

  /// Sets the revision of the name of `conversationId`: the peer's in a direct chat.
  public func setNameRev(conversationId: String, rev: Int64) async throws {
    try await execute(
      "UPDATE conversations SET name_rev = :rev WHERE id = :conversationId",
      ["conversationId": conversationId, "rev": rev])
  }

  /// The picture held for `conversationId`, a JPEG, or nil when there is none.
  public func avatarJpeg(conversationId: String) async throws -> Data? {
    try await database.read { db in
      try Data.fetchOne(
        db, sql: "SELECT jpeg FROM conversation_avatars WHERE conversation_id = :id",
        arguments: ["id": conversationId])
    }
  }

  /// Sets the picture of `conversationId` to `jpeg`, or removes it when nil, and the revision it
  /// was set at, in one write.
  public func setAvatar(conversationId: String, jpeg: Data?, rev: Int64) async throws {
    try await database.write { db in
      if let jpeg {
        try db.execute(
          sql:
            "INSERT OR REPLACE INTO conversation_avatars (conversation_id, jpeg) VALUES (:id, :jpeg)",
          arguments: ["id": conversationId, "jpeg": jpeg])
      } else {
        try db.execute(
          sql: "DELETE FROM conversation_avatars WHERE conversation_id = :id",
          arguments: ["id": conversationId])
      }
      try db.execute(
        sql: "UPDATE conversations SET avatar_rev = :rev, has_avatar = :has WHERE id = :id",
        arguments: ["rev": rev, "has": jpeg != nil, "id": conversationId])
    }
  }

  /// The picture the user put on the contact of the chat `conversationId`, a JPEG, or nil when
  /// there is none. It never leaves this account: only the screens and a backup read it.
  public func contactPictureJpeg(conversationId: String) async throws -> Data? {
    try await database.read { db in
      try Data.fetchOne(
        db, sql: "SELECT jpeg FROM contact_pictures WHERE conversation_id = :id",
        arguments: ["id": conversationId])
    }
  }

  /// Puts `jpeg` on the contact of the direct chat `conversationId`, or takes the picture off when
  /// nil. Its revision, `now` or one past the one it replaces, is only the identity of the image.
  /// Nothing happens for a chat that is gone or is not a direct one.
  public func setContactPicture(conversationId: String, jpeg: Data?, now: Int64) async throws {
    try await database.write { db in
      try Self.putContactPicture(conversationId, jpeg, now, db)
    }
  }

  /// As `setContactPicture`, while the one stored is still `held`: one saved meanwhile stays.
  /// - Returns: whether it was written.
  public func setContactPicture(conversationId: String, jpeg: Data?, over held: Data?, now: Int64)
    async throws -> Bool
  {
    try await database.write { db in
      let stored = try Data.fetchOne(
        db, sql: "SELECT jpeg FROM contact_pictures WHERE conversation_id = :id",
        arguments: ["id": conversationId])
      guard stored == held else { return false }
      try Self.putContactPicture(conversationId, jpeg, now, db)
      return true
    }
  }

  private static func putContactPicture(
    _ conversationId: String, _ jpeg: Data?, _ now: Int64, _ db: Database
  ) throws {
    guard let jpeg else {
      return try db.execute(
        sql: "DELETE FROM contact_pictures WHERE conversation_id = :id",
        arguments: ["id": conversationId])
    }
    try db.execute(
      sql: """
        INSERT OR REPLACE INTO contact_pictures (conversation_id, jpeg, rev) \
        SELECT id, :jpeg, max(:now, coalesce( \
        (SELECT rev + 1 FROM contact_pictures WHERE conversation_id = :id), :now)) \
        FROM conversations WHERE id = :id AND type = 'DIRECT'
        """,
      arguments: ["id": conversationId, "jpeg": jpeg, "now": now])
  }

  /// Moves the picture put on the contact of the chat `from` to the chat `conversationId`, unless
  /// that one has its own, which stays.
  /// - Returns: whether one was moved.
  @discardableResult
  public func takeContactPicture(from: String, conversationId: String) async throws -> Bool {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE OR IGNORE contact_pictures SET conversation_id = :conversationId \
          WHERE conversation_id = :from
          """,
        arguments: ["from": from, "conversationId": conversationId])
      return db.changesCount > 0
    }
  }

  /// Sets whether our picture goes to the peer of the direct chat `conversationId`.
  public func setShareAvatar(conversationId: String, share: Bool) async throws {
    try await execute(
      "UPDATE conversations SET share_avatar = :share WHERE id = :conversationId",
      ["conversationId": conversationId, "share": share])
  }

  /// Sets a group's name and the revision it was set at.
  public func setGroupName(conversationId: String, name: String, rev: Int64) async throws {
    try await execute(
      "UPDATE conversations SET display_name = :name, name_rev = :rev WHERE id = :conversationId",
      ["conversationId": conversationId, "name": name, "rev": rev])
  }

  /// Sets whether `conversationId` is pinned.
  public func updatePinStatus(conversationId: String, isPinned: Bool) async throws {
    try await execute(
      "UPDATE conversations SET is_pinned = :isPinned WHERE id = :conversationId",
      ["conversationId": conversationId, "isPinned": isPinned])
  }

  /// Mutes `conversationId` until `mutedUntil`, or unmutes it when that is nil.
  public func updateMuteStatus(conversationId: String, mutedUntil: Int64?) async throws {
    try await execute(
      "UPDATE conversations SET muted_until = :mutedUntil WHERE id = :conversationId",
      ["conversationId": conversationId, "mutedUntil": mutedUntil])
  }

  /// The conversations of `type`, a `ConversationType` name, the most recent first.
  public func getConversationsByType(_ type: String) async throws -> [ConversationRecord] {
    try await database.read { db in
      try ConversationRecord.fetchAll(
        db, sql: "SELECT * FROM conversations WHERE type = :type ORDER BY timestamp DESC",
        arguments: ["type": type])
    }
  }

  /// The account's note to self, hidden or not, the oldest if a restored archive carried more than
  /// one, or nil before it was first opened.
  public func getNoteToSelf() async throws -> ConversationRecord? {
    try await database.read { db in
      try ConversationRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM conversations WHERE type = 'NOTE_TO_SELF' \
          ORDER BY timestamp ASC, id ASC LIMIT 1
          """)
    }
  }

  /// Candidate `DIRECT` conversations whose serialized participants mention `participantId`.
  ///
  /// The `LIKE` runs over a JSON text that also holds peer-supplied display names, so a match is a
  /// hint, not proof: a contact who names themselves after somebody's DID would match. Callers
  /// confirm with `ConversationMapper.hasParticipant(_:_:)`, which compares `userId` exactly.
  public func findDirectConversationCandidates(_ participantId: String) async throws
    -> [ConversationRecord]
  {
    try await candidates(
      """
      SELECT * FROM conversations WHERE type = 'DIRECT' AND participants LIKE '%' || \
      :participantId || '%'
      """,
      participantId)
  }

  /// Candidate pairwise conversations, `DIRECT` or an accepted `WHISTLE`, whose serialized
  /// participants mention `participantId`.
  ///
  /// An incoming `basic/1.0/message` is routed with these, which is why a whistle needs no special
  /// case in the messaging layer: once the organisation participant is rebound to its per-thread
  /// DID, thread traffic matches here exactly as a 1:1 chat does.
  ///
  /// `PENDING` whistles are left out on purpose. Until the accept arrives, the organisation
  /// participant still carries the public opener DID from the directory, which every whistle to
  /// that organisation shares, so a message from it would land in whichever pending whistle
  /// matched first. A message from a thread DID before the rebind matches nothing here and is
  /// dropped: the handshake has not established that thread yet.
  ///
  /// As with `findDirectConversationCandidates(_:)`, callers confirm with
  /// `ConversationMapper.hasParticipant(_:_:)`.
  public func findPeerConversationCandidates(_ participantId: String) async throws
    -> [ConversationRecord]
  {
    try await candidates(
      """
      SELECT * FROM conversations
      WHERE (type = 'DIRECT' OR (type = 'WHISTLE' AND status != 'PENDING'))
      AND participants LIKE '%' || :participantId || '%'
      """,
      participantId)
  }

  /// Candidate `WHISTLE` conversations in any status whose serialized participants mention
  /// `participantId`.
  ///
  /// The whistle handshake's own lookup, which has to reach a conversation still `PENDING` (to
  /// rebind it on accept) or already `CLOSED` (to ignore a repeated close).
  public func findWhistleConversationCandidates(_ participantId: String) async throws
    -> [ConversationRecord]
  {
    try await candidates(
      """
      SELECT * FROM conversations WHERE type = 'WHISTLE' AND participants LIKE '%' || \
      :participantId || '%'
      """,
      participantId)
  }

  /// Candidate conversations of any type and status whose serialized participants contain
  /// `participantId`.
  ///
  /// Two checks rely on it matching every type and status: before a whistle accept rebinds the
  /// organisation onto the DID it arrived from, that DID must not already belong to anything else
  /// on this device, since messages route by sender DID; and the group repository refuses an
  /// invite's or an accept's group DID that another conversation already uses.
  ///
  /// Both pass a DID a peer chose, so the match is `instr`, not `LIKE`: `%` and `_` in the DID are
  /// plain characters here, where a `LIKE` would read them as wildcards, and the match is
  /// case-sensitive. A match is still only a candidate; callers confirm with
  /// `ConversationMapper.hasParticipant(_:_:)`.
  public func findAnyConversationCandidates(_ participantId: String) async throws
    -> [ConversationRecord]
  {
    try await candidates(Self.anyConversationCandidatesSQL, participantId)
  }

  /// The query of `findAnyConversationCandidates(_:)`, which the tests count.
  static let anyConversationCandidatesSQL =
    "SELECT * FROM conversations WHERE instr(participants, :participantId) > 0"

  /// The serialized participants of every conversation but `conversationId`, of any type and
  /// status: a group roster checks all of its new entries against these in one read.
  public func getParticipantsOfOtherConversations(_ conversationId: String) async throws
    -> [String]
  {
    try await database.read { db in
      try String.fetchAll(
        db, sql: Self.participantsOfOtherConversationsSQL,
        arguments: ["conversationId": conversationId])
    }
  }

  /// The query of `getParticipantsOfOtherConversations(_:)`, which the tests count.
  static let participantsOfOtherConversationsSQL =
    "SELECT participants FROM conversations WHERE id != :conversationId"

  /// Rewrites the participants of `conversationId` and nothing else of the row: the whistle
  /// accept rebinds the organisation participant from the public opener DID to the per-thread DID
  /// (`docs/protocols/whistles.md`, "Handshake messages").
  public func updateParticipants(conversationId: String, participants: String) async throws {
    try await execute(
      "UPDATE conversations SET participants = :participants WHERE id = :conversationId",
      ["conversationId": conversationId, "participants": participants])
  }

  /// Adds one to the unread count of `conversationId` in one statement, so two messages that land
  /// at once both count. `mentionsUs` says whether the message mentions us: the first unread
  /// message of a cycle sets the mention mark to that, a later one can only raise it.
  public func incrementUnreadCount(_ conversationId: String, mentionsUs: Bool = false)
    async throws
  {
    try await execute(
      """
      UPDATE conversations SET unread_mention = CASE WHEN unread_count = 0 THEN :mention \
      ELSE unread_mention OR :mention END, unread_count = unread_count + 1 \
      WHERE id = :conversationId
      """,
      ["conversationId": conversationId, "mention": mentionsUs])
  }

  /// Adds the unread count and the last activity of messages moved in from another conversation,
  /// in one statement: `unreadCount` is added to the count, and the timestamp only moves forward,
  /// since the moved messages may be older than what the conversation already shows and the chat
  /// list is ordered by it.
  public func addMovedMessageActivity(conversationId: String, unreadCount: Int, timestamp: Int64)
    async throws
  {
    try await execute(
      """
      UPDATE conversations
      SET unread_count = unread_count + :unreadCount, timestamp = MAX(timestamp, :timestamp)
      WHERE id = :conversationId
      """,
      ["conversationId": conversationId, "unreadCount": unreadCount, "timestamp": timestamp])
  }

  /// Every conversation the user can open and that is not hidden, pinned ones first, then the most
  /// recent first, read again whenever they change: `ACTIVE` ones of any type, whistles in any
  /// status, and groups we left.
  ///
  /// A whistle is visible before and after it is a live conversation: it is created `PENDING`, and
  /// the organisation may never pick it up (`docs/protocols/whistles.md`, "Handshake messages"), so
  /// hiding it would make a sent report vanish; it becomes `CLOSED` when either side ends the
  /// thread, and the close keeps the history readable. A group we left is `CLOSED`
  /// (`docs/protocols/groups.md`, "Leaving and removal") and stays listed the same way, so leaving
  /// does not look like deleting. A `PENDING` direct conversation is the scanner's side of an
  /// invitation the other person has not accepted. It is listed so the user can see the connection
  /// is waiting, or that it expired (`Conversation.pendingConnectionState(now:)`); there is nothing
  /// to read in it yet, and its chat takes no message.
  public func getActiveConversations() -> AsyncThrowingStream<[ConversationRecord], any Error> {
    database.observe { db in
      try ConversationRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM conversations
          WHERE is_hidden = 0
          AND (status = 'ACTIVE' OR type = 'WHISTLE' OR (type = 'GROUP' AND status = 'CLOSED')
          OR (type = 'DIRECT' AND status = 'PENDING'))
          ORDER BY is_pinned DESC, timestamp DESC
          """)
    }
  }

  /// What `getActiveConversations()` lists, hidden rows included. Only the screens and jobs that
  /// must still find a hidden conversation read it: the chat opened from a notification or from
  /// the hidden list, and the whistle close at a transfer.
  public func getActiveConversationsIncludingHidden() -> AsyncThrowingStream<
    [ConversationRecord], any Error
  > {
    database.observe { db in
      try ConversationRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM conversations
          WHERE status = 'ACTIVE' OR type = 'WHISTLE' OR (type = 'GROUP' AND status = 'CLOSED')
          OR (type = 'DIRECT' AND status = 'PENDING')
          ORDER BY is_pinned DESC, timestamp DESC
          """)
    }
  }

  /// The hidden conversations of any type and status, pinned ones first, then the most recent
  /// first, read again whenever they change.
  public func observeHiddenConversations() -> AsyncThrowingStream<[ConversationRecord], any Error> {
    database.observe { db in
      try ConversationRecord.fetchAll(
        db,
        sql:
          "SELECT * FROM conversations WHERE is_hidden = 1 ORDER BY is_pinned DESC, timestamp DESC"
      )
    }
  }

  /// The chats that can wake the phone: live direct chats and groups that are not blocked and not
  /// muted for good, read again whenever they change.
  public func observeWakingChats() -> AsyncThrowingStream<
    [(id: String, mutedUntilMs: Int64?, isHidden: Bool, isDirect: Bool)], any Error
  > {
    database.observe { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT id, muted_until, is_hidden, type = 'DIRECT' AS direct FROM conversations
          WHERE type IN ('DIRECT', 'GROUP') AND status = 'ACTIVE' AND blocked = 0
          AND (muted_until IS NULL OR muted_until != \(Int64.max))
          """
      ).map {
        (
          id: $0["id"] as String, mutedUntilMs: $0["muted_until"] as Int64?,
          isHidden: $0["is_hidden"] as Bool, isDirect: $0["direct"] as Bool
        )
      }
    }
  }

  /// What the user calls the contact filed under `conversationId` and draws them with.
  public func contactLocal(of conversationId: String) async throws -> ContactLocal {
    try await database.read { db in try Self.contactLocal(db, of: conversationId) }
  }

  static func contactLocal(_ db: Database, of conversationId: String) throws -> ContactLocal {
    ContactLocal(
      nickname: try String.fetchOne(
        db, sql: "SELECT nickname FROM contacts WHERE id = ?", arguments: [conversationId]),
      pictureRev: try Int64.fetchOne(
        db, sql: "SELECT rev FROM contact_pictures WHERE conversation_id = ?",
        arguments: [conversationId]))
  }

  /// `getActiveConversations()` with the nickname of each conversation's contact.
  public func getActiveConversationsWithNicknames() -> AsyncThrowingStream<[Nicknamed], any Error> {
    observeNicknamed(
      """
      WHERE is_hidden = 0
      AND (status = 'ACTIVE' OR type = 'WHISTLE' OR (type = 'GROUP' AND status = 'CLOSED')
      OR (type = 'DIRECT' AND status = 'PENDING'))
      ORDER BY is_pinned DESC, timestamp DESC
      """)
  }

  /// `getActiveConversationsIncludingHidden()` with the nickname of each conversation's contact.
  public func getActiveConversationsIncludingHiddenWithNicknames() -> AsyncThrowingStream<
    [Nicknamed], any Error
  > {
    observeNicknamed(
      """
      WHERE status = 'ACTIVE' OR type = 'WHISTLE' OR (type = 'GROUP' AND status = 'CLOSED')
      OR (type = 'DIRECT' AND status = 'PENDING')
      ORDER BY is_pinned DESC, timestamp DESC
      """)
  }

  /// `observeHiddenConversations()` with the nickname of each conversation's contact.
  public func observeHiddenConversationsWithNicknames() -> AsyncThrowingStream<
    [Nicknamed], any Error
  > {
    observeNicknamed("WHERE is_hidden = 1 ORDER BY is_pinned DESC, timestamp DESC")
  }

  /// `getVisibleConversations()` with the nickname of each conversation's contact.
  public func getVisibleConversationsWithNicknames() -> AsyncThrowingStream<
    [Nicknamed], any Error
  > {
    observeNicknamed("WHERE is_hidden = 0 ORDER BY is_pinned DESC, timestamp DESC")
  }

  /// The conversation rows `clauses` pick, each with what `contactLocal(of:)` gives for it. The
  /// contacts and pictures are read with them, so the stream yields again when either changes.
  private func observeNicknamed(_ clauses: String) -> AsyncThrowingStream<[Nicknamed], any Error> {
    database.observe { db in
      try Nicknamed.fetchAll(db, sql: "\(Self.nicknamedSQL) \(clauses)")
    }
  }

  /// Pins or unpins the conversations in `ids`, and only those.
  public func setPinned(ids: [String], pinned: Bool) async throws {
    try await setFlag("is_pinned", ids: ids, value: pinned)
  }

  /// Mutes the conversations in `ids` until `mutedUntil`, or unmutes them when that is nil, and
  /// only those.
  public func setMuted(ids: [String], mutedUntil: Int64?) async throws {
    try await setFlag("muted_until", ids: ids, value: mutedUntil)
  }

  /// Archives or unarchives the conversations in `ids`, and only those. An archived conversation
  /// is not pinned.
  public func setArchived(ids: [String], archived: Bool) async throws {
    guard !ids.isEmpty else { return }
    try await database.write { db in
      let list = SQLListParameter("ids", ids)
      try db.execute(
        sql: """
          UPDATE conversations SET is_archived = :archived, \
          is_pinned = CASE WHEN :archived THEN 0 ELSE is_pinned END \
          WHERE id IN (\(list.placeholders))
          """,
        arguments: ["archived": archived] &+ list.arguments)
    }
  }

  /// Stores the draft of `conversationId`, or removes it when `text` is nil. Only the draft columns
  /// change.
  public func setDraft(conversationId: String, text: String?, replyToId: String?, at: Int64?)
    async throws
  {
    try await execute(
      """
      UPDATE conversations SET draft_text = :text, draft_reply_to_id = :replyToId, \
      draft_at = :at WHERE id = :conversationId
      """,
      ["text": text, "replyToId": replyToId, "at": at, "conversationId": conversationId])
  }

  /// Blocks or unblocks `conversationId`.
  public func setBlocked(conversationId: String, blocked: Bool) async throws {
    try await setFlag("blocked", ids: [conversationId], value: blocked)
  }

  /// Whether `peerDid` is the contact of a blocked direct conversation.
  public func isBlockedPeer(_ peerDid: String) async throws -> Bool {
    try await candidates(Self.blockedPeerCandidatesSQL, peerDid)
      .contains { ConversationMapper.hasParticipant($0, peerDid) }
  }

  static let blockedPeerCandidatesSQL =
    "SELECT * FROM conversations WHERE type = 'DIRECT' AND blocked = 1 "
    + "AND instr(participants, :participantId) > 0"

  /// Sets or clears the by-hand unread mark of the conversations in `ids`, and only those.
  public func setMarkedUnread(ids: [String], marked: Bool) async throws {
    try await setFlag("marked_unread", ids: ids, value: marked)
  }

  /// Hides or reveals the conversations in `ids`, and only those.
  public func setHidden(ids: [String], hidden: Bool) async throws {
    guard !ids.isEmpty else { return }
    try await database.write { db in
      let list = SQLListParameter("ids", ids)
      try db.execute(
        sql: "UPDATE conversations SET is_hidden = :hidden WHERE id IN (\(list.placeholders))",
        arguments: ["hidden": hidden] &+ list.arguments)
      if hidden { try SyncOutboxPurge.received(inHidden: ids, db) }
    }
  }

  /// Brings every hidden conversation back to the lists.
  public func unhideAll() async throws {
    try await execute("UPDATE conversations SET is_hidden = 0 WHERE is_hidden = 1", [:])
  }

  /// Sets the status of `conversationId`, a `ConversationStatus` name: `PENDING` to `ACTIVE` when
  /// an invitation is accepted.
  public func updateStatus(conversationId: String, status: String) async throws {
    try await execute(
      "UPDATE conversations SET status = :status WHERE id = :conversationId",
      ["conversationId": conversationId, "status": status])
  }

  /// Sets the status of `conversationId` to `newStatus` only while it is `expectedStatus`, a
  /// compare-and-set in one statement. Returns the number of rows updated: 0 when the status is
  /// another or there is no such conversation.
  public func updateStatusIfMatches(
    conversationId: String, expectedStatus: String, newStatus: String
  ) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET status = :newStatus WHERE id = :conversationId \
          AND status = :expectedStatus
          """,
        arguments: [
          "conversationId": conversationId, "expectedStatus": expectedStatus,
          "newStatus": newStatus,
        ])
      return db.changesCount
    }
  }

  /// Marks `conversationId` verified by `via` at `at`, unless it is verified already, so the first
  /// method and time stay. Returns 1 when it was marked, 0 when it was verified already or does
  /// not exist.
  public func markVerified(conversationId: String, via: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET verified_via = :via, verified_at = :at \
          WHERE id = :conversationId AND verified_via IS NULL
          """,
        arguments: ["conversationId": conversationId, "via": via, "at": at])
      return db.changesCount
    }
  }

  /// Clears the verification of `conversationId`. Returns 1 when it was verified, 0 when it was not
  /// or does not exist.
  public func clearVerified(conversationId: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET verified_via = NULL, verified_at = NULL \
          WHERE id = :conversationId AND verified_via IS NOT NULL
          """,
        arguments: ["conversationId": conversationId])
      return db.changesCount
    }
  }

  /// Keeps how the scanner got its code and, when given, the code's nonce on its PENDING row
  /// `conversationId`. Returns 1 when the row is still PENDING and was written, 0 otherwise.
  public func setScan(conversationId: String, intake: String, nonce: String?) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET scan_intake = :intake, scan_nonce = :nonce \
          WHERE id = :conversationId AND status = 'PENDING'
          """,
        arguments: ["conversationId": conversationId, "intake": intake, "nonce": nonce])
      return db.changesCount
    }
  }

  /// The ACTIVE chats and groups with traffic since `since`, blocked contacts left out, and the
  /// PENDING direct ones made since `askedSince`, whose accept may still come; the most recent first.
  public func getActiveConversations(since: Int64, askedSince: Int64) async throws
    -> [ConversationRecord]
  {
    try await database.read { db in
      try ConversationRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM conversations WHERE blocked = 0 AND ( \
          type IN ('DIRECT', 'GROUP') AND status = 'ACTIVE' AND timestamp >= :since \
          OR type = 'DIRECT' AND status = 'PENDING' AND timestamp >= :askedSince) \
          ORDER BY timestamp DESC
          """,
        arguments: ["since": since, "askedSince": askedSince])
    }
  }

  /// Every ACTIVE direct chat that is not hidden, the most recently active first.
  public func getActiveDirectConversations() async throws -> [ConversationRecord] {
    try await database.read { db in
      try ConversationRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM conversations WHERE type = 'DIRECT' AND status = 'ACTIVE' AND is_hidden = 0 \
          ORDER BY timestamp DESC
          """)
    }
  }

  public func clearPairSecrets() async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE conversations SET pair_secret = NULL WHERE pair_secret IS NOT NULL")
    }
  }

  /// The chats a code's recognition tags are made of and matched against: ACTIVE direct, not
  /// hidden, holding a pair secret, the most recently active first. A hidden chat stays out, so a
  /// scanned code never shows that it exists. `includingBlocked` keeps the chats of blocked
  /// contacts, which the scanner still recognises and the owner never tags.
  public func getKeptDirectConversations(includingBlocked: Bool) async throws
    -> [ConversationRecord]
  {
    try await database.read { db in
      try ConversationRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM conversations WHERE type = 'DIRECT' AND status = 'ACTIVE' AND is_hidden = 0 \
          AND pair_secret IS NOT NULL AND (:includingBlocked = 1 OR blocked = 0) \
          ORDER BY timestamp DESC
          """,
        arguments: ["includingBlocked": includingBlocked])
    }
  }

  /// The scanner's PENDING row `conversationId` goes ACTIVE, once, takes the chat's `pair` secret
  /// and its kept intake and nonce are cleared. In the same statement it is marked verified by `via` at `at` when `shown` (the
  /// inviter says the code was never exported) and the code was read with the camera, and it was
  /// not verified already. SQLite evaluates every assignment against the row as it was, so the
  /// three conditions read the intake before it is cleared. Returns 1 when the row was PENDING
  /// and is ACTIVE now, 0 otherwise.
  public func activateScan(
    conversationId: String, shown: Bool, via: String, at: Int64, pair: String?
  ) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET status = 'ACTIVE', \
          verified_via = CASE WHEN verified_via IS NULL AND :shown = 1 \
          AND scan_intake = 'CAMERA' THEN :via ELSE verified_via END, \
          verified_at = CASE WHEN verified_via IS NULL AND :shown = 1 \
          AND scan_intake = 'CAMERA' THEN :at ELSE verified_at END, \
          scan_intake = NULL, scan_nonce = NULL, pair_secret = :pair \
          WHERE id = :conversationId AND status = 'PENDING'
          """,
        arguments: [
          "conversationId": conversationId, "shown": shown, "via": via, "at": at, "pair": pair,
        ])
      return db.changesCount
    }
  }

  /// The inviter's PENDING row `conversationId` goes ACTIVE, once, and is marked verified by `via`
  /// at `at` in the same statement unless it was verified already: the code it answered was never
  /// exported. Returns 1 when the row was PENDING and is ACTIVE now, 0 otherwise.
  public func activateVerified(conversationId: String, via: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE conversations SET status = 'ACTIVE', \
          verified_at = CASE WHEN verified_via IS NULL THEN :at ELSE verified_at END, \
          verified_via = COALESCE(verified_via, :via) \
          WHERE id = :conversationId AND status = 'PENDING'
          """,
        arguments: ["conversationId": conversationId, "via": via, "at": at])
      return db.changesCount
    }
  }

  /// Deletes the conversation with `conversationId`. Its messages go with it by the foreign key;
  /// its group member and invite rows live in other tables, which the repository deletes.
  public func deleteConversationById(_ conversationId: String) async throws {
    try await execute(
      "DELETE FROM conversations WHERE id = :conversationId", ["conversationId": conversationId])
  }

  /// The total unread count over `ACTIVE`, unmuted, non-whistle conversations, read again whenever
  /// it may have changed: the badge of the Chats tab.
  ///
  /// Whistles are reachable from the Whistles tab only, so counting them would point the user at a
  /// tab where the unread message is not: `PENDING` and `CLOSED` ones are left out by status, an
  /// `ACTIVE` one by type. Muted conversations are left out so muting a noisy group quiets the
  /// badge (a mute that ran out counts again at the next read), and so are archived and hidden
  /// ones, which add nothing to a count anyone can read. A row the user
  /// marked unread by hand counts as one when it has no unread message of its own. `COALESCE`
  /// turns `SUM`'s `NULL` over no rows into 0.
  public func observeUnreadCount() -> AsyncThrowingStream<Int, any Error> {
    database.observe { db in try Self.totalUnread(db) }
  }

  /// What `observeUnreadCount()` reads, once.
  public func getUnreadTotal() async throws -> Int {
    try await database.read { db in try Self.totalUnread(db) }
  }

  private static func totalUnread(_ db: Database) throws -> Int {
    try Int.fetchOne(
      db,
      sql: """
        SELECT COALESCE(SUM(CASE WHEN unread_count > 0 THEN unread_count \
        WHEN marked_unread = 1 THEN 1 ELSE 0 END), 0)
        FROM conversations
        WHERE status = 'ACTIVE' AND type != 'WHISTLE' AND is_hidden = 0 AND is_archived = 0
        AND (muted_until IS NULL OR muted_until <= CAST(strftime('%s', 'now') AS INTEGER) * 1000)
        """) ?? 0
  }

  // MARK: - Statements

  /// Runs the write `sql` with `arguments`.
  private func execute(_ sql: String, _ arguments: StatementArguments) async throws {
    try await database.write { db in try db.execute(sql: sql, arguments: arguments) }
  }

  /// Sets the column `column` of the conversations in `ids` to `value`, and only those.
  /// `column` is one of this file's own column names, never caller text.
  private func setFlag(
    _ column: String, ids: [String], value: some DatabaseValueConvertible & Sendable
  ) async throws {
    guard !ids.isEmpty else { return }
    try await database.write { db in
      let list = SQLListParameter("ids", ids)
      try db.execute(
        sql: "UPDATE conversations SET \(column) = :value WHERE id IN (\(list.placeholders))",
        arguments: ["value": value] &+ list.arguments)
    }
  }

  /// The conversations `sql` selects, with `participantId` as its one argument.
  private func candidates(_ sql: String, _ participantId: String) async throws
    -> [ConversationRecord]
  {
    try await database.read { db in
      try ConversationRecord.fetchAll(db, sql: sql, arguments: ["participantId": participantId])
    }
  }
}
