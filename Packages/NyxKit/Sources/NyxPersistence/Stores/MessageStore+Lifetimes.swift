import Foundation
import GRDB
import NyxFoundation

/// Message lifetimes: expiry and view once.
extension MessageStore {
  /// How long a message that is still waiting to go out stays after its send, once its time has
  /// run out: 30 days, then it is deleted unsent.
  static let waitingGiveUpMs: Int64 = 30 * 24 * 60 * 60 * 1000

  /// When the sweep takes a row with a clock. A row still waiting to go out (`SENDING`, `FAILED`,
  /// or a group message with a recipient copy that waits for a session) has been hidden since its
  /// time ran out but is kept until it goes out, so that the peer still gets it; it is taken
  /// `waitingGiveUpMs` after its send at the latest. The send is the time the clock started at,
  /// `expires_at` less the lifetime, which a message sent again as a new one keeps.
  static let sqlDueAt =
    "(CASE WHEN status IN ('SENDING', 'FAILED') OR EXISTS (SELECT 1 FROM message_recipients "
    + "WHERE message_recipients.message_id = messages.id "
    + "AND message_recipients.status = 'AWAITING_SESSION') "
    + "THEN expires_at + MAX(0, \(waitingGiveUpMs) - COALESCE(ttl_secs, 0) * 1000) "
    + "ELSE expires_at END)"

