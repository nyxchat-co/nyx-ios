import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Files the history of the main device into a device that may have been in use since it was
/// linked, or that holds this history already: nyx-android's `HistoryFiling`. A row is taken only
/// when it adds something the person has not seen or removed here:
/// - a received message keeps the row id of the device that stored it, and every device gives it
///   its own. An archive row whose id is held here can therefore only have come with an earlier
///   history, and then nothing at all is taken: what is missing now was deleted since;
/// - a message that is held under its sender and wire id, or was deleted here, stays as it is here;
/// - a send of the main device that failed, and a copy it still owes somebody, stay the main
///   device's to repeat;
/// - a line about the chat that both devices wrote for one event is kept once.
///
/// It runs inside the caller's transaction and leaves the conversations alone, but for an unread
/// count of more messages than the chat holds unread.
struct HistoryFiling {
  private typealias Key = [UInt8]

  /// A line about the chat this device wrote itself.
  private struct Line {
    let id: String
    let chat: String
    let content: String
    let at: Int64
  }

  private struct Sent: Hashable {
    let sender: Key
    let wireId: Key
  }

  private enum Held {
    case underItsRowId
    case underItsWireId
  }

  /// A message from someone else that is not read: ours travel under their local id, and one that
  /// another device of ours sent is marked `from_sync`.
  private static let unread =
    "status NOT IN ('READ', 'SENT') AND wire_id <> id AND from_sync = 0 AND type <> 'SYSTEM'"

  private static let owedCopies: Set<String> = ["SENDING", "FAILED", "AWAITING_SESSION"]

  private let session: BackupSession
  private let ownLines: [Line]
  private let deletedHere: Set<Key>
  private let tombstones: Set<Sent>

  private var takenMessages: Set<Key> = []
  private var leftMessages: Set<Key> = []
  private var takenItems: Set<Key> = []
  private var leftItems: Set<Key> = []
  /// For each chat of the archive this device has, the wire ids it held before the first of these
  /// rows.
  private var heldBefore: [Key: Set<Key>] = [:]
  private var filedEarlier = false

  init(_ session: BackupSession, now: Int64) throws {
    self.session = session
    ownLines = try session.rows(
      "SELECT id, conversation_id, content, timestamp FROM messages WHERE type = 'SYSTEM'"
    ).map { row in
      Line(
        id: Self.text(row["id"]), chat: Self.text(row["conversation_id"]),
        content: Self.text(row["content"]), at: Self.integer(row["timestamp"]))
    }
    deletedHere = try Self.deletedHere(session)
    tombstones = Set(
      try session.rows(
        "SELECT sender_did, message_id FROM message_tombstones WHERE purge_at IS NULL OR purge_at > ?",
        [.integer(now)]
      ).map { Sent(sender: Self.key($0["sender_did"]), wireId: Self.key($0["message_id"])) })
  }

  /// The files under `attachments/` that the attachments held here name.
  static func filesNamed(_ session: BackupSession) throws -> Set<String> {
    var named: Set<String> = []
    try session.forEachRow("SELECT local_file, source_uri FROM attachments") { row in
      for column in row.columns {
        if case .text(let name) = column.value { named.insert(name) }
      }
    }
    return named
  }

  /// The rows of `decoded` to insert.
  mutating func take(_ decoded: RowCodec.Decoded) throws -> [ArchiveRow] {
    switch decoded.table {
    case "messages":
      return try takeMessages(decoded.rows)
    case "message_recipients":
      return decoded.rows.filter {
        !leftMessages.contains(Self.key($0["message_id"]))
          && !Self.owedCopies.contains(Self.text($0["status"]))
      }
    case "attachments":
      var taken: [ArchiveRow] = []
      for row in decoded.rows {
        if leftMessages.contains(Self.key(row["message_id"])) {
          leftItems.insert(Self.key(row["id"]))
        } else {
          takenItems.insert(Self.key(row["id"]))
          taken.append(row)
        }
      }
      return taken
    case "attachment_previews":
      return decoded.rows.filter { !leftItems.contains(Self.key($0["attachment_id"])) }
    default:
      return decoded.rows.filter { !leftMessages.contains(Self.key($0["message_id"])) }
    }
  }

