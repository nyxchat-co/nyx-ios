import GRDB
import NyxCallProtocol
import NyxDomain

/// `group_calls` (`docs/protocols/group-calls.md`): the group calls a group announced, with the
/// secret each room derives from while it lives. Never carried in a backup.
public struct GRDBGroupCallStore: GroupCallStore {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  public func insertIfAbsent(_ call: GroupCall) async throws -> Bool {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT OR IGNORE INTO group_calls (call_id, group_id, starter_did, secret, video, \
          started_at, ended_at, own, joined_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          call.callId, call.groupId, call.starterDid, call.secret?.encoded, call.video,
          call.startedAt, call.endedAt, call.own, call.joinedAt,
        ])
      return db.changesCount > 0
    }
  }

  public func call(callId: String) async throws -> GroupCall? {
    try await database.read { db in
      try Row.fetchOne(db, sql: "SELECT * FROM group_calls WHERE call_id = ?", arguments: [callId])
        .map(Self.call)
    }
  }

  public func live(groupId: String) async throws -> [GroupCall] {
    try await database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT * FROM group_calls WHERE group_id = ? AND ended_at IS NULL \
          AND secret IS NOT NULL ORDER BY call_id ASC
          """,
        arguments: [groupId]
      ).map(Self.call)
    }
  }

  public func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> {
    let source = database.observe { db in
      try Row.fetchAll(
        db, sql: "SELECT * FROM group_calls WHERE group_id = ? ORDER BY started_at DESC",
        arguments: [groupId]
      ).map(Self.call)
    }
    return AsyncStream { continuation in
      let task = Task {
        do {
          for try await value in source { continuation.yield(value) }
        } catch {}
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  public func markJoined(callId: String, at: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE group_calls SET joined_at = ? WHERE call_id = ?", arguments: [at, callId])
    }
  }

  public func end(callId: String, at: Int64) async throws -> Bool {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_calls SET ended_at = ?, secret = NULL \
          WHERE call_id = ? AND ended_at IS NULL
          """,
        arguments: [at, callId])
      return db.changesCount > 0
    }
  }

  public func expire(startedBefore before: Int64, at: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_calls SET ended_at = ?, secret = NULL \
          WHERE ended_at IS NULL AND started_at < ?
          """,
        arguments: [at, before])
    }
  }

  private static func call(_ row: Row) -> GroupCall {
    let secret: String? = row["secret"]
    return GroupCall(
      callId: row["call_id"], groupId: row["group_id"], starterDid: row["starter_did"],
      secret: secret.flatMap(GroupCallSecret.init(encoded:)), video: row["video"],
      startedAt: row["started_at"], endedAt: row["ended_at"], own: row["own"],
      joinedAt: row["joined_at"])
  }
}