  /// The earliest time any message of a direct or group chat is due to go, or nil when no clock
  /// runs. It emits again whenever a message row changes, so a clock that starts (a send settles, a
  /// chat is read) moves the next sweep.
  public func observeNextExpiry() -> AsyncThrowingStream<Int64?, any Error> {
    database.observe { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT MIN(\(Self.sqlDueAt)) FROM messages WHERE expires_at IS NOT NULL \
          AND conversation_id IN (SELECT id FROM conversations WHERE type IN ('DIRECT', 'GROUP'))
          """)
    }
  }

  /// The earliest time still ahead at which a message of any chat runs out of time, or nil when
  /// none does: when the chat and its list hide a row that waits for the sweep. It emits again
  /// whenever a message row changes.
  public func observeNextClock() -> AsyncThrowingStream<Int64?, any Error> {
    database.observe { db in
      try Int64.fetchOne(
        db, sql: "SELECT MIN(expires_at) FROM messages WHERE expires_at > \(Self.sqlNowMs)")
    }
  }

  /// The earliest time after `now` at which a message runs out of time, or nil when none does.
  public func nextClock(after now: Int64) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT MIN(expires_at) FROM messages WHERE expires_at > :now",
        arguments: ["now": now])
    }
  }

  /// Whether the row of `messageId` is gone: the sweep took it, or the user did.
  public func isGone(_ messageId: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT NOT EXISTS (SELECT 1 FROM messages WHERE id = :messageId)",
        arguments: ["messageId": messageId]) ?? false
    }
  }

  /// The messages of direct and group chats whose time ran out at `now`, oldest first, at most
  /// `limit`: not a whistle thread's or a note's, not one with an item still in transfer, which
  /// the next sweep takes once the transfer ends, and not one still waiting to go out (`sqlDueAt`).
  public func getDueMessages(now: Int64, limit: Int) async throws -> [MessageRecord] {
    try await database.read { db in
      try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE expires_at IS NOT NULL AND \(Self.sqlDueAt) <= :now \
          AND conversation_id IN (SELECT id FROM conversations WHERE type IN ('DIRECT', 'GROUP')) \
          AND NOT EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id \
          AND attachments.transfer_state IN \(Self.inTransfer)) \
          ORDER BY expires_at ASC LIMIT :limit
          """,
        arguments: ["now": now, "limit": limit])
    }
  }

  /// How many messages are past their time at `now` and held back by an item in transfer.
  public func countHeldBack(now: Int64) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) FROM messages WHERE expires_at IS NOT NULL AND \(Self.sqlDueAt) <= :now \
          AND conversation_id IN (SELECT id FROM conversations WHERE type IN ('DIRECT', 'GROUP')) \
          AND EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id \
          AND attachments.transfer_state IN \(Self.inTransfer))
          """,
        arguments: ["now": now]) ?? 0
    }
  }

  /// Starts the clock of `messageId` at its send when it is left waiting for the other side: a
  /// message with a lifetime and no time yet, still `SENDING`, goes at now plus its lifetime
  /// whether or not it has gone out by then. A row that has a time keeps it.
  @discardableResult
  public func startClockWhileWaiting(messageId: String) async throws -> Int {
    try await change(
      """
      UPDATE messages SET expires_at = \(Self.sqlNowMs) + ttl_secs * 1000 WHERE id = :messageId \
      AND status = 'SENDING' AND expires_at IS NULL AND ttl_secs IS NOT NULL
      """,
      ["messageId": messageId])
  }

  /// The messages of direct and group chats that another device of ours sent and that have a
  /// lifetime and no time.
  private static let syncedWithoutClock =
    "from_sync = 1 AND expires_at IS NULL AND ttl_secs IS NOT NULL "
    + "AND status IN ('SENT', 'DELIVERED', 'READ') "
    + "AND conversation_id IN (SELECT id FROM conversations WHERE type IN ('DIRECT', 'GROUP'))"

  /// Starts the clock of every message of `syncedWithoutClock`: it goes its lifetime after the time
  /// of its row, which is never counted from later than `now`. It looks in a read first, and writes
  /// only when there is such a row. One pass over the table: no index narrows these rows, and one
  /// on `expires_at` would visit nearly all of them out of order.
  ///
  /// - Returns: how many clocks it started.
  @discardableResult
  public func startClocksOfSynced(now: Int64) async throws -> Int {
    let missing = try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: "SELECT EXISTS(SELECT 1 FROM messages NOT INDEXED WHERE \(Self.syncedWithoutClock))")
        ?? false
    }
    if !missing { return 0 }
    return try await change(
      """
      UPDATE messages NOT INDEXED SET expires_at = MIN(timestamp, :now) + ttl_secs * 1000 \
      WHERE \(Self.syncedWithoutClock)
      """,
      ["now": now])
  }

  /// Drops the copies of the messages `messageIds` that wait for another device, in one pass over
  /// that queue: what a removal of several does first, passing `purgingCopies: false` for each.
  public func purgeQueuedCopies(messageIds: [String]) async throws {
    try await database.write { db in
      for start in stride(from: 0, to: messageIds.count, by: 500) {
        let list = SQLListParameter(
          "messageId", Array(messageIds[start..<min(start + 500, messageIds.count)]))
        try SyncOutboxPurge.messages(where: "id IN (\(list.placeholders))", list.arguments, db)
      }
    }
  }

  /// Drops the copy of the view-once message `messageId` that waits for another device, once it has
  /// been looked at. What was done to it stays.
  public func purgeQueuedCopy(ofViewOnce messageId: String) async throws {
    try await database.write { db in try SyncOutboxPurge.original(of: messageId, db) }
  }

  /// Deletes the row of `messageId`; its items, previews, recipients, thumbnail and reactions go
  /// with it by foreign key.
  @discardableResult
  public func deleteMessageById(_ messageId: String, purgingCopies: Bool = true) async throws -> Int
  {
    try await database.write { db in
      if purgingCopies {
        try SyncOutboxPurge.messages(where: "id = :messageId", ["messageId": messageId], db)
      }
      try db.execute(
        sql: "DELETE FROM messages WHERE id = :messageId", arguments: ["messageId": messageId])
      return db.changesCount
    }
  }

  /// Removes the control-outbox rows that name the message `senderDid` sent as `wireId`, except
  /// the `DELETE` rows: those ask the peers to remove a message of ours, and stay owed until the
  /// mediator ACKed them, whether or not the placeholder of that message is still here.
  @discardableResult
  public func deleteControlOutboxExceptDeletesFor(senderDid: String, wireId: String) async throws
    -> Int
  {
    try await change(
      """
      DELETE FROM message_control_outbox WHERE target_sender_did = :senderDid \
      AND target_wire_id = :wireId AND kind <> 'DELETE'
      """,
      ["senderDid": senderDid, "wireId": wireId])
  }

  /// Erases `messageId` in place and stamps it deleted at `deletedAt`, while it is not deleted
  /// yet: the content, link preview, quote, reply reference and attachment references are cleared,
  /// and every other column stays, the status, time, sender and lifetime above all. The row stays
  /// as the placeholder of a message deleted for everyone.
  ///
  /// - Returns: 1 when this call erased the row, 0 when it is gone or was erased before.
  @discardableResult
  public func markErased(messageId: String, deletedAt: Int64, purgingCopies: Bool = true)
    async throws -> Int
  {
    try await database.write { db in
      if purgingCopies {
        try SyncOutboxPurge.messages(where: "id = :messageId", ["messageId": messageId], db)
      }
      try db.execute(
        sql: """
          UPDATE messages SET content = '', deleted_at = :deletedAt, link_preview = NULL, \
          mentions = NULL, reply_quote = NULL, reply_to_message_id = NULL, \
          attachment_references = NULL WHERE id = :messageId AND deleted_at IS NULL
          """,
        arguments: ["messageId": messageId, "deletedAt": deletedAt])
      return db.changesCount
    }
  }

  /// The rows of `conversationId` with one of `messageIds`, in no particular order; an id with no
  /// such row is absent. The caller keeps the list under SQLite's limit on bound variables.
  public func getMessagesByIds(conversationId: String, messageIds: [String]) async throws
    -> [MessageRecord]
  {
    try await database.read { db in
      let list = SQLListParameter("messageId", messageIds)
      return try MessageRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM messages WHERE conversation_id = :conversationId \
          AND id IN (\(list.placeholders))
          """,
        arguments: ["conversationId": conversationId] &+ list.arguments)
    }
  }

  /// The ids among `messageIds` of `conversationId` that hold a whistle blob still owed a delete
  /// on the mediator, at `now`: an item whose gateway reported `fetched` and whose `blob-delete`
  /// is not answered (`peer_delete_state` `PENDING`), or one the organisation can still fetch
  /// (`whistleBlobFetchable`). The row carries that debt, so a delete for me keeps it.
  public func getIdsHoldingBlobDebt(conversationId: String, messageIds: [String], now: Int64)
    async throws -> [String]
  {
    try await database.read { db in
      let list = SQLListParameter("messageId", messageIds)
      return try String.fetchAll(
        db,
        sql: """
          SELECT messages.id FROM messages WHERE messages.conversation_id = :conversationId \
          AND messages.id IN (\(list.placeholders)) \
          AND EXISTS (SELECT 1 FROM attachments WHERE attachments.message_id = messages.id \
          AND (attachments.peer_delete_state = 'PENDING' OR (\(Self.whistleBlobFetchable))))
          """,
        arguments: ["conversationId": conversationId, "now": now] &+ list.arguments)
    }
  }

  /// Sets `viewedAt` on a received view-once message, once: the compare-and-set that decides who
  /// opens it. A message of our own never opens (it has the local id it travels under, which a
  /// received one never has), and neither does a deleted one.
  ///
  /// - Returns: 1 when this call is the open, 0 for a second open or a row that cannot open.
  public func markViewed(messageId: String, viewedAt: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE messages SET viewed_at = :viewedAt WHERE id = :messageId AND view_once = 1 \
          AND viewed_at IS NULL AND deleted_at IS NULL AND wire_id <> id
          """,
        arguments: ["messageId": messageId, "viewedAt": viewedAt])
      return db.changesCount
    }
  }

  /// The received view-once messages that were opened and still hold an item, none of them
  /// downloading: what a close that never ran left behind.
  public func getOpenedViewOnceWithItems() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db, sql: "SELECT id FROM messages WHERE \(Self.viewOnceOpenedWithItems)")
    }
  }

  /// Our own view-once messages of direct and group chats whose item has no use any more: the
  /// mediator took the message and no recipient copy is owed or waits for a session. A received
  /// item is never `UPLOADED`, which is what tells our message from one we were sent.
  public func getSentViewOnceReadyToConsume() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db, sql: "SELECT id FROM messages WHERE \(Self.viewOnceSentAndDone)")
    }
  }

  /// How many view-once messages hold an item that `getOpenedViewOnceWithItems()` or
  /// `getSentViewOnceReadyToConsume()` would name; emits again as it moves.
  public func observeViewOnceBacklog() -> AsyncThrowingStream<Int, any Error> {
    database.observe { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) FROM messages WHERE (\(Self.viewOnceOpenedWithItems)) \
          OR (\(Self.viewOnceSentAndDone))
          """) ?? 0
    }
  }

  /// Clears the content of `messageId`, a view-once message whose item was consumed: the row stays
  /// as the "Opened" line.
  @discardableResult
  public func clearViewOnceContent(_ messageId: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE messages SET content = '' WHERE id = :messageId AND view_once = 1",
        arguments: ["messageId": messageId])
      return db.changesCount
    }
  }

  /// Stamps the lifetime `ttlSecs` on `messageId` while its clock has not started and it has not
  /// gone out, so a send that is built after the chat's setting changed carries the setting it
  /// goes out with. A row that went out keeps the lifetime it went out with, none included: it
  /// never starts a clock after that, so a lifetime written now would only make the peer's copy
  /// run one that ours does not.
  @discardableResult
  public func stampLifetime(messageId: String, ttlSecs: Int?) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE messages SET ttl_secs = :ttlSecs WHERE id = :messageId AND expires_at IS NULL \
          AND status NOT IN ('SENT', 'DELIVERED', 'READ')
          """,
        arguments: ["messageId": messageId, "ttlSecs": ttlSecs])
      return db.changesCount
    }
  }
}
