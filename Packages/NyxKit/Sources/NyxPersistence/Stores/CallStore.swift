import Foundation
import GRDB
import NyxCallProtocol
import NyxDomain
import NyxFoundation

/// `calls` and `call_seen` (`docs/protocols/calls.md`, "On the device"): the call log, the dedupe
/// set of call ids, and the lookup that tells which `ACTIVE` `DIRECT` conversation a call-lane
/// message belongs to.
public struct GRDBCallStore: CallStore {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  // MARK: - Log

  /// The visible calls: those of a conversation that is not hidden, so the Calls tab never names
  /// a hidden contact.
  private static let visibleLogSQL = """
    SELECT calls.* FROM calls JOIN conversations c ON c.id = calls.conversation_id \
    WHERE c.is_hidden = 0 ORDER BY calls.created_at DESC
    """

  public func file(_ entry: CallLogEntry) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT OR REPLACE INTO calls (call_id, conversation_id, direction, media, outcome, \
          created_at, connected_at, ended_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          entry.callID, entry.conversationID, entry.direction.rawValue,
          Self.mediaText(entry.media), entry.outcome.rawValue, entry.createdAt, entry.connectedAt,
          entry.endedAt,
        ])
    }
  }

  public func observeLog() -> AsyncStream<[CallLogEntry]> {
    let source = database.observe { db in
      try Row.fetchAll(db, sql: Self.visibleLogSQL).map(Self.entry)
    }
    return Self.unthrowing(source)
  }

  /// The newest call of each conversation that is not hidden, by conversation id: the one row per
  /// chat the chat list lays over its last message. SQLite takes the bare columns of a
  /// `MAX` aggregate from the row that holds the maximum.
  public func observeNewestCalls() -> AsyncThrowingStream<[String: CallLogEntry], any Error> {
    database.observe { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT calls.*, MAX(calls.created_at) FROM calls \
          JOIN conversations c ON c.id = calls.conversation_id \
          WHERE c.is_hidden = 0 GROUP BY calls.conversation_id
          """)
      return Dictionary(uniqueKeysWithValues: rows.map { ($0["conversation_id"], Self.entry($0)) })
    }
  }

  /// The log with each row's conversation name.
  public func observeLogRows() -> AsyncStream<[CallLogRow]> {
    Self.unthrowing(
      database.observe { db in
        var conversations:
          [String: (name: String, isCallable: Bool, picture: AttachmentImageRef?)] =
            [:]
        var rows: [CallLogRow] = []
        for row in try Row.fetchAll(db, sql: Self.visibleLogSQL) {
          let entry = Self.entry(row)
          if conversations[entry.conversationID] == nil {
            let named = try ConversationStore.Nicknamed.fetchOne(
              db,
              sql: """
                SELECT conversations.*, contacts.nickname AS nickname FROM conversations \
                LEFT JOIN contacts ON contacts.id = conversations.id WHERE conversations.id = ?
                """,
              arguments: [entry.conversationID])
            conversations[entry.conversationID] =
              named.map { named in
                let model = ConversationMapper.toDomainModel(
                  named.record, nickname: named.nickname)
                return (
                  model.displayName,
                  model.type == .direct && model.status == .active && !model.blocked,
                  model.pictureRef
                )
              } ?? ("", false, nil)
          }
          let conversation = conversations[entry.conversationID]
          rows.append(
            CallLogRow(
              entry: entry, displayName: conversation?.name ?? "",
              isCallable: conversation?.isCallable ?? false, picture: conversation?.picture))
        }
        return rows
      })
  }

  /// The peer of an `ACTIVE` `DIRECT` conversation to call out on, or nil for any other.
  public func callPeer(conversationID: String) async throws -> CallPeer? {
    try await database.read { db in
      guard
        let row = try ConversationRecord.fetchOne(
          db, sql: "SELECT * FROM conversations WHERE id = ?", arguments: [conversationID]),
        row.type == "DIRECT", row.status == "ACTIVE", !row.blocked
      else { return nil }
      let conversation = ConversationMapper.toDomainModel(
        row, lastMessage: nil, log: NyxLog(.persistence))
      guard let ours = conversation.participants.first(where: { $0.isCurrentUser }),
        let theirs = conversation.participants.first(where: { !$0.isCurrentUser })
      else { return nil }
      return CallPeer(
        conversationID: conversationID, ourDid: ours.userId, peerDid: theirs.userId,
        displayName: try Self.nickname(conversationID, in: db) ?? theirs.displayName,
        picture: conversation.pictureRef, isHidden: conversation.isHidden)
    }
  }

  public func isMuted(conversationID: String) async -> Bool {
    let now = Int64(Date().timeIntervalSince1970 * 1_000)
    let until = try? await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT muted_until FROM conversations WHERE id = ?", arguments: [conversationID])
    }
    return (until ?? nil).map { $0 > now } ?? false
  }

  /// Whether `conversationID` is one to call out on (`callPeer(conversationID:)`), now and each
  /// time the conversation's row changes: a block, an unblock or a leave.
  public func observeCallable(conversationID: String) -> AsyncStream<Bool> {
    Self.unthrowing(
      database.observe { db in
        try Row.fetchOne(
          db,
          sql: """
            SELECT 1 FROM conversations \
            WHERE id = ? AND type = 'DIRECT' AND status = 'ACTIVE' AND blocked = 0
            """,
          arguments: [conversationID]
        ) != nil
      })
  }

  public func observeConversationLog(conversationID: String) -> AsyncStream<[CallLogEntry]> {
    Self.unthrowing(
      database.observe { db in
        try Row.fetchAll(
          db, sql: "SELECT * FROM calls WHERE conversation_id = ? ORDER BY created_at DESC",
          arguments: [conversationID]
        ).map(Self.entry)
      })
  }

  public func log(conversationID: String) async throws -> [CallLogEntry] {
    try await database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT * FROM calls WHERE conversation_id = ? ORDER BY created_at DESC",
        arguments: [conversationID]
      ).map(Self.entry)
    }
  }

  /// Removes the rows of `callIDs` from the log; local only, no peer is told.
  public func delete(callIDs: [String]) async throws {
    try await database.write { db in
      for callID in callIDs {
        try db.execute(sql: "DELETE FROM calls WHERE call_id = ?", arguments: [callID])
      }
    }
  }

  /// Removes every call with the conversation `conversationID` from the log.
  public func deleteLog(conversationID: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM calls WHERE conversation_id = ?", arguments: [conversationID])
    }
  }

  /// Removes the calls of every conversation that is not hidden, the ones the Calls tab lists.
  public func deleteVisible() async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM calls WHERE conversation_id NOT IN \
          (SELECT id FROM conversations WHERE is_hidden = 1)
          """)
    }
  }

  // MARK: - Dedupe

  public func markSeen(callID: String, ended: Bool) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO call_seen (call_id, ended, seen_at) VALUES (?, ?, ?) \
          ON CONFLICT(call_id) DO UPDATE SET ended = MAX(ended, excluded.ended)
          """,
        arguments: [callID, ended, Int64(Date().timeIntervalSince1970 * 1_000)])
    }
  }

  public func inProgress() async throws -> [CallLogEntry] {
    try await database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT * FROM calls WHERE outcome = ?",
        arguments: [CallOutcome.inProgress.rawValue]
      ).map(Self.entry)
    }
  }

  public func seen() async throws -> [String: Bool] {
    try await database.read { db in
      var result: [String: Bool] = [:]
      for row in try Row.fetchAll(db, sql: "SELECT call_id, ended FROM call_seen") {
        result[row["call_id"]] = row["ended"]
      }
      return result
    }
  }

  public func prune() async throws {
    let now = Int64(Date().timeIntervalSince1970 * 1_000)
    let day: Int64 = 86_400_000
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM call_seen WHERE seen_at < ?",
        arguments: [now - Int64(CallConstants.callSeenRetentionDays) * day])
      try db.execute(
        sql: "DELETE FROM calls WHERE created_at < ?",
        arguments: [now - Int64(CallConstants.logRetentionDays) * day])
    }
  }

  // MARK: - Who a call belongs to

  /// Whether the `ACTIVE` `DIRECT` conversation of the pair is one the person blocked.
  public func isBlocked(from peerDid: String, to ourDid: String) async throws -> Bool {
    try await database.read { db in
      try Self.chat(from: peerDid, to: ourDid, blocked: true, in: db) != nil
    }
  }

  /// The peer of an `ACTIVE` `DIRECT` conversation that is not blocked, where `peerDid` is
  /// the other participant and `ourDid` is the participant marked as ours; nil for anything else.
  /// A ring to the new DID of our own move that the contact has not been answered yet is for the
  /// chat as it stands: the contact may call the moment it applied the rebind, before the chat
  /// names the new DID. The peer then carries the new DID as ours.
  public func peer(from peerDid: String, to ourDid: String) async throws -> CallPeer? {
    try await database.read { db in
      guard let row = try Self.chat(from: peerDid, to: ourDid, blocked: false, in: db) else {
        return nil
      }
      let conversation = ConversationMapper.toDomainModel(
        row, lastMessage: nil, log: NyxLog(.persistence))
      let name =
        try Self.nickname(row.id, in: db)
        ?? conversation.participants.first { $0.userId == peerDid }?.displayName
        ?? conversation.displayName
      return CallPeer(
        conversationID: row.id, ourDid: ourDid, peerDid: peerDid, displayName: name,
        picture: conversation.pictureRef, isHidden: conversation.isHidden)
    }
  }

  private static func chat(
    from peerDid: String, to ourDid: String, blocked: Bool, in db: Database
  ) throws -> ConversationRecord? {
    let own = try MailboxStore.ownDidOfMove(to: ourDid, in: db) ?? ourDid
    let rows = try ConversationRecord.fetchAll(
      db,
      sql: """
        SELECT * FROM conversations \
        WHERE type = 'DIRECT' AND status = 'ACTIVE' AND blocked = ? \
        AND participants LIKE '%' || ? || '%'
        """,
      arguments: [blocked, peerDid])
    return rows.first { row in
      ConversationMapper.hasParticipant(row, peerDid)
        && ConversationMapper.currentUserIds(row.participants).contains {
          $0.utf8.elementsEqual(own.utf8)
        }
    }
  }

  private static func nickname(_ conversationID: String, in db: Database) throws -> String? {
    try String.fetchOne(
      db, sql: "SELECT nickname FROM contacts WHERE id = ?", arguments: [conversationID])
  }

  // MARK: - Rows

  private static func mediaText(_ media: Set<CallMedia>) -> String {
    media.contains(.video) ? "audio,video" : "audio"
  }

  private static func entry(_ row: Row) -> CallLogEntry {
    let media: String = row["media"]
    var kinds: Set<CallMedia> = [.audio]
    if media.contains("video") { kinds.insert(.video) }
    let direction: String = row["direction"]
    let outcome: String = row["outcome"]
    return CallLogEntry(
      callID: row["call_id"], conversationID: row["conversation_id"],
      direction: CallDirection(rawValue: direction) ?? .outgoing, media: kinds,
      outcome: CallOutcome.read(outcome), createdAt: row["created_at"],
      connectedAt: row["connected_at"], endedAt: row["ended_at"])
  }

  private static func unthrowing<T: Sendable>(_ source: AsyncThrowingStream<T, any Error>)
    -> AsyncStream<T>
  {
    AsyncStream { continuation in
      let task = Task {
        do {
          for try await value in source { continuation.yield(value) }
        } catch {}
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
