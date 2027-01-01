import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxProtocol

/// What takes queued copies out of `sync_outbox`, so no text outlives its message. A copy is a
/// `sent` or `recv` item. One of ours that asks for a delete or says we left is not among them, and
/// neither is an item that says how a chat stands: those stay until they are sent, since the other
/// device would otherwise never hear of it. A peer's delete that was relayed outlives its message
/// too, but it ages out, goes with its chat and is capped, since a peer chooses how many there are.
/// A row the main device passed on from a linked one (`relayed`) does not outlive its chat, the
/// timer of its message or `maxAgeMs`, since that device chooses what there is of them.
/// Each call runs inside the write that removes what the copies are about.
enum SyncOutboxPurge {
  /// How long a copy waits for its device, 30 days.
  static let maxAgeMs: Int64 = 30 * 24 * 60 * 60 * 1_000

  private static let owed: Set<String> = [
    DIDCommType.messageDelete.rawValue, DIDCommType.chatDelete.rawValue,
    DIDCommType.groupLeave.rawValue, DIDCommType.groupRemove.rawValue,
  ]
  /// The inner types whose `body` names, as `id`, the message they say something about.
  private static let aboutAnother: Set<String> = [
    DIDCommType.messageEdit.rawValue, DIDCommType.reaction.rawValue, DIDCommType.pin.rawValue,
  ]

  private struct Copy {
    var row: Int64
    var conversationId: String?
    /// Whether it is a received item, and who it then says wrote it.
    var isReceived: Bool
    var from: String
    var inner: JSONObject
    /// The message the copy is of or about.
    var messageIds: [String]
  }

  /// A message whose copies are to go, by what tells its author.
  private struct Target {
    var id: String
    var wireId: String
    var wireSenderId: String
    var conversationId: String
  }

