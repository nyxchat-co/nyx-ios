import Foundation
import GRDB
import NyxDomain
import NyxProtocol

/// The sync tables (`sync_outbox`, `sync_revs`): the queue of items owed to each other device of the
/// account, and the newest revision seen of the state that carries one.
public struct SyncStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  // MARK: - Outbox

  /// Queues `body`, one `kind` item about `conversationId`, for `deviceId`. A `read`, `conv` or
  /// `settings` item replaces the one of the same chat still queued for that device, since only the
  /// last state matters; any other kind is appended. A `recv` of a message that is gone here
  /// already is not queued. With `capped`, copies of the chat make room past the limits of
  /// `SyncOutboxPurge`.
  public func enqueue(
    deviceId: String, kind: String, conversationId: String?, body: String, now: Int64,
    replacing: Bool, capped: Bool = false, author: String? = nil
  ) async throws {
    try await database.write { db in
      // `author` is who wrote the message of an item that names nobody: a `sent` one passed on
      if kind == "recv" || author != nil,
        try SyncOutboxPurge.isOfGoneMessage(body, from: author, now: now, db)
      {
        return
      }
      // A chat that ended after its rows were read: `removeContactItems` has run
      if kind == "contact", try Self.isOfGoneChat(body, db) { return }
      if replacing {
        try db.execute(
          sql: """
            DELETE FROM sync_outbox WHERE device_id = :device AND kind = :kind \
            AND conversation_id IS :conversation
            """,
          arguments: ["device": deviceId, "kind": kind, "conversation": conversationId])
      }
      var row = SyncOutboxRecord(
        deviceId: deviceId, kind: kind, conversationId: conversationId, body: body, queuedAt: now)
      try row.insert(db)
      if capped, kind == "sent" || kind == "recv", let conversationId {
        try SyncOutboxPurge.cap(deviceId: deviceId, conversationId: conversationId, db)
      }
    }
  }

  /// Queues an item that replaces the one of its `kind` and chat still queued for `deviceId`, with
  /// `body` made from that one in the same transaction, so that none is dropped unread by it. Nil
  /// leaves the queue as it is. A `conv` row that tells of an act (`unread`, `share_avatar`) is not
  /// replaced: a later state does not repeat it, and it keeps its place in the queue.
  public func replace(
    deviceId: String, kind: String, conversationId: String?, now: Int64,
    body: @escaping @Sendable (_ queued: String?) -> String?
  ) async throws {
    try await database.write { db in
      let chat: StatementArguments = [
        "device": deviceId, "kind": kind, "conversation": conversationId,
      ]
      let replaced = """
        device_id = :device AND kind = :kind AND conversation_id IS :conversation \
        AND json_extract(body, '$.unread') IS NULL \
        AND json_extract(body, '$.share_avatar') IS NULL
        """
      let queued = try String.fetchOne(
        db, sql: "SELECT body FROM sync_outbox WHERE \(replaced) ORDER BY id LIMIT 1",
        arguments: chat)
      guard let body = body(queued) else { return }
      try db.execute(sql: "DELETE FROM sync_outbox WHERE \(replaced)", arguments: chat)
      var row = SyncOutboxRecord(
        deviceId: deviceId, kind: kind, conversationId: conversationId, body: body, queuedAt: now)
      try row.insert(db)
    }
  }

  /// Whether the `contact` item `body` tells of a chat this phone no longer has.
  private static func isOfGoneChat(_ body: String, _ db: Database) throws -> Bool {
    try Bool.fetchOne(
      db,
      sql: """
        SELECT NOT EXISTS (SELECT 1 FROM conversations \
        WHERE id = json_extract(:body, '$.rows[0].conv'))
        """,
      arguments: ["body": body]) ?? false
  }

  /// Drops the queued `contact` items that tell of the chat `conversationId`, and says whether
  /// there was one.
  public func removeContactItems(conversationId: String) async throws -> Bool {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM sync_outbox WHERE kind = 'contact' \
          AND json_extract(body, '$.rows[0].conv') = :conversation
          """,
        arguments: ["conversation": conversationId])
      return db.changesCount > 0
    }
  }

  /// Queues what `deviceId` is owed in the chats again, in its order, behind all the rest it is
  /// owed.
  public func moveChatItemsBehind(deviceId: String) async throws {
    try await database.write { db in
      guard
        let last = try Int64.fetchOne(
          db, sql: "SELECT MAX(id) FROM sync_outbox WHERE device_id = :device",
          arguments: ["device": deviceId])
      else { return }
      try db.execute(
        sql: """
          INSERT INTO sync_outbox (device_id, kind, conversation_id, body, queued_at) \
          SELECT device_id, kind, conversation_id, body, queued_at FROM sync_outbox \
          WHERE device_id = :device AND conversation_id IS NOT NULL ORDER BY id
          """,
        arguments: ["device": deviceId])
      try db.execute(
        sql: """
          DELETE FROM sync_outbox \
          WHERE device_id = :device AND conversation_id IS NOT NULL AND id <= :last
          """,
        arguments: ["device": deviceId, "last": last])
    }
  }

  /// The queued row of `kind` for `deviceId` about `conversationId`, when there is one.
  public func queued(deviceId: String, kind: String, conversationId: String?) async throws
    -> SyncOutboxRecord?
  {
    try await database.read { db in
      try SyncOutboxRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM sync_outbox WHERE device_id = :device AND kind = :kind \
          AND conversation_id IS :conversation ORDER BY id LIMIT 1
          """,
        arguments: ["device": deviceId, "kind": kind, "conversation": conversationId])
    }
  }

  /// Whether a row with exactly this `body` is queued for `deviceId`.
  public func holds(deviceId: String, body: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: "SELECT EXISTS (SELECT 1 FROM sync_outbox WHERE device_id = :device AND body = :body)",
        arguments: ["device": deviceId, "body": body]) ?? false
    }
  }

  public func rewrite(id: Int64, body: String) async throws {
    try await database.write { db in
      try db.execute(sql: "UPDATE sync_outbox SET body = ? WHERE id = ?", arguments: [body, id])
    }
  }

  /// The rows queued for `deviceId`, oldest first.
  public func pending(deviceId: String) async throws -> [SyncOutboxRecord] {
    try await database.read { db in
      try SyncOutboxRecord.fetchAll(
        db, sql: "SELECT * FROM sync_outbox WHERE device_id = :device ORDER BY id",
        arguments: ["device": deviceId])
    }
  }

  /// What `deviceId` has rows queued about: each chat, and nil for the rows of no chat.
  public struct Waiting: Sendable, Hashable {
    public let conversationId: String?
    /// The id of the oldest row of it.
    public let oldestId: Int64
  }

  /// What `deviceId` has rows queued about, in the order their oldest rows were queued.
  public func waiting(deviceId: String) async throws -> [Waiting] {
    try await database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT conversation_id, MIN(id) AS oldest FROM sync_outbox WHERE device_id = :device \
          GROUP BY conversation_id ORDER BY oldest
          """,
        arguments: ["device": deviceId]
      ).map { Waiting(conversationId: $0["conversation_id"], oldestId: $0["oldest"]) }
    }
  }

  /// The rows queued for `deviceId` about `conversationId`, or about no chat, oldest first.
  public func pending(deviceId: String, conversationId: String?) async throws
    -> [SyncOutboxRecord]
  {
    try await database.read { db in
      try SyncOutboxRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM sync_outbox WHERE device_id = :device \
          AND conversation_id IS :conversation ORDER BY id
          """,
        arguments: ["device": deviceId, "conversation": conversationId])
    }
  }

  /// Of each chat that is gone, the first row for `deviceId` that keeps the mailboxes it goes on.
  /// Only what was written here keeps them.
  public func keptRouteRows(deviceId: String) async throws -> [SyncOutboxRecord] {
    try await database.read { db in
      try SyncOutboxRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM sync_outbox WHERE id IN (SELECT MIN(id) FROM sync_outbox \
          WHERE device_id = :device AND kind = 'sent' \
          AND json_extract(body, '$.kept_our_did') IS NOT NULL GROUP BY conversation_id)
          """,
        arguments: ["device": deviceId])
    }
  }

  /// Drops the copies of what was written that have waited for their device for longer than
  /// `SyncOutboxPurge.maxAgeMs`.
  public func dropStaleCopies(now: Int64) async throws {
    try await database.write { db in
      try SyncOutboxPurge.copies(queuedBefore: now - SyncOutboxPurge.maxAgeMs, db)
      try SyncOutboxPurge.runOutRelayed(now: now, db)
    }
  }

  /// Leaves the newest `keep` of the rows passed on from linked devices that wait for `deviceId`.
  public func trimRelayed(deviceId: String, keep: Int) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM sync_outbox WHERE id IN (SELECT id FROM sync_outbox \
          WHERE device_id = :device AND json_extract(body, '$.relayed') IS NOT NULL \
          ORDER BY id DESC LIMIT -1 OFFSET :keep)
          """,
        arguments: ["device": deviceId, "keep": keep])
    }
  }

  /// The devices that have rows queued.
  public func devicesWaiting() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(db, sql: "SELECT DISTINCT device_id FROM sync_outbox ORDER BY device_id")
    }
  }

  /// The account's name as it is stored on this device, or nil when there is none.
  public func accountName() async throws -> String? {
    try await AccountStore(database: database).get()?.displayName
  }

  /// Our picture (`conversationId` nil) or the one chosen for the contact of that direct chat, as
  /// it is now, with its own revision; nil for a chat that takes none.
  public func picture(of conversationId: String?) async throws -> (rev: Int64, jpeg: Data?)? {
    guard let conversationId else {
      let account = AccountStore(database: database)
      return (try await account.get()?.avatarRev ?? 0, try await account.avatarJpeg())
    }
    let conversations = ConversationStore(database: database)
    let chat = try await conversations.getConversationById(conversationId)
    guard chat?.type == ConversationType.direct.rawValue else { return nil }
    return (0, try await conversations.contactPictureJpeg(conversationId: conversationId))
  }

  /// The revision of the picture that is here, ours when `conversationId` is nil, which every save
  /// of it moves. Nil where a contact has none.
  public func pictureRev(of conversationId: String?) async throws -> Int64? {
    guard let conversationId else {
      return try await AccountStore(database: database).get()?.avatarRev
    }
    return try await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT rev FROM contact_pictures WHERE conversation_id = :id",
        arguments: ["id": conversationId])
    }
  }

  /// The profile revision of `accountName`, nil while it has none.
  public func accountNameRev() async throws -> Int64? {
    let rev = try await AccountStore(database: database).get()?.nameRev ?? 0
    return rev > 0 ? rev : nil
  }

  /// Writes `name`, one just taken from another device, and its revision into every queued
  /// `settings` item that names one: a later item keeps the queued name under a newer rev and would
  /// bring the old one back.
  public func renameQueuedSettings(to name: String) async throws {
    let rev = try await accountNameRev()
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE sync_outbox SET body = CASE WHEN :rev IS NULL THEN json_set(body, '$.name', :name) \
          ELSE json_set(body, '$.name', :name, '$.name_rev', :rev) END \
          WHERE kind = 'settings' AND json_extract(body, '$.name') IS NOT NULL
          """,
        arguments: ["name": name, "rev": rev])
    }
  }

  /// Drops the words of a ring that wait for any device.
  public func removeCallWords() async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM sync_outbox WHERE kind = 'sent' AND \
          CASE WHEN json_valid(body) THEN json_extract(body, '$.inner.type') END = ?
          """,
        arguments: [DIDCommType.gcallHandled.rawValue])
    }
  }

  /// Removes the rows `ids`, the ones a frame carried that the mediator took.
  public func remove(ids: [Int64]) async throws {
    if ids.isEmpty { return }
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_outbox WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ",")))",
        arguments: StatementArguments(ids))
    }
  }

  /// Drops everything queued for `deviceId`: the device is no longer one of ours.
  public func clear(deviceId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_outbox WHERE device_id = :device", arguments: ["device": deviceId])
    }
  }

  // MARK: - Revisions

  public func rev(_ key: String) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT rev FROM sync_revs WHERE key = :key", arguments: ["key": key])
    }
  }

  public func putRev(_ key: String, _ rev: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, ?)", arguments: [key, rev])
    }
  }

  public func removeRev(_ key: String) async throws {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM sync_revs WHERE key = :key", arguments: ["key": key])
    }
  }

  /// How far past this device's clock a revision may be (`Revisions`). A revision is its writer's
  /// clock, or one above the one it held, so a device with a badly set clock still syncs, and a
  /// value beyond this is no clock's.
  public static let maxRevAhead: Int64 = Revisions.maxAhead

  /// Stores `rev` under `key` when it is higher than what is stored, and says whether it was. One
  /// more than `maxRevAhead` past `now` is not taken, and a stored one that far is written over.
  public func raiseRev(_ key: String, to rev: Int64, now: Int64) async throws -> Bool {
    try await database.write { db in
      guard try Self.isNewer(rev, than: key, now: now, db) else { return false }
      try SyncRevRecord(key: key, rev: rev).insert(db, onConflict: .replace)
      return true
    }
  }

  /// Whether `raiseRev` would take `rev`, for what keeps it only once its effect is done.
  public func wouldRaiseRev(_ key: String, to rev: Int64, now: Int64) async throws -> Bool {
    try await database.read { db in try Self.isNewer(rev, than: key, now: now, db) }
  }

  private static func isNewer(_ rev: Int64, than key: String, now: Int64, _ db: Database) throws
    -> Bool
  {
    let ceiling = now + maxRevAhead
    if rev > ceiling { return false }
    let stored = try Int64.fetchOne(
      db, sql: "SELECT rev FROM sync_revs WHERE key = :key", arguments: ["key": key])
    guard let stored else { return true }
    return stored < rev || stored > ceiling
  }

  /// The next revision to write under `key` at `now`: above the stored one and never behind the
  /// clock, so a later change on any device outranks an earlier one made elsewhere. A stored one
  /// more than `maxRevAhead` past `now` counts for nothing.
  public func nextRev(_ key: String, now: Int64) async throws -> Int64 {
    try await advanceRev(key, now: now, atLeast: now)
  }

  /// The revision of what the main device says by itself, with no change a person made: one above
  /// the stored one, without the clock, so it outranks no change another device made that is still
  /// on its way. A stored one more than `maxRevAhead` past `now` counts for nothing.
  public func followingRev(_ key: String, now: Int64) async throws -> Int64 {
    try await advanceRev(key, now: now, atLeast: 0)
  }

  private func advanceRev(_ key: String, now: Int64, atLeast: Int64) async throws -> Int64 {
    let ceiling = now + Self.maxRevAhead
    return try await database.write { db in
      let stored =
        try Int64.fetchOne(
          db, sql: "SELECT rev FROM sync_revs WHERE key = :key", arguments: ["key": key]) ?? 0
      let next = stored > ceiling ? now : max(stored + 1, atLeast)
      try SyncRevRecord(key: key, rev: next).insert(db, onConflict: .replace)
      return next
    }
  }
}
