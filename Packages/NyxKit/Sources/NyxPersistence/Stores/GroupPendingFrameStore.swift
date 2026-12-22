import GRDB

/// The chat and attachment frames that arrived before the roster naming their sender:
/// nyx-android's `GroupPendingFrameDao`, one method per DAO method, with its SQL.
///
/// Each write is a transaction of its own, or part of the `GRDBTransactionRunner` transaction the
/// caller runs in.
public struct GroupPendingFrameStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Keeps one frame for later. A row whose `id` is 0 gets the next key.
  ///
  /// IGNORE: a frame already kept stays as it is, in its place in the order.
  ///
  /// - Returns: The new row id, or -1 when the same frame was already kept.
  @discardableResult
  public func insert(_ row: GroupPendingFrameRecord) async throws -> Int64 {
    try await database.write { db in
      return try row.insertOrIgnore(db)
    }
  }

  /// Drops every frame received before `cutoff`, in every group.
  @discardableResult
  public func deleteOlderThan(cutoff: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_pending_frames WHERE received_at < :cutoff",
        arguments: ["cutoff": cutoff])
      return db.changesCount
    }
  }

  /// Drops all but the `keep` newest frames `senderDid` has kept for `groupId`.
  @discardableResult
  public func trimSender(groupId: String, senderDid: String, keep: Int) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM group_pending_frames WHERE group_id = :groupId AND sender_did = :senderDid \
          AND id NOT IN (SELECT id FROM group_pending_frames WHERE group_id = :groupId AND \
          sender_did = :senderDid ORDER BY id DESC LIMIT :keep)
          """,
        arguments: ["groupId": groupId, "senderDid": senderDid, "keep": keep])
      return db.changesCount
    }
  }

  /// Drops all but the `keep` newest frames kept for `groupId`.
  @discardableResult
  public func trimGroup(groupId: String, keep: Int) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM group_pending_frames WHERE group_id = :groupId AND id NOT IN \
          (SELECT id FROM group_pending_frames WHERE group_id = :groupId ORDER BY id DESC \
          LIMIT :keep)
          """,
        arguments: ["groupId": groupId, "keep": keep])
      return db.changesCount
    }
  }

  /// Drops the oldest frames `senderDid` has kept for `groupId` until the newest ones that stay
  /// take at most `keepBytes`.
  @discardableResult
  public func trimSenderBytes(groupId: String, senderDid: String, keepBytes: Int) async throws
    -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM group_pending_frames WHERE id IN (SELECT id FROM (SELECT id, \
          SUM(LENGTH(CAST(frame AS BLOB))) OVER (ORDER BY id DESC) AS running \
          FROM group_pending_frames WHERE group_id = :groupId AND sender_did = :senderDid) \
          WHERE running > :keepBytes)
          """,
        arguments: ["groupId": groupId, "senderDid": senderDid, "keepBytes": keepBytes])
      return db.changesCount
    }
  }

  /// Drops the oldest frames kept for `groupId` until the newest ones that stay take at most
  /// `keepBytes`.
  @discardableResult
  public func trimGroupBytes(groupId: String, keepBytes: Int) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM group_pending_frames WHERE id IN (SELECT id FROM (SELECT id, \
          SUM(LENGTH(CAST(frame AS BLOB))) OVER (ORDER BY id DESC) AS running \
          FROM group_pending_frames WHERE group_id = :groupId) WHERE running > :keepBytes)
          """,
        arguments: ["groupId": groupId, "keepBytes": keepBytes])
      return db.changesCount
    }
  }

  /// The frames of `groupId` whose sender is a current member of it now, oldest first.
  public func getReleasable(groupId: String) async throws -> [GroupPendingFrameRecord] {
    try await database.read { db in
      try GroupPendingFrameRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM group_pending_frames WHERE group_id = :groupId AND sender_did IN \
          (SELECT group_did FROM group_members WHERE group_id = :groupId AND is_self = 0 AND \
          left_at IS NULL) ORDER BY id ASC
          """,
        arguments: ["groupId": groupId])
    }
  }

  public func delete(id: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_pending_frames WHERE id = :id", arguments: ["id": id])
    }
  }

  /// Drops every frame kept for `groupId`.
  @discardableResult
  public func clearGroup(groupId: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_pending_frames WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
      return db.changesCount
    }
  }
}
