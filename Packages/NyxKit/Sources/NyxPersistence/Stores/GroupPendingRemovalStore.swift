import GRDB

/// The removals from somebody we do not know to be the group's admin (`docs/protocols/groups.md`,
/// "Leaving and removal"): nyx-android's `GroupPendingRemovalDao`, one method per DAO method, with
/// its SQL.
///
/// Rows are written by a `group-remove` that cannot be applied yet. A row goes when its sender is
/// the admin and it is applied, when its sender is no longer a member, when it is too old, or when
/// the group is no longer ours. Each write is a transaction of its own, or part of the
/// `GRDBTransactionRunner` transaction the caller runs in.
public struct GroupPendingRemovalStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Keeps one removal for later. A row whose `id` is 0 gets the next key.
  ///
  /// IGNORE: a removal already kept stays as it is, in its place in the order.
  ///
  /// - Returns: The new row id, or -1 when the same removal from the same sender was already kept.
  @discardableResult
  public func insert(_ row: GroupPendingRemovalRecord) async throws -> Int64 {
    try await database.write { db in
      return try row.insertOrIgnore(db)
    }
  }

  /// Drops all but the `keep` newest rows `senderDid` has kept for `groupId`. Rows of every other
  /// sender stay. A negative `keep` drops nothing, as SQLite reads a negative `LIMIT` as none.
  ///
  /// - Returns: The number of rows dropped.
  @discardableResult
  public func trimSender(groupId: String, senderDid: String, keep: Int) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM group_pending_removals WHERE group_id = :groupId AND sender_did = :senderDid \
          AND id NOT IN (SELECT id FROM group_pending_removals WHERE group_id = :groupId AND \
          sender_did = :senderDid ORDER BY id DESC LIMIT :keep)
          """,
        arguments: ["groupId": groupId, "senderDid": senderDid, "keep": keep])
      return db.changesCount
    }
  }

  /// Drops all but the `keep` newest rows of `groupId` whose sender is not a current member of
  /// it: a DID the group has no row for, a member who left, or one of our own rows. Rows of a
  /// sender who is a current member stay, whatever their age.
  ///
  /// - Returns: The number of rows dropped.
  @discardableResult
  public func trimNonMemberSenders(groupId: String, keep: Int) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_pending_removals WHERE group_id = :groupId "
          + "AND sender_did NOT IN (SELECT group_did FROM group_members "
          + "WHERE group_id = :groupId AND is_self = 0 AND left_at IS NULL) "
          + "AND id NOT IN (SELECT id FROM group_pending_removals WHERE group_id = :groupId "
          + "AND sender_did NOT IN (SELECT group_did FROM group_members "
          + "WHERE group_id = :groupId AND is_self = 0 AND left_at IS NULL) "
          + "ORDER BY id DESC LIMIT :keep)",
        arguments: ["groupId": groupId, "keep": keep])
      return db.changesCount
    }
  }

  /// Every removal kept for `groupId`, oldest first.
  public func getForGroup(groupId: String) async throws -> [GroupPendingRemovalRecord] {
    try await database.read { db in
      try GroupPendingRemovalRecord.fetchAll(
        db, sql: "SELECT * FROM group_pending_removals WHERE group_id = :groupId ORDER BY id ASC",
        arguments: ["groupId": groupId])
    }
  }

  /// Drops the removal `id`, once it was applied or can never be.
  public func delete(id: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_pending_removals WHERE id = :id", arguments: ["id": id])
    }
  }

  /// Drops the removals of every group received before `cutoff`.
  public func deleteReceivedBefore(_ cutoff: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_pending_removals WHERE received_at < :cutoff",
        arguments: ["cutoff": cutoff])
    }
  }

  /// Drops every removal kept for `groupId`.
  ///
  /// - Returns: The number of rows dropped.
  @discardableResult
  public func clearGroup(groupId: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_pending_removals WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
      return db.changesCount
    }
  }
}
