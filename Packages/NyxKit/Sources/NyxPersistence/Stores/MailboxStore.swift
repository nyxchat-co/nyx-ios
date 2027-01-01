import Foundation
import GRDB
import NyxDomain
import NyxFoundation

/// `mailboxes`, one row per mailbox DID of the maximum anonymity mode.
public struct MailboxStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  public func insert(_ row: MailboxRecord) async throws {
    try await database.write { db in try row.insert(db) }
  }

  public func get(did: String) async throws -> MailboxRecord? {
    try await database.read { db in
      try MailboxRecord.fetchOne(
        db, sql: "SELECT * FROM mailboxes WHERE did = :did", arguments: ["did": did])
    }
  }

  /// The DID of every mailbox, closed ones included.
  public func dids() async throws -> [String] {
    try await database.read { db in try String.fetchAll(db, sql: "SELECT did FROM mailboxes") }
  }

  /// Binds `did` to `conversation` and makes it active.
  ///
  /// - Returns: How many rows it changed.
  @discardableResult
  public func bind(did: String, conversation: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET conversation = :conversation, state = :state WHERE did = :did",
        arguments: [
          "conversation": conversation, "state": MailboxState.active.rawValue, "did": did,
        ])
      return db.changesCount
    }
  }

  /// Records the mediator's accepted AUTH of `did` at `at`, in milliseconds.
  ///
  /// - Returns: How many rows it changed.
  @discardableResult
  public func recordAuth(did: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET established = 1, last_auth_at = :at WHERE did = :did",
        arguments: ["at": at, "did": did])
      return db.changesCount
    }
  }

  /// Marks `did` closed.
  ///
  /// - Returns: How many rows it changed.
  @discardableResult
  public func close(did: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET state = :state WHERE did = :did",
        arguments: ["state": MailboxState.closed.rawValue, "did": did])
      return db.changesCount
    }
  }

  /// Closes `did` here at once, which unregisters its wake key and lets the main socket go, and
  /// leaves the `mailbox-close` frame to the mediator for `at` (`close_at`, a column of its own: a
  /// rotation's `old_close_at` is not this one). A mailbox its chat moved back from has that move
  /// ended in the same statement.
  @discardableResult
  public func scheduleClose(did: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql:
          """
          UPDATE mailboxes SET state = :state, close_at = :at, \
          rebind_sent_at = CASE WHEN moves_to IS NULL THEN rebind_sent_at ELSE 0 END, \
          confirmed_at = CASE WHEN moves_to IS NULL THEN confirmed_at ELSE 0 END, \
          old_close_at = CASE WHEN moves_to IS NULL THEN old_close_at ELSE 0 END, \
          moves_to = NULL \
          WHERE did = :did AND state != :state
          """,
        arguments: ["state": MailboxState.closed.rawValue, "at": at, "did": did])
      return db.changesCount
    }
  }

  /// Whether a chat delete, a group leave or removal, or a copy for another device still has to
  /// leave from `did` and from no other, so `did` is not closed yet.
  public func owesFrames(from did: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS (SELECT 1 FROM chat_delete_outbox WHERE our_did = :did) \
          OR EXISTS (SELECT 1 FROM group_leave_outbox WHERE our_group_did = :did) \
          OR EXISTS (SELECT 1 FROM group_remove_outbox WHERE our_group_did = :did) \
          OR EXISTS (SELECT 1 FROM sync_outbox WHERE kind = 'sent' \
          AND json_extract(body, '$.kept_our_did') = :did)
          """,
        arguments: ["did": did]) ?? false
    }
  }

  /// The closed mailbox whose `mailbox-close` is due by `now`, the earliest first, when no
  /// `chat-delete`, `group-leave`, `group-remove` or copy for another device is still queued from
  /// its DID: those leave from the mailbox, so it stays until they have.
  public func closeDue(now: Int64) async throws -> MailboxRecord? {
    try await database.read { db in
      try MailboxRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM mailboxes m WHERE m.state = 'closed' AND m.close_at > 0 AND m.close_at <= :now \
          AND NOT EXISTS (SELECT 1 FROM chat_delete_outbox WHERE our_did = m.did) \
          AND NOT EXISTS (SELECT 1 FROM group_leave_outbox WHERE our_group_did = m.did) \
          AND NOT EXISTS (SELECT 1 FROM group_remove_outbox WHERE our_group_did = m.did) \
          AND NOT EXISTS (\(Self.copyLeavesFrom)) \
          ORDER BY m.close_at LIMIT 1
          """,
        arguments: ["now": now])
    }
  }

  /// Whether a queued copy for another device of ours leaves from the mailbox `m` and from no
  /// other, its chat being gone: the item keeps the mailbox it was queued on.
  private static let copyLeavesFrom =
    "SELECT 1 FROM sync_outbox s WHERE s.kind = 'sent' "
    + "AND json_extract(s.body, '$.kept_our_did') = m.did"

  /// The mailboxes the sweep dials: every one that is not closed, and a closed one with a
  /// `chat-delete`, a `group-leave`, a `group-remove` or a copy for another device still queued
  /// from it, which only its own link sends.
  public func sweepable() async throws -> [MailboxRecord] {
    try await database.read { db in
      try MailboxRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM mailboxes m WHERE m.state != 'closed' OR (m.close_at > 0 AND (\
          EXISTS (SELECT 1 FROM chat_delete_outbox WHERE our_did = m.did) \
          OR EXISTS (SELECT 1 FROM group_leave_outbox WHERE our_group_did = m.did) \
          OR EXISTS (SELECT 1 FROM group_remove_outbox WHERE our_group_did = m.did) \
          OR EXISTS (\(Self.copyLeavesFrom))))
          """)
    }
  }

  /// How long what the person did stays queued before its mailbox owes it whatever the mailbox's
  /// last authentication says: the dial it was queued before may have got no answer.
  static let owingStuckAfterMs: Int64 = 5 * 60 * 1_000

  /// The DIDs of the mailboxes that hold something the person did which is newer than their last
  /// authentication, or still queued after `owingStuckAfterMs`: a deleted chat, a leave, a removal,
  /// an invite or its answer, a control frame of their chat that goes alone, a list the person said
  /// goes at once (not the copy to a peer's linked device), a message not sent yet, or a copy for another device that leaves from it alone. A leave that waits for its time is dated by that time. What waits for a link pair does
  /// not count: a report queued right after a mint must not bring its mailbox up early. Nothing
  /// dated after `now` counts, since a clock set back would keep it new for good.
  public func owing(now: Int64) async throws -> [String] {
    let alone: [ControlOutboxKind] = [.timer, .reaction, .pin, .edit, .confirm, .merge, .delete]
    let kinds = alone.map { "'\($0.rawValue)'" }.joined(separator: ", ")
    @Sendable func owed(_ at: String) -> String {
      "(\(at) > m.last_auth_at OR \(at) <= :stuck) AND \(at) <= :now"
    }
    let leave = """
      MAX(o.queued_at, IFNULL((SELECT not_before FROM group_leave_delay d \
      WHERE d.group_id = o.group_id AND d.our_group_did = o.our_group_did), 0))
      """
    return try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT m.did FROM mailboxes m WHERE \
          EXISTS (SELECT 1 FROM chat_delete_outbox o \
            WHERE o.our_did = m.did AND \(owed("o.queued_at"))) \
          OR EXISTS (SELECT 1 FROM group_leave_outbox o \
            WHERE o.our_group_did = m.did AND \(owed(leave))) \
          OR EXISTS (SELECT 1 FROM group_remove_outbox o \
            WHERE o.our_group_did = m.did AND \(owed("o.queued_at"))) \
          OR EXISTS (SELECT 1 FROM group_invite_answer_outbox o \
            WHERE o.our_group_did = m.did AND \(owed("o.queued_at"))) \
          OR EXISTS (SELECT 1 FROM group_invites o JOIN conversations c ON c.id = m.conversation \
            WHERE o.status = 'QUEUED' AND c.type = 'DIRECT' \
            AND instr(replace(c.participants, '\\u003d', '='), \
              '"' || o.invitee_pairwise_did || '"') > 0 AND \(owed("o.created_at"))) \
          OR EXISTS (SELECT 1 FROM group_roster_outbox o \
            WHERE o.group_id = m.conversation AND \(owed("o.queued_at"))) \
          OR EXISTS (SELECT 1 FROM message_control_outbox o \
            WHERE o.conversation_id = m.conversation AND (o.kind IN (\(kinds)) \
            OR (o.removal = \(RemovalTelling.atOnce) \
              AND NOT EXISTS (SELECT 1 FROM devices v \
              WHERE v.device_did = o.recipient_did AND v.root_did <> v.device_did))) \
            AND \(owed("o.queued_at"))) \
          OR EXISTS (SELECT 1 FROM messages x WHERE x.conversation_id = m.conversation \
            AND x.status IN ('SENDING', 'FAILED') AND x.scheduled_at IS NULL \
            AND x.deleted_at IS NULL AND \(owed("x.timestamp"))) \
          OR EXISTS (\(Self.copyLeavesFrom) AND \(owed("s.queued_at")))
          """, arguments: ["now": now, "stuck": now - Self.owingStuckAfterMs])
    }
  }

  /// Sets when the `mailbox-close` of the closed mailbox `did` is due; 0 when the mediator has
  /// confirmed it, after which nothing dials the DID again.
  @discardableResult
  public func setCloseAt(did: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET close_at = :at WHERE did = :did AND state = 'closed'",
        arguments: ["at": at, "did": did])
      return db.changesCount
    }
  }

  /// Whether `did` is a mailbox that is over: closed, and the mediator has confirmed it.
  public func isOver(did: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS (SELECT 1 FROM mailboxes \
          WHERE did = :did AND state = 'closed' AND close_at = 0)
          """,
        arguments: ["did": did]) ?? false
    }
  }

  /// The DID of every mailbox a link may be dialled for: one that is not closed, and a closed one
  /// whose `mailbox-close` is still owed. A closed mailbox the mediator has confirmed is not
  /// among them, or an AUTH on it would make the mediator admit it as new.
  public func dialableDids() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db, sql: "SELECT did FROM mailboxes WHERE state != 'closed' OR close_at > 0")
    }
  }

  /// Records that `did` is found with nothing naming it, at `at`, or that it is named again (0).
  @discardableResult
  public func setOrphanSeen(did: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET orphan_seen_at = :at WHERE did = :did",
        arguments: ["at": at, "did": did])
      return db.changesCount
    }
  }

  /// Drops the row of `did`: a mailbox that was never made.
  @discardableResult
  public func delete(did: String) async throws -> Int {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM mailboxes WHERE did = :did", arguments: ["did": did])
      return db.changesCount
    }
  }

  /// What a mailbox is called once its chat has moved back to the main account: the chat no longer
  /// runs on it, and it only receives until it is closed.
  private static let leaving = "(moves_to IS NOT NULL AND confirmed_at > 0)"

  /// The DID the main socket listens on beyond the chats' own, until it is closed: the old DID of
  /// every rotation that is not finished (bound, or answered and waiting to be closed), and the new
  /// main-account DID of every move back whose answer has not come.
  public func rotatingOldDids() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT replaces FROM mailboxes WHERE replaces IS NOT NULL AND state != :closed \
          UNION ALL SELECT moves_to FROM mailboxes WHERE moves_to IS NOT NULL \
          AND confirmed_at = 0 AND state != :closed
          """,
        arguments: ["closed": MailboxState.closed.rawValue])
    }
  }

  /// Every mailbox row.
  public func all() async throws -> [MailboxRecord] {
    try await database.read { db in try MailboxRecord.fetchAll(db) }
  }

  /// The mailbox that serves `conversation`, if one does.
  public func get(conversation: String) async throws -> MailboxRecord? {
    try await database.read { db in
      try MailboxRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM mailboxes WHERE conversation = :conversation AND state != :closed \
          AND NOT \(Self.leaving)
          """,
        arguments: ["conversation": conversation, "closed": MailboxState.closed.rawValue])
    }
  }

  /// The DID of the mailbox `conversation` runs on now, or nil (`runsOnMailbox`).
  public func runningMailbox(conversation: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db,
        sql:
          "SELECT did FROM mailboxes WHERE conversation = :conversation AND state = :active AND NOT \(Self.leaving)",
        arguments: ["conversation": conversation, "active": MailboxState.active.rawValue])
    }
  }

  /// Whether `conversation` runs on a mailbox now: an active one, which the chat's own DID is. A
  /// rotation that waits for the peer's first frame does not count, the chat still speaks from
  /// its old DID, and a mailbox the chat moved back from does not either.
  public func runsOnMailbox(conversation: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql:
          "SELECT EXISTS (SELECT 1 FROM mailboxes WHERE conversation = :conversation AND state = :active AND NOT \(Self.leaving))",
        arguments: ["conversation": conversation, "active": MailboxState.active.rawValue]) ?? false
    }
  }

  /// Binds `did` to `conversation` as the move of that chat off `oldDid`: it stays pending until
  /// the peer's first frame confirms it.
  @discardableResult
  public func bindRotation(did: String, conversation: String, oldDid: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET conversation = :conversation, replaces = :old WHERE did = :did",
        arguments: ["conversation": conversation, "old": oldDid, "did": did])
      return db.changesCount
    }
  }

  /// Records that the rebind of `did` left at `at`.
  @discardableResult
  public func recordRebindSent(did: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET rebind_sent_at = :at WHERE did = :did",
        arguments: ["at": at, "did": did])
      return db.changesCount
    }
  }

  /// Forgets the uploads of our items in the chat of `did` that are not through: their grant and
  /// target are of the account the chat ran on, so each is begun again on the one it runs on now.
  private static func forgetUnfinishedUploads(of did: String, _ db: Database) throws {
    try db.execute(
      sql: """
        UPDATE attachments SET blob_id = NULL, upload_url = NULL, transferred_bytes = 0, \
        transfer_state = CASE WHEN transfer_state = 'UPLOADING' THEN 'ENCRYPTED' \
        ELSE transfer_state END \
        WHERE uploaded_at IS NULL AND upload_url IS NOT NULL \
        AND conversation_id = (SELECT conversation FROM mailboxes WHERE did = :did) \
        AND message_id IN (SELECT id FROM messages WHERE wire_id = id)
        """,
      arguments: ["did": did])
  }

  /// Marks the uploaded items of the chat of `did` as no account's to delete any more
  /// (`AttachmentStore.deletableBlob`): the account it goes to did not upload them, and naming one
  /// would tie it to the one that did. They expire. `before` leaves out the items made since.
  private static func leaveBlobsToExpire(of did: String, before: Int64 = Int64.max, _ db: Database)
    throws
  {
    try db.execute(
      sql: """
        UPDATE attachments SET peer_delete_state = 'DONE' WHERE blob_id IS NOT NULL \
        AND message_timestamp <= :before \
        AND conversation_id = (SELECT conversation FROM mailboxes WHERE did = :did)
        """,
      arguments: ["before": before, "did": did])
  }

  /// The peer answered on `did`: the chat is on it, and its old DID is closed at `closeOldAt`.
  @discardableResult
  public func confirmRotation(did: String, closeOldAt: Int64, confirmedAt: Int64) async throws
    -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE mailboxes SET state = :active, old_close_at = :close, confirmed_at = :confirmed \
          WHERE did = :did AND replaces IS NOT NULL AND state = :pending
          """,
        arguments: [
          "active": MailboxState.active.rawValue, "close": closeOldAt, "confirmed": confirmedAt,
          "did": did,
          "pending": MailboxState.pending.rawValue,
        ])
      let changed = db.changesCount
      if changed > 0 {
        // First: a forgotten item has no blob, so the mark below passes it over
        try Self.forgetUnfinishedUploads(of: did, db)
        try Self.leaveBlobsToExpire(of: did, db)
      }
      return changed
    }
  }

  /// When the marks put on `did`'s socket are renewed next, in epoch milliseconds; 0 before one is
  /// drawn, nil for a DID with no row.
  public func renewDueAt(did: String) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT renew_due_at FROM mailboxes WHERE did = :did", arguments: ["did": did])
    }
  }

  /// Records when the marks put on `did`'s socket are renewed next.
  @discardableResult
  public func setRenewDue(did: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET renew_due_at = :at WHERE did = :did",
        arguments: ["at": at, "did": did])
      return db.changesCount
    }
  }

  /// The rotations whose old DID is to be closed by `now`.
  public func closingDue(now: Int64) async throws -> [MailboxRecord] {
    try await database.read { db in
      try MailboxRecord.fetchAll(
        db,
        sql:
          "SELECT * FROM mailboxes WHERE replaces IS NOT NULL AND old_close_at > 0 AND old_close_at <= :now",
        arguments: ["now": now])
    }
  }

  /// The old DID of `did` is closed: the rotation is over.
  @discardableResult
  public func finishRotation(did: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE mailboxes SET replaces = NULL, old_close_at = 0 WHERE did = :did",
        arguments: ["did": did])
      return db.changesCount
    }
  }

  /// The active 1:1 chats with no mailbox, a rotation in flight included: the ones still to move.
  public func unmovedDirectChats() async throws -> [ConversationRecord] {
    try await database.read { db in
      try ConversationRecord.fetchAll(
        db,
        sql: """
          SELECT c.* FROM conversations c WHERE c.type = 'DIRECT' AND c.status = 'ACTIVE' \
          AND NOT EXISTS (SELECT 1 FROM mailboxes m WHERE m.conversation = c.id AND m.state != 'closed') \
          ORDER BY c.id
          """)
    }
  }

  /// The active groups of ours with no mailbox, a rotation in flight included: the ones still to
  /// move. A group we left has no member row of ours and is not one.
  public func unmovedGroups() async throws -> [ConversationRecord] {
    try await database.read { db in
      try ConversationRecord.fetchAll(
        db,
        sql: """
          SELECT c.* FROM conversations c WHERE c.type = 'GROUP' AND c.status = 'ACTIVE' \
          AND EXISTS (SELECT 1 FROM group_members g WHERE g.group_id = c.id AND g.is_self = 1) \
          AND NOT EXISTS (SELECT 1 FROM mailboxes m WHERE m.conversation = c.id AND m.state != 'closed') \
          ORDER BY c.id
          """)
    }
  }

  /// The move of a chat that cannot happen any more (a group we left): `did` is named by nothing,
  /// so the orphan sweep closes it.
  @discardableResult
  public func releaseRotation(did: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE mailboxes SET conversation = NULL, replaces = NULL, old_close_at = 0, \
          rebind_sent_at = 0 WHERE did = :did
          """,
        arguments: ["did": did])
      return db.changesCount
    }
  }

  /// The rotation of `conversation` that has not closed its old DID yet, if any.
  public func rotation(conversation: String) async throws -> MailboxRecord? {
    try await database.read { db in
      try MailboxRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM mailboxes WHERE conversation = :conversation AND replaces IS NOT NULL \
          AND state != 'closed' LIMIT 1
          """,
        arguments: ["conversation": conversation])
    }
  }

  /// The confirmed rotation whose old DID is `oldDid`, if it is still open.
  public func confirmedRotation(oldDid: String) async throws -> MailboxRecord? {
    try await database.read { db in
      try MailboxRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM mailboxes WHERE replaces = :old AND old_close_at > 0 AND state = 'active' \
          LIMIT 1
          """,
        arguments: ["old": oldDid])
    }
  }

  /// The direct chats that moved onto a mailbox and whose old DID is still open.
  public func confirmedChatRotations() async throws -> [MailboxRecord] {
    try await database.read { db in
      try MailboxRecord.fetchAll(
        db,
        sql: """
          SELECT m.* FROM mailboxes m JOIN conversations c ON c.id = m.conversation \
          WHERE m.replaces IS NOT NULL AND m.old_close_at > 0 AND m.state = 'active' \
          AND c.type = 'DIRECT'
          """)
    }
  }

  /// The groups that moved and whose old DID is still open.
  public func confirmedGroupRotations() async throws -> [MailboxRecord] {
    try await database.read { db in
      try MailboxRecord.fetchAll(
        db,
        sql: """
          SELECT m.* FROM mailboxes m JOIN conversations c ON c.id = m.conversation \
          WHERE m.replaces IS NOT NULL AND m.old_close_at > 0 AND m.state = 'active' \
          AND c.type = 'GROUP'
          """)
    }
  }

  /// The rotations that left and wait for the peer's first frame.
  public func pendingRotations() async throws -> [MailboxRecord] {
    try await database.read { db in
      try MailboxRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM mailboxes WHERE replaces IS NOT NULL AND old_close_at = 0 \
          AND state = 'pending' AND conversation IS NOT NULL
          """)
    }
  }

  // MARK: Moving a chat back to the main account

  /// The mailboxes that serve an active chat or a group of ours and have no move under way, each
  /// with its conversation: the ones a lower level moves back, which of them the migrator keeps is
  /// its own check of the chat's DID.
  public func movableBack() async throws -> [(mailboxDid: String, conversation: ConversationRecord)]
  {
    try await database.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT m.did AS mailbox_did, c.* FROM mailboxes m JOIN conversations c ON c.id = m.conversation \
          WHERE m.state = 'active' AND m.replaces IS NULL AND m.moves_to IS NULL \
          AND ((c.type = 'DIRECT' AND c.status = 'ACTIVE') OR (c.type = 'GROUP' AND c.status = 'ACTIVE' \
          AND EXISTS (SELECT 1 FROM group_members g WHERE g.group_id = c.id AND g.is_self = 1))) \
          ORDER BY c.id
          """)
      return try rows.map {
        (mailboxDid: $0["mailbox_did"], conversation: try ConversationRecord(row: $0))
      }
    }
  }

  /// Starts the move of `did`'s chat back to `newDid`, a DID of the main account: the three stamps
  /// of an earlier move of this row are zeroed in the same statement, or the new move would read as
  /// confirmed at once.
  ///
  /// - Returns: How many rows it changed; none when the row has a move under way or is not active.
  @discardableResult
  public func bindMoveBack(did: String, newDid: String) async throws -> Int {
    try await database.write { db in
      // When the mailbox took the chat over goes with this write, so what it did not upload is
      // marked first
      if let since = try Int64.fetchOne(
        db, sql: "SELECT confirmed_at FROM mailboxes WHERE did = :did", arguments: ["did": did]),
        since > 0
      {
        try Self.leaveBlobsToExpire(of: did, before: since, db)
      }
      try db.execute(
        sql: """
          UPDATE mailboxes SET moves_to = :new, rebind_sent_at = 0, confirmed_at = 0, old_close_at = 0 \
          WHERE did = :did AND replaces IS NULL AND moves_to IS NULL AND state = 'active'
          """,
        arguments: ["new": newDid, "did": did])
      return db.changesCount
    }
  }

  /// The peer answered on the new DID of the move back of `did`: the chat is on it, and the mailbox
  /// is closed at `closeOldAt`.
  @discardableResult
  public func confirmMoveBack(did: String, closeOldAt: Int64, confirmedAt: Int64) async throws
    -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE mailboxes SET old_close_at = :close, confirmed_at = :confirmed \
          WHERE did = :did AND moves_to IS NOT NULL AND confirmed_at = 0
          """,
        arguments: ["close": closeOldAt, "confirmed": confirmedAt, "did": did])
      let changed = db.changesCount
      if changed > 0 {
        // First: a forgotten item has no blob, so the mark below passes it over
        try Self.forgetUnfinishedUploads(of: did, db)
        try Self.leaveBlobsToExpire(of: did, db)
      }
      return changed
    }
  }

  /// Ends the move back of `did` that nobody answered: the mailbox is the chat's again.
  @discardableResult
  public func abandonMoveBack(did: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE mailboxes SET moves_to = NULL, rebind_sent_at = 0, old_close_at = 0 \
          WHERE did = :did AND moves_to IS NOT NULL AND confirmed_at = 0
          """,
        arguments: ["did": did])
      return db.changesCount
    }
  }

  /// The moves back that wait for the peer's first frame on the new DID.
  public func pendingMovesBack() async throws -> [MailboxRecord] {
    try await database.read { db in
      try MailboxRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM mailboxes WHERE moves_to IS NOT NULL AND confirmed_at = 0 \
          AND state = 'active' AND conversation IS NOT NULL
          """)
    }
  }

  /// The moves back whose mailbox is to be closed by `now`.
  public func backClosingDue(now: Int64) async throws -> [MailboxRecord] {
    try await database.read { db in
      try MailboxRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM mailboxes WHERE moves_to IS NOT NULL AND confirmed_at > 0 \
          AND old_close_at > 0 AND old_close_at <= :now AND state = 'active'
          """,
        arguments: ["now": now])
    }
  }

  /// The groups that moved back and whose mailbox is still open.
  public func confirmedGroupMovesBack() async throws -> [MailboxRecord] {
    try await database.read { db in
      try MailboxRecord.fetchAll(
        db,
        sql: """
          SELECT m.* FROM mailboxes m JOIN conversations c ON c.id = m.conversation \
          WHERE m.moves_to IS NOT NULL AND m.confirmed_at > 0 AND m.old_close_at > 0 \
          AND m.state = 'active' AND c.type = 'GROUP'
          """)
    }
  }

  /// The confirmed move back whose mailbox is `did`, if it is still open.
  public func confirmedMoveBack(mailboxDid did: String) async throws -> MailboxRecord? {
    try await database.read { db in
      try MailboxRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM mailboxes WHERE did = :did AND moves_to IS NOT NULL AND confirmed_at > 0 \
          AND old_close_at > 0 AND state = 'active'
          """,
        arguments: ["did": did])
    }
  }

  /// The move back whose new DID is `newDid`, if one is under way.
  public func moveBack(newDid: String) async throws -> MailboxRecord? {
    try await database.read { db in
      try MailboxRecord.fetchOne(
        db, sql: "SELECT * FROM mailboxes WHERE moves_to = :new AND state != 'closed'",
        arguments: ["new": newDid])
    }
  }

  /// The move back of `conversation` that has not closed its mailbox yet, if any.
  public func moveBack(conversation: String) async throws -> MailboxRecord? {
    try await database.read { db in
      try MailboxRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM mailboxes WHERE conversation = :conversation AND moves_to IS NOT NULL \
          AND state != 'closed' LIMIT 1
          """,
        arguments: ["conversation": conversation])
    }
  }

  /// The DID that a chat or a group speaks from while its move to `newDid` waits for the peer's
  /// answer: the old DID of a move onto a mailbox, or the mailbox of a move back. Nil when `newDid`
  /// is the new DID of no move that is waiting.
  public func ownDidOfMove(to newDid: String) async throws -> String? {
    try await database.read { db in try Self.ownDidOfMove(to: newDid, in: db) }
  }

  /// `ownDidOfMove(to:)` read in a transaction of the caller's.
  static func ownDidOfMove(to newDid: String, in db: Database) throws -> String? {
    try String.fetchOne(
      db,
      sql: """
        SELECT CASE WHEN moves_to IS NOT NULL THEN did ELSE replaces END FROM mailboxes \
        WHERE state != 'closed' AND confirmed_at = 0 AND ((moves_to = :new) \
        OR (did = :new AND replaces IS NOT NULL AND state = 'pending'))
        """,
      arguments: ["new": newDid])
  }

  /// The new DID of every move back that waits for its answer: advertised on the main socket
  /// before the answer comes.
  public func movingBack() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT moves_to FROM mailboxes WHERE moves_to IS NOT NULL AND confirmed_at = 0 \
          AND state = 'active'
          """)
    }
  }

  /// Brings the close of a forward rotation's old DID forward to `at`, for a chat that stays on the
  /// main account now that the level fell: the old DID is only held until its last frame comes.
  @discardableResult
  public func hastenOldClose(did: String, at: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE mailboxes SET old_close_at = :at WHERE did = :did AND replaces IS NOT NULL \
          AND old_close_at > :at AND state = 'active'
          """,
        arguments: ["at": at, "did": did])
      return db.changesCount
    }
  }

  /// The wake key of every mailbox that is not closed and the epoch milliseconds its chat is muted
  /// until (0 when it is not), read again as either changes.
  public func observeWakeKeys() -> AsyncThrowingStream<
    [(key: Data, mutedUntilMs: Int64)], any Error
  > {
    database.observe { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT m.wake_key AS key, \
          CASE WHEN c.blocked = 1 THEN \(Int64.max) ELSE COALESCE(c.muted_until, 0) END AS muted \
          FROM mailboxes m LEFT JOIN conversations c ON c.id = m.conversation \
          WHERE m.state != 'closed' ORDER BY m.rowid
          """
      ).map { (key: $0["key"] as Data, mutedUntilMs: $0["muted"] as Int64) }
    }
  }

  /// The DID of the peer that may ring `did`: the other participant of the `ACTIVE` `DIRECT`
  /// conversation the mailbox serves, unless its contact is blocked. Read again as the conversation
  /// changes.
  public func observeCallPeer(did: String) -> AsyncThrowingStream<String?, any Error> {
    database.observe { db in
      guard
        let row = try ConversationRecord.fetchOne(
          db,
          sql: """
            SELECT c.* FROM conversations c JOIN mailboxes m ON m.conversation = c.id \
            WHERE m.did = ? AND m.state != 'closed' AND NOT \(Self.leaving)
            """,
          arguments: [did]),
        row.type == "DIRECT", row.status == "ACTIVE", !row.blocked
      else { return nil }
      return ConversationMapper.toDomainModel(row, lastMessage: nil, log: NyxLog(.persistence))
        .participants.first(where: { !$0.isCurrentUser })?.userId
    }
  }

  /// The ids of the conversations that run on an active mailbox, read again as they change.
  public func observeConversationIds() -> AsyncThrowingStream<Set<String>, any Error> {
    database.observe { db in
      Set(
        try String.fetchAll(
          db,
          sql:
            "SELECT conversation FROM mailboxes WHERE conversation IS NOT NULL AND state = 'active' AND NOT \(Self.leaving)"
        ))
    }
  }

  /// What decides whether the main socket has anything to do, as counts: the chats, the group
  /// members, the mailboxes that are not closed and those that are active, and the rotations in
  /// flight. A chat that is deleted, a mailbox that is closed and a rotation that ends each change
  /// one of them, so the value differs after each; it is read again as they change.
  public func observeSocketDemand() -> AsyncThrowingStream<[Int], any Error> {
    database.observe { db in
      let row = try Row.fetchOne(
        db,
        sql: """
          SELECT \
          (SELECT COUNT(*) FROM conversations) AS chats, \
          (SELECT COUNT(*) FROM group_members) AS members, \
          (SELECT COUNT(*) FROM mailboxes WHERE state != 'closed') AS open, \
          (SELECT COUNT(*) FROM mailboxes WHERE state = 'active') AS active, \
          (SELECT COUNT(*) FROM mailboxes WHERE state != 'closed' \
           AND (replaces IS NOT NULL OR (moves_to IS NOT NULL AND confirmed_at = 0))) AS rotating
          """)
      return ["chats", "members", "open", "active", "rotating"].map { (name: String) -> Int in
        row?[name] ?? 0
      }
    }
  }

  private static let quietMovePrefix = "quiet-move:"

  /// Notes whether the contact of `conversation` did not follow its move. The note is a row of
  /// `sync_revs`, which holds what only this device knows of a chat and which no backup carries.
  public func setQuietMove(conversation: String, _ quiet: Bool) async throws {
    try await database.write { db in
      try db.execute(
        sql: quiet
          ? "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, 1)"
          : "DELETE FROM sync_revs WHERE key = ?",
        arguments: [Self.quietMovePrefix + conversation])
    }
  }

  /// How many 1:1 chats there are, how many of them are on a mailbox, how many wait for the
  /// contact to answer their move onto one and how many wait for it to answer their move back, and
  /// how many are left to move either way whose contact did not follow (those wait no more),
  /// read again as they change. A hidden chat is not counted: "0 of 5" beside a list of 3 would
  /// show that hidden chats exist. It moves with the rest all the same. A linked device moves no chat,
  /// so it has none to count.
  public func observeProgress() -> AsyncThrowingStream<
    (moved: Int, total: Int, waiting: Int, waitingBack: Int, quiet: Int, quietBack: Int), any Error
  > {
    let quietMove = "'\(Self.quietMovePrefix)' || c.id IN (SELECT key FROM sync_revs)"
    let onMailbox =
      "EXISTS (SELECT 1 FROM mailboxes m WHERE m.conversation = c.id AND m.state = 'active' AND NOT \(Self.leaving))"
    return database.observe { db in
      if try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM own_devices WHERE main = 1)")
        == true
      {
        return (moved: 0, total: 0, waiting: 0, waitingBack: 0, quiet: 0, quietBack: 0)
      }
      let row = try Row.fetchOne(
        db,
        sql: """
          SELECT \
          (SELECT COUNT(*) FROM conversations WHERE type = 'DIRECT' AND status = 'ACTIVE' AND is_hidden = 0) AS total, \
          (SELECT COUNT(*) FROM mailboxes m JOIN conversations c ON c.id = m.conversation \
           WHERE m.state = 'active' AND NOT \(Self.leaving) \
           AND c.type = 'DIRECT' AND c.status = 'ACTIVE' AND c.is_hidden = 0) AS moved, \
          (SELECT COUNT(*) FROM mailboxes m JOIN conversations c ON c.id = m.conversation \
           WHERE m.state = 'pending' AND m.replaces IS NOT NULL AND m.rebind_sent_at > 0 \
           AND NOT \(quietMove) \
           AND c.type = 'DIRECT' AND c.status = 'ACTIVE' AND c.is_hidden = 0) AS waiting, \
          (SELECT COUNT(*) FROM mailboxes m JOIN conversations c ON c.id = m.conversation \
           WHERE m.state = 'active' AND m.moves_to IS NOT NULL AND m.rebind_sent_at > 0 \
           AND m.confirmed_at = 0 AND NOT \(quietMove) \
           AND c.type = 'DIRECT' AND c.status = 'ACTIVE' AND c.is_hidden = 0) AS waitingBack, \
          (SELECT COUNT(*) FROM conversations c WHERE \(quietMove) AND NOT \(onMailbox) \
           AND c.type = 'DIRECT' AND c.status = 'ACTIVE' AND c.is_hidden = 0) AS quiet, \
          (SELECT COUNT(*) FROM conversations c WHERE \(quietMove) AND \(onMailbox) \
           AND c.type = 'DIRECT' AND c.status = 'ACTIVE' AND c.is_hidden = 0) AS quietBack
          """)
      let moved: Int = row?["moved"] ?? 0
      let total: Int = row?["total"] ?? 0
      let waiting: Int = row?["waiting"] ?? 0
      let waitingBack: Int = row?["waitingBack"] ?? 0
      let quiet: Int = row?["quiet"] ?? 0
      let quietBack: Int = row?["quietBack"] ?? 0
      return (
        moved: moved, total: total, waiting: waiting, waitingBack: waitingBack, quiet: quiet,
        quietBack: quietBack
      )
    }
  }
}