  /// Settles what was taken once the archive has ended, `files` being the attachment files it
  /// brought.
  mutating func settle(files: [String]) throws {
    try dropLinesHeldTwice()
    try readWhatWasRead()
    try countWhatIsHeld()
    try settleItems(files: files)
  }

  private mutating func takeMessages(_ rows: [ArchiveRow]) throws -> [ArchiveRow] {
    var taken: [ArchiveRow] = []
    for row in rows {
      let held = filedEarlier ? nil : try heldAs(row)
      if held == .underItsRowId, !Self.isLine(row) { try giveBack(&taken) }
      var take = !filedEarlier && held == nil
      if take { take = try adds(row) }
      guard take else {
        leftMessages.insert(Self.key(row["id"]))
        continue
      }
      takenMessages.insert(Self.key(row["id"]))
      // The main device answers for what it sent: a peer that asks for lost messages again must
      // not get them from here too
      taken.append(Self.isOwn(row) ? Self.setting(row, "from_sync", .integer(1)) : row)
    }
    return taken
  }

  /// This history was filed before: takes out the rows of this run, those of the batch at hand
  /// (`batch`) not inserted yet.
  private mutating func giveBack(_ batch: inout [ArchiveRow]) throws {
    filedEarlier = true
    batch = []
    for id in takenMessages {
      try session.execute("DELETE FROM messages WHERE id = ?", [Self.value(id)])
    }
    leftMessages.formUnion(takenMessages)
    takenMessages = []
  }

  private func heldAs(_ row: ArchiveRow) throws -> Held? {
    guard let id = row["id"] else { return nil }
    let wire = [row["wire_sender_id"] ?? .null, row["wire_id"] ?? .null]
    if try session.exists("SELECT 1 FROM messages WHERE id = ?", [id]) { return .underItsRowId }
    let other = try session.exists(
      "SELECT 1 FROM messages WHERE wire_sender_id = ? AND wire_id = ?", wire)
    return other ? .underItsWireId : nil
  }

  private mutating func adds(_ row: ArchiveRow) throws -> Bool {
    guard case .text(let chat)? = row["conversation_id"] else { return false }
    let chatKey = Array(chat.utf8)
    if heldBefore[chatKey] == nil {
      guard try session.exists("SELECT 1 FROM conversations WHERE id = ?", [.text(chat)]) else {
        return false
      }
      heldBefore[chatKey] = Set(
        try session.rows("SELECT wire_id FROM messages WHERE conversation_id = ?", [.text(chat)])
          .map { Self.key($0["wire_id"]) })
    }
    if Self.isLine(row) { return true }
    if Self.isOwn(row), Self.text(row["status"]) == "FAILED" { return false }
    let wireId = Self.key(row["wire_id"])
    let sent = Sent(sender: Self.key(row["wire_sender_id"]), wireId: wireId)
    if deletedHere.contains(wireId) || tombstones.contains(sent) { return false }
    // A sender that moved to a new DID is renamed on each device in its own time, so the same
    // message can be held under the other one
    guard heldBefore[chatKey]?.contains(wireId) == true else { return true }
    return try !session.exists(
      """
      SELECT 1 FROM messages WHERE conversation_id = ? AND wire_id = ? AND content = ? AND type = ?
      """,
      [
        .text(chat), row["wire_id"] ?? .null, row["content"] ?? .null, row["type"] ?? .null,
      ])
  }

  /// Each line this device wrote stands for the nearest one of the archive that says the same, if
  /// that is near enough to be of the same event.
  private mutating func dropLinesHeldTwice() throws {
    for line in ownLines where heldBefore[Array(line.chat.utf8)] != nil {
      let near = try session.rows(
        """
        SELECT id FROM messages WHERE conversation_id = ? AND type = 'SYSTEM' AND content = ? \
        AND id <> ? AND ABS(timestamp - ?) <= ? ORDER BY ABS(timestamp - ?)
        """,
        [
          .text(line.chat), .text(line.content), .text(line.id), .integer(line.at),
          // The mediator holds a frame for its devices for less than a tombstone is kept, so two
          // lines further apart are not of one event
          .integer(MessageRetention.tombstoneMs), .integer(line.at),
        ])
      guard let twin = near.map({ Self.key($0["id"]) }).first(where: takenMessages.contains)
      else { continue }
      try session.execute("DELETE FROM messages WHERE id = ?", [Self.value(twin)])
      takenMessages.remove(twin)
    }
  }

