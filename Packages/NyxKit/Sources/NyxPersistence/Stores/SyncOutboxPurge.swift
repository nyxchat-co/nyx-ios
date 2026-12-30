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
    /// The message the copy is of or about.
    var messageIds: [String]
  }

  private static func copies(
    _ sql: String, _ arguments: StatementArguments, _ db: Database
  ) throws -> [Copy] {
    let rows = try Row.fetchAll(
      db, sql: "SELECT id, body FROM sync_outbox WHERE kind IN ('sent', 'recv') AND \(sql)",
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
      return Copy(row: row["id"], messageIds: ids.compactMap(\.self))
    }
  }

  private static func remove(_ copies: [Copy], _ db: Database) throws {
    for copy in copies {
      try db.execute(sql: "DELETE FROM sync_outbox WHERE id = :id", arguments: ["id": copy.row])
    }
  }

  /// Drops the copies of the messages `selection` names, before they are removed or erased.
  /// `selection` is the `WHERE` of a query on `messages`.
  static func messages(
    where selection: String, _ arguments: StatementArguments, _ db: Database
  ) throws {
    let gone = try Row.fetchAll(
      db, sql: "SELECT wire_id, conversation_id FROM messages WHERE \(selection)",
      arguments: arguments)
    for (conversationId, rows) in Dictionary(
      grouping: gone, by: { $0["conversation_id"] as String })
    {
      let wireIds = Set(rows.map { $0["wire_id"] as String })
      // A queued item names the note to self by the id every device knows it by
      let queued = try copies(
        "conversation_id IN (:conversation, :noteToSelf)",
        ["conversation": conversationId, "noteToSelf": Conversation.noteToSelfSyncId], db)
      try remove(queued.filter { !wireIds.isDisjoint(with: $0.messageIds) }, db)
    }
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

  /// Drops the copies queued before `time`.
  static func copies(queuedBefore time: Int64, _ db: Database) throws {
    try remove(copies("queued_at < :time", ["time": time], db), db)
  }
}
