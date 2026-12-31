import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxProtocol

/// What takes queued copies out of `sync_outbox`, so no text outlives its message. A copy is a
/// `sent` or `recv` item. One that asks for a delete or says we left is not among them, and neither
/// is an item that says how a chat stands: those stay until they are sent, since the other device
/// would otherwise never hear of it. Each call runs inside the write that removes what the copies
/// are about.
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
    /// The message the copy is of or about.
    var messageIds: [String]
  }

  private static func copies(
    _ sql: String, _ arguments: StatementArguments, _ db: Database
  ) throws -> [Copy] {
    let rows = try Row.fetchAll(
      db,
      sql:
        "SELECT id, conversation_id, body FROM sync_outbox WHERE kind IN ('sent', 'recv') AND \(sql)",
      arguments: arguments)
    return rows.compactMap { row in
      let item = try? JSONObject(parsing: row["body"])
      guard case .object(let inner) = item?.opt("inner") else { return nil }
      let type = inner.optString("type")
      if owed.contains(type) { return nil }
      var ids = [inner.optNonEmptyString("id")]
      if aboutAnother.contains(type) {
        ids.append((try? JSONObject(parsing: inner.optString("body")))?.optNonEmptyString("id"))
      }
      return Copy(
        row: row["id"], conversationId: row["conversation_id"], messageIds: ids.compactMap(\.self))
    }
  }

  private static func remove(_ copies: [Copy], _ db: Database) throws {
    for copy in copies {
      try db.execute(sql: "DELETE FROM sync_outbox WHERE id = :id", arguments: ["id": copy.row])
    }
  }

  /// Drops the copies of the messages `selection` names, before they are removed or erased.
  /// `selection` is the `WHERE` of a query on `messages`. One pass over the queue for all of them.
  static func messages(
    where selection: String, _ arguments: StatementArguments, _ db: Database
  ) throws {
    let gone = try Row.fetchAll(
      db, sql: "SELECT wire_id, conversation_id FROM messages WHERE \(selection)",
      arguments: arguments)
    if gone.isEmpty { return }
    var wireIds: [String: Set<String>] = [:]
    var all = Set<String>()
    for row in gone {
      wireIds[row["conversation_id"], default: []].insert(row["wire_id"])
      all.insert(row["wire_id"])
    }
    // A queued item names the note to self by the id every device knows it by
    let list = SQLListParameter(
      "conversation", Array(wireIds.keys) + [Conversation.noteToSelfSyncId])
    let queued = try copies("conversation_id IN (\(list.placeholders))", list.arguments, db)
    try remove(
      queued.filter { copy in
        let chat = copy.conversationId ?? ""
        let ids = chat == Conversation.noteToSelfSyncId ? all : wireIds[chat] ?? []
        return !ids.isDisjoint(with: copy.messageIds)
      }, db)
  }

  /// Drops the copies of a chat that is being deleted.
  static func chat(_ conversationId: String, _ db: Database) throws {
    let type = try String.fetchOne(
      db, sql: "SELECT type FROM conversations WHERE id = :id", arguments: ["id": conversationId])
    let conv =
      type == ConversationType.noteToSelf.rawValue
      ? Conversation.noteToSelfSyncId : conversationId
    try remove(copies("conversation_id = :conversation", ["conversation": conv], db), db)
  }

  /// Drops the copies queued before `time`, and how a chat stands, how far it was read and what
  /// was deleted in it on one device, queued before `time` for a chat that is gone.
  static func copies(queuedBefore time: Int64, _ db: Database) throws {
    try remove(copies("queued_at < :time", ["time": time], db), db)
    try db.execute(
      sql: """
        DELETE FROM sync_outbox WHERE kind IN ('conv', 'read', 'local-delete') \
        AND queued_at < :time AND conversation_id <> :noteToSelf \
        AND conversation_id NOT IN (SELECT id FROM conversations)
        """,
      arguments: ["time": time, "noteToSelf": Conversation.noteToSelfSyncId])
  }

  private static func innerOf(_ item: JSONObject?) -> JSONObject? {
    guard case .object(let inner) = item?.opt("inner") else { return nil }
    return inner
  }

  private static func bodyOf(_ inner: JSONObject) -> JSONObject? {
    if case .object(let body) = inner.opt("body") { return body }
    return try? JSONObject(parsing: inner.optString("body"))
  }

  /// Before `body`, an item about to be queued for `deviceId`, joins the queue: when it is an edit,
  /// the text it replaces stops waiting for the device. The queued original takes the new text, and
  /// the edits queued before this one go.
  static func replacedText(
    by body: String, deviceId: String, conversationId: String?, _ db: Database
  ) throws {
    guard let inner = innerOf(try? JSONObject(parsing: body)),
      inner.optString("type") == DIDCommType.messageEdit.rawValue, let edit = bodyOf(inner),
      let id = edit.optNonEmptyString("id")
    else { return }
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT id, body FROM sync_outbox WHERE device_id = :device AND kind IN ('sent', 'recv') \
        AND conversation_id IS :conversation
        """,
      arguments: ["device": deviceId, "conversation": conversationId])
    let queued: [(row: Int64, item: JSONObject, inner: JSONObject)] = rows.compactMap { row in
      guard let item = try? JSONObject(parsing: row["body"]), let inner = innerOf(item) else {
        return nil
      }
      return (row["id"], item, inner)
    }
    let edits = queued.filter {
      $0.inner.optString("type") == DIDCommType.messageEdit.rawValue
        && bodyOf($0.inner)?.optString("id") == id
    }
    // One that overtook a later edit changes nothing
    if edits.contains(where: { (bodyOf($0.inner)?.optLong("at") ?? 0) > edit.optLong("at") }) {
      return
    }
    for old in edits {
      try db.execute(sql: "DELETE FROM sync_outbox WHERE id = :id", arguments: ["id": old.row])
    }
    let text = edit.optString("text")
    for original in queued where original.inner.optString("id") == id {
      var inner = original.inner
      if case .object(var members) = inner.opt("body") {
        members.put("text", text)
        for name in ["link_preview", "mentions"] {
          _ = members.remove(name)
          if let value = edit.opt(name) { try? members.put(name, value) }
        }
        inner.put("body", members)
      } else if inner.optString("type") == DIDCommType.basicMessage.rawValue {
        inner.put("body", text)
      } else {
        continue
      }
      var item = original.item
      item.put("inner", inner)
      guard let rewritten = item.serialized() else { continue }
      try db.execute(
        sql: "UPDATE sync_outbox SET body = :body WHERE id = :id",
        arguments: ["body": rewritten, "id": original.row])
    }
  }
}