  /// A chat keeps its unread count, so of the messages it counts only the newest stay unread and
  /// what was filed beyond them is read.
  private func readWhatWasRead() throws {
    for chat in heldBefore.keys {
      let beyond = try session.rows(
        """
        SELECT id FROM messages WHERE conversation_id = ?1 AND \(Self.unread) \
        ORDER BY timestamp DESC, id DESC \
        LIMIT -1 OFFSET (SELECT unread_count FROM conversations WHERE id = ?1)
        """, [Self.value(chat)])
      for row in beyond where takenMessages.contains(Self.key(row["id"])) {
        try session.execute(
          "UPDATE messages SET status = 'READ' WHERE id = ?", [row["id"] ?? .null])
      }
    }
  }

  /// What was read on the main device while the history was on its way is read in what came: the
  /// count is no more than the messages held unread.
  private func countWhatIsHeld() throws {
    let held =
      "(SELECT COUNT(*) FROM messages WHERE conversation_id = conversations.id AND \(Self.unread))"
    try session.execute(
      "UPDATE conversations SET unread_count = \(held) WHERE unread_count > \(held)", [])
  }

  /// An item whose file did not come is fetched again, or ends as expired when it has no blob to
  /// fetch.
  private func settleItems(files: [String]) throws {
    let brought = Set(files.map { Array($0.utf8) })
    for id in takenItems {
      guard
        let row = try session.firstRow(
          "SELECT transfer_state, local_file, blob_id FROM attachments WHERE id = ?",
          [Self.value(id)]),
        Self.text(row["transfer_state"]) == "AVAILABLE"
      else { continue }
      if case .text(let file)? = row["local_file"], brought.contains(Array(file.utf8)) { continue }
      let hasBlob = (row["blob_id"] ?? .null) != .null
      try session.execute(
        """
        UPDATE attachments SET transfer_state = ?, transferred_bytes = 0, local_file = NULL \
        WHERE id = ?
        """, [.text(hasBlob ? "REMOTE" : "EXPIRED"), Self.value(id)])
    }
  }

  /// The wire ids of what was deleted here and the main device has not been told of: a message of
  /// ours leaves no tombstone, so the archive may still hold it.
  private static func deletedHere(_ session: BackupSession) throws -> Set<Key> {
    var ids: Set<Key> = []
    let owed = try session.rows(
      "SELECT body FROM sync_outbox WHERE kind = ?", [.text(SyncKind.localDelete.rawValue)])
    for row in owed {
      guard let json = try? JSONObject(parsing: text(row["body"])),
        case .localDelete(_, let deleted) = SyncItem.decode(json)
      else { continue }
      ids.formUnion(deleted.map { Array($0.utf8) })
    }
    return ids
  }

  private static func isLine(_ row: ArchiveRow) -> Bool {
    text(row["type"]) == "SYSTEM"
  }

  /// A message the main device wrote itself travels under its row id; every other one has a row id
  /// of its own.
  private static func isOwn(_ row: ArchiveRow) -> Bool {
    !isLine(row) && row["id"] == row["wire_id"]
  }

  private static func setting(_ row: ArchiveRow, _ name: String, _ value: RowValue) -> ArchiveRow {
    var columns = row.columns.filter { $0.name != name }
    columns.append(ArchiveRow.Column(name, value))
    return ArchiveRow(columns)
  }

  private static func key(_ value: RowValue?) -> Key {
    Array(text(value).utf8)
  }

  private static func value(_ key: Key) -> RowValue {
    .text(String(decoding: key, as: UTF8.self))
  }

  private static func text(_ value: RowValue?) -> String {
    if case .text(let text)? = value { text } else { "" }
  }

  private static func integer(_ value: RowValue?) -> Int64 {
    if case .integer(let number)? = value { number } else { 0 }
  }
}