  /// With `relayedDeletes`, the deletes of peers among them.
  private static func copies(
    _ sql: String, _ arguments: StatementArguments, relayedDeletes: Bool = false, _ db: Database
  ) throws -> [Copy] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT id, kind, conversation_id, body FROM sync_outbox \
        WHERE kind IN ('sent', 'recv') AND \(sql)
        """,
      arguments: arguments)
    return rows.compactMap { row in
      let item = try? JSONObject(parsing: row["body"])
      guard case .object(let inner) = item?.opt("inner") else { return nil }
      let kind: String = row["kind"]
      if owed.contains(inner.optString("type")) && !(relayedDeletes && kind == "recv") {
        return nil
      }
      return Copy(
        row: row["id"], conversationId: row["conversation_id"], isReceived: kind == "recv",
        from: item?.optString("from") ?? "", inner: inner, messageIds: messageIds(of: inner))
    }
  }

  /// The message an inner message is, and the one it says something about.
  private static func messageIds(of inner: JSONObject) -> [String] {
    var ids = [inner.optNonEmptyString("id")]
    if aboutAnother.contains(inner.optString("type")) {
      ids.append((try? JSONObject(parsing: inner.optString("body")))?.optNonEmptyString("id"))
    }
    return ids.compactMap(\.self)
  }

  /// Whether the received item `body` is a copy of, or about, a message of its chat that is gone
  /// here: deleted, expired or looked at once before the copy came to be queued, so nothing would
  /// take it out later. What asks for a delete is no copy.
  static func isOfGoneMessage(_ body: String, from: String? = nil, now: Int64, _ db: Database)
    throws -> Bool
  {
    guard let item = try? JSONObject(parsing: body), case .object(let inner) = item.opt("inner"),
      !owed.contains(inner.optString("type"))
    else { return false }
    let conversation = item.optString("conv")
    // An id is its sender's choice, so a message is the sender's and the id together
    return try targets(of: inner, from: from ?? item.optString("from")).contains { sender, id in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS (SELECT 1 FROM message_tombstones WHERE sender_did = :sender \
          AND message_id = :id AND conversation_id = :conversation \
          AND (purge_at IS NULL OR purge_at > :now)) \
          OR EXISTS (SELECT 1 FROM messages WHERE wire_sender_id = :sender AND wire_id = :id \
          AND conversation_id = :conversation AND (deleted_at IS NOT NULL \
          OR (view_once = 1 AND viewed_at IS NOT NULL)))
          """,
        arguments: ["conversation": conversation, "sender": sender, "id": id, "now": now]) ?? false
    }
  }

  /// The message the received `inner` of `from` is, and the one it says something about: an edit is
  /// of a message of its own sender, a reaction or a pin names the sender.
  private static func targets(of inner: JSONObject, from: String) -> [(String, String)] {
    var targets: [(String, String)] = []
    if let id = inner.optNonEmptyString("id") { targets.append((from, id)) }
    let type = inner.optString("type")
    guard aboutAnother.contains(type), let body = bodyOf(inner),
      let id = body.optNonEmptyString("id")
    else { return targets }
    let sender =
      type == DIDCommType.messageEdit.rawValue ? from : body.optNonEmptyString("from") ?? from
    targets.append((sender, id))
    return targets
  }

  /// How many copies of one chat wait for one device, and how many bytes of them.
  static let maxCopiesPerChat = 1_000
  static let maxBytesPerChat = 2 * 1_024 * 1_024

  /// Drops copies of `conversationId` queued for `deviceId` past a limit: each time the oldest of
  /// the sender with the most of what is over, copies or bytes, so that a flood takes its own. Our
  /// own copies name no sender and are one of their own. A sender's rosters go after its other
  /// copies, since nothing from a member that one added is filed without it.
  static func cap(deviceId: String, conversationId: String, _ db: Database) throws {
    try capCopies(deviceId: deviceId, conversationId: conversationId, db)
    try capRelayedDeletes(deviceId: deviceId, conversationId: conversationId, db)
  }

  private static func capCopies(deviceId: String, conversationId: String, _ db: Database) throws {
    let list = SQLListParameter("owed", Array(owed))
    let arguments: StatementArguments =
      ["device": deviceId, "conversation": conversationId] &+ list.arguments
    let copies = """
      device_id = :device AND conversation_id = :conversation AND kind IN ('sent', 'recv') \
      AND IFNULL(json_extract(body, '$.inner.type'), '') NOT IN (\(list.placeholders))
      """
    // A pass ranks every copy, so none runs for a chat within both limits
    guard
      let held = try Row.fetchOne(
        db,
        sql: """
          SELECT COUNT(*), IFNULL(SUM(LENGTH(CAST(body AS BLOB))), 0) FROM sync_outbox \
          WHERE \(copies)
          """,
        arguments: arguments),
      held[0] > maxCopiesPerChat || held[1] > maxBytesPerChat
    else { return }
    // What each copy adds to its sender's share, newest first behind the rosters, and what the
    // copies of the smallest shares add up to
    for (share, total, limit) in [
      ("COUNT(*)", "COUNT(*)", maxCopiesPerChat),
      ("SUM(bytes)", "SUM(bytes)", maxBytesPerChat),
    ] {
      try db.execute(
        sql: """
          DELETE FROM sync_outbox WHERE id IN (SELECT id FROM (SELECT id, \
          \(total) OVER (ORDER BY share, id DESC) AS total FROM (\
          SELECT id, bytes, \(share) OVER (PARTITION BY sender \
          ORDER BY roster DESC, id DESC) AS share FROM (\
          SELECT id, LENGTH(CAST(body AS BLOB)) AS bytes, json_extract(body, '$.from') AS sender, \
          IFNULL(json_extract(body, '$.inner.type'), '') = :roster AS roster \
          FROM sync_outbox WHERE \(copies)))) \
          WHERE total > :limit)
          """,
        arguments: arguments
          &+ ["limit": limit, "roster": DIDCommType.groupMembers.rawValue])
    }
  }

  /// Drops the deletes of one peer past either limit, counted apart from the copies and for each
  /// sender alone, so that no one pushes out another's. One that names a message held here goes
  /// last: it is the one that has something to take away.
  private static func capRelayedDeletes(
    deviceId: String, conversationId: String, _ db: Database
  ) throws {
    let list = SQLListParameter("owed", Array(owed))
    let arguments: StatementArguments =
      ["device": deviceId, "conversation": conversationId] &+ list.arguments
    let relayed = """
      s.device_id = :device AND s.conversation_id = :conversation AND s.kind = 'recv' \
      AND json_extract(s.body, '$.inner.type') IN (\(list.placeholders))
      """
    guard
      let total = try Row.fetchOne(
        db,
        sql: """
          SELECT COUNT(*), IFNULL(SUM(LENGTH(CAST(s.body AS BLOB))), 0) FROM sync_outbox s \
          WHERE \(relayed)
          """,
        arguments: arguments),
      total[0] > maxCopiesPerChat || total[1] > maxBytesPerChat
    else { return }
    try db.execute(
      sql: """
        DELETE FROM sync_outbox WHERE id IN (SELECT id FROM (SELECT id, \
        ROW_NUMBER() OVER newest AS copies, SUM(bytes) OVER newest AS bytes FROM (\
        SELECT s.id, LENGTH(CAST(s.body AS BLOB)) AS bytes, \
        json_extract(s.body, '$.from') AS sender, \
        EXISTS (SELECT 1 FROM json_each(\
        IIF(json_valid(json_extract(s.body, '$.inner.body')), \
        json_extract(s.body, '$.inner.body'), '{}'), '$.ids') named \
        JOIN messages m ON m.wire_sender_id = json_extract(s.body, '$.from') \
        AND m.wire_id = named.value) AS held \
        FROM sync_outbox s WHERE \(relayed)) \
        WINDOW newest AS (PARTITION BY sender ORDER BY held DESC, id DESC)) \
        WHERE copies > :copies OR bytes > :bytes)
        """,
      arguments: arguments &+ ["copies": maxCopiesPerChat, "bytes": maxBytesPerChat])
  }

  /// Drops the received copies that wait for chats that are hidden now: a hidden chat is each
  /// device's own. The deletes stay, for what was handed over before.
  static func received(inHidden conversationIds: [String], _ db: Database) throws {
    let list = SQLListParameter("conversation", conversationIds)
    try remove(
      copies(
        "kind = 'recv' AND conversation_id IN (\(list.placeholders))", list.arguments, db), db)
  }

  private static func remove(_ copies: [Copy], _ db: Database) throws {
    for copy in copies {
      try db.execute(sql: "DELETE FROM sync_outbox WHERE id = :id", arguments: ["id": copy.row])
    }
  }

  /// Drops the copies of the messages `selection` names, and of what was done to them, before they
  /// are removed or erased. Only the copies of each message's own author: an id is its sender's
  /// choice, so another may have sent one with the same. `selection` is the `WHERE` of a query on
  /// `messages`. One pass over the queue for all of them.
  static func messages(
    where selection: String, _ arguments: StatementArguments, _ db: Database
  ) throws {
    let gone = try targets(where: selection, arguments, db)
    if gone.isEmpty { return }
    var byChat: [String: [String: [Target]]] = [:]
    var all: [String: [Target]] = [:]
    for target in gone {
      byChat[target.conversationId, default: [:]][target.wireId, default: []].append(target)
      all[target.wireId, default: []].append(target)
    }
    // A queued item names the note to self by the id every device knows it by
    let list = SQLListParameter(
      "conversation", Array(byChat.keys) + [Conversation.noteToSelfSyncId])
    let queued = try copies("conversation_id IN (\(list.placeholders))", list.arguments, db)
    try remove(
      queued.filter { copy in
        let chat = copy.conversationId ?? ""
        let named = chat == Conversation.noteToSelfSyncId ? all : byChat[chat] ?? [:]
        return try copy.messageIds.contains { id in
          try (named[id] ?? []).contains { try isOfAuthor(copy, $0, db) }
        }
      }, db)
  }

  /// Drops the queued copy of the message `messageId` itself, its author's alone, and leaves what
  /// was done to it: its view once is used up.
  static func original(of messageId: String, _ db: Database) throws {
    guard let gone = try targets(where: "id = :messageId", ["messageId": messageId], db).first
    else { return }
    let list = SQLListParameter(
      "conversation", [gone.conversationId, Conversation.noteToSelfSyncId])
    let queued = try copies("conversation_id IN (\(list.placeholders))", list.arguments, db)
    try remove(
      queued.filter { copy in
        try copy.inner.optNonEmptyString("id") == gone.wireId && isOfAuthor(copy, gone, db)
      }, db)
  }

  private static func targets(
    where selection: String, _ arguments: StatementArguments, _ db: Database
  ) throws -> [Target] {
    try Row.fetchAll(
      db,
      sql: """
        SELECT id, wire_id, wire_sender_id, conversation_id FROM messages WHERE \(selection)
        """,
      arguments: arguments
    ).map { row in
      Target(
        id: row["id"], wireId: row["wire_id"], wireSenderId: row["wire_sender_id"],
        conversationId: row["conversation_id"])
    }
  }

  /// Whether `copy` is of the author of `target`. A frame that acts on a message of another author
  /// names that author (`from`); a copy and an edit are their author's own: a received one says who
  /// wrote it, and a sent one is ours.
  private static func isOfAuthor(_ copy: Copy, _ target: Target, _ db: Database) throws -> Bool {
    let named =
      copy.inner.optNonEmptyString("id") == target.wireId
      ? nil : bodyOf(copy.inner)?.optNonEmptyString("from")
    if let named { return KotlinText.equals(named, target.wireSenderId) }
    if copy.isReceived { return KotlinText.equals(copy.from, target.wireSenderId) }
    return try isOurs(target, db)
  }

  /// Drops the copies of a chat that is being deleted.
  static func chat(_ conversationId: String, _ db: Database) throws {
    let type = try String.fetchOne(
      db, sql: "SELECT type FROM conversations WHERE id = :id", arguments: ["id": conversationId])
    let conv =
      type == ConversationType.noteToSelf.rawValue
      ? Conversation.noteToSelfSyncId : conversationId
    try remove(
      copies(
        "conversation_id = :conversation", ["conversation": conv], relayedDeletes: true, db), db)
    // A `sent` one passed on is a copy like any other, or is still owed: the chat's delete is one
    try db.execute(
      sql: """
        DELETE FROM sync_outbox WHERE conversation_id = :conversation AND kind <> 'sent' \
        AND (json_extract(body, '$.relayed') IS NOT NULL OR kind = 'picture')
        """,
      arguments: ["conversation": conv])
  }

  /// Drops the copies queued before `time`, and how a chat stands, how far it was read and what
  /// was deleted in it on one device, queued before `time` for a chat that is gone.
  static func copies(queuedBefore time: Int64, _ db: Database) throws {
    try remove(copies("queued_at < :time", ["time": time], relayedDeletes: true, db), db)
    try db.execute(
      sql: """
        DELETE FROM sync_outbox WHERE kind IN ('conv', 'read', 'local-delete', 'picture') \
        AND queued_at < :time AND conversation_id <> :noteToSelf \
        AND conversation_id NOT IN (SELECT id FROM conversations)
        """,
      arguments: ["time": time, "noteToSelf": Conversation.noteToSelfSyncId])
    // Nothing passed on waits longer, a delete included
    try db.execute(
      sql: """
        DELETE FROM sync_outbox \
        WHERE queued_at < :time AND json_extract(body, '$.relayed') IS NOT NULL
        """,
      arguments: ["time": time])
  }

  /// Drops a passed on message whose disappearing timer ran out while it waited. No message here
  /// runs that timer, so it is read from the item and counted from when it was queued, not from the
  /// sender's clock: one behind ours would drop it at once, one ahead would keep it past its time.
  static func runOutRelayed(now: Int64, _ db: Database) throws {
    try db.execute(
      sql: """
        DELETE FROM sync_outbox WHERE id IN (SELECT id FROM (SELECT id, queued_at, \
        CASE WHEN json_valid(inner_body) THEN json_extract(inner_body, '$.timer.secs') END AS secs \
        FROM (SELECT id, queued_at, json_extract(body, '$.inner.body') AS inner_body FROM sync_outbox \
        WHERE kind = 'sent' AND json_extract(body, '$.relayed') IS NOT NULL)) \
        WHERE secs > 0 AND queued_at + 1000 * MAX(secs, :minSecs) <= :now)
        """,
      arguments: ["now": now, "minSecs": ChatTimerCodec.minSecs])
  }

  private static func innerOf(_ item: JSONObject?) -> JSONObject? {
    guard case .object(let inner) = item?.opt("inner") else { return nil }
    return inner
  }

  private static func bodyOf(_ inner: JSONObject) -> JSONObject? {
    if case .object(let body) = inner.opt("body") { return body }
    return try? JSONObject(parsing: inner.optString("body"))
  }

  /// Whether `message` is one this account wrote: it travels under its local id, or it is filed
  /// under our DID in the chat, as one another device of ours wrote is.
  private static func isOurs(_ message: Target, _ db: Database) throws -> Bool {
    if KotlinText.equals(message.wireId, message.id) { return true }
    let conversation = try ConversationRecord.fetchOne(
      db, sql: "SELECT * FROM conversations WHERE id = :id",
      arguments: ["id": message.conversationId])
    let own = conversation.map { ConversationMapper.toDomainModel($0) }?.participants
      .first(where: \.isCurrentUser)?.userId
    let groupDid = try String.fetchOne(
      db, sql: "SELECT group_did FROM group_members WHERE group_id = :id AND is_self = 1",
      arguments: ["id": message.conversationId])
    return [own, groupDid].contains { KotlinText.equals($0 ?? "", message.wireSenderId) }
  }

  /// Once an edit of `message`, as it was before it, was accepted from its author: the text it
  /// replaces stops waiting for another device. The queued original takes the new text, without the
  /// preview and the mentions of the old one, and the edits queued before this one go. Only the
  /// copies of this author's message are touched: an id is the sender's choice, so another may have
  /// sent one with the same.
  static func edited(_ message: MessageRecord, text: String, at: Int64, _ db: Database) throws {
    let ours = try isOurs(
      Target(
        id: message.id, wireId: message.wireId, wireSenderId: message.wireSenderId,
        conversationId: message.conversationId), db)
    let type = try String.fetchOne(
      db, sql: "SELECT type FROM conversations WHERE id = :id",
      arguments: ["id": message.conversationId])
    let conv =
      type == ConversationType.noteToSelf.rawValue
      ? Conversation.noteToSelfSyncId : message.conversationId
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT id, kind, body FROM sync_outbox WHERE kind IN ('sent', 'recv') \
        AND conversation_id = :conversation
        """,
      arguments: ["conversation": conv])
    for row in rows {
      guard var item = try? JSONObject(parsing: row["body"]), var inner = innerOf(item) else {
        continue
      }
      let kind: String = row["kind"]
      let ofAuthor =
        kind == "recv" ? KotlinText.equals(item.optString("from"), message.wireSenderId) : ours
      guard ofAuthor else { continue }
      let id: Int64 = row["id"]
      if inner.optString("type") == DIDCommType.messageEdit.rawValue {
        if let edit = bodyOf(inner), edit.optString("id") == message.wireId, edit.optLong("at") < at
        {
          try db.execute(sql: "DELETE FROM sync_outbox WHERE id = :id", arguments: ["id": id])
        }
        continue
      }
      guard inner.optString("id") == message.wireId, rewrite(&inner, of: message, to: text) else {
        continue
      }
      item.put("inner", inner)
      guard let rewritten = item.serialized() else { continue }
      try db.execute(
        sql: "UPDATE sync_outbox SET body = :body WHERE id = :id",
        arguments: ["body": rewritten, "id": id])
    }
  }

  /// Puts `text` into the body of the queued original `inner` of `message`: a plain message's body
  /// is its text, any other an object with a `text`.
  private static func rewrite(
    _ inner: inout JSONObject, of message: MessageRecord, to text: String
  ) -> Bool {
    let isText = KotlinText.equals(message.type, MessageType.text.rawValue)
    var object = bodyOf(inner)
    // A person's own text may read as a document of its own: that one is the text itself
    if isText, object.map({ KotlinText.equals($0.optString("text"), message.content) }) != true {
      object = nil
    }
    guard var members = object else {
      if isText { inner.put("body", text) }
      return isText
    }
    members.put("text", text)
    for name in ["link_preview", "mentions"] { _ = members.remove(name) }
    if case .object = inner.opt("body") {
      inner.put("body", members)
    } else {
      guard let serialized = members.serialized() else { return false }
      inner.put("body", serialized)
    }
    return true
  }
}
