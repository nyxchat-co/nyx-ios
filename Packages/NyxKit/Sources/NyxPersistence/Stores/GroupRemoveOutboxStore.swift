import GRDB

/// The group remove outbox of the app's database (`docs/protocols/groups.md`, "Leaving and
/// removal"): nyx-android's `GroupRemoveOutboxDao`, one method per DAO method, with its SQL.
///
/// Each row is one member of a group who still has to receive a `group-remove` we sent as the
/// group's creator. Rows are written by the removal, and by a roster that adds a member after it,
/// and removed once that member's frame has been handed to the socket. Each write is a transaction
/// of its own, or part of the `GRDBTransactionRunner` transaction the caller runs in.
public struct GroupRemoveOutboxStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Queues the removal for every row's recipient, in one transaction.
  ///
  /// IGNORE: a row already queued stays as it is, with its first `queuedAt`.
  public func enqueue(_ rows: [GroupRemoveOutboxRecord]) async throws {
    try await database.write { db in
      for row in rows {
        try row.insert(db, onConflict: .ignore)
      }
    }
  }

  public func getAllQueued() async throws -> [GroupRemoveOutboxRecord] {
    try await database.read { db in try GroupRemoveOutboxRecord.fetchAll(db) }
  }

  /// Every removal still owed for `groupId`, oldest first.
  public func getQueued(groupId: String) async throws -> [GroupRemoveOutboxRecord] {
    try await database.read { db in
      try GroupRemoveOutboxRecord.fetchAll(
        db,
        sql: "SELECT * FROM group_remove_outbox WHERE group_id = :groupId ORDER BY queued_at ASC",
        arguments: ["groupId": groupId])
    }
  }

  /// Every group with at least one removal still owed, the group whose oldest row was queued first
  /// leading.
  public func getGroupsWithQueuedRemove() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_id FROM group_remove_outbox GROUP BY group_id ORDER BY MIN(queued_at) ASC
          """)
    }
  }

  /// Whether a removal is still owed from `ourGroupDid`.
  public func hasQueuedFrom(ourGroupDid: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: "SELECT COUNT(*) > 0 FROM group_remove_outbox WHERE our_group_did = :ourGroupDid",
        arguments: ["ourGroupDid": ourGroupDid]) ?? false
    }
  }

  /// Takes one owed removal out of the queue.
  ///
  /// - Returns: The number of rows removed (0 or 1).
  @discardableResult
  public func remove(groupId: String, removedDid: String, recipientDid: String) async throws
    -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM group_remove_outbox WHERE group_id = :groupId AND removed_did = :removedDid \
          AND recipient_did = :recipientDid
          """,
        arguments: ["groupId": groupId, "removedDid": removedDid, "recipientDid": recipientDid])
      return db.changesCount
    }
  }
}
