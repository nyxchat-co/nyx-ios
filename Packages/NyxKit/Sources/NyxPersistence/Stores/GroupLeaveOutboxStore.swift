import GRDB

/// The group leave outbox of the app's database: nyx-android's `GroupLeaveOutboxDao`, one method
/// per DAO method, with its SQL.
///
/// Each row is one member of a group we left who still has to receive our `group-leave`, or an
/// accepter we refused into a group we are in. Rows are written by the leave, by an accept of an
/// invite it cancelled or by a refused accept, and removed once that member's frame has been handed
/// to the socket. Each write is a transaction of its own, or part of the
/// `GRDBTransactionRunner` transaction the caller runs in.
public struct GroupLeaveOutboxStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Queues the leave for every row's recipient, in one transaction.
  ///
  /// IGNORE: a row already queued stays as it is, with its first `queuedAt`.
  public func enqueue(_ rows: [GroupLeaveOutboxRecord]) async throws {
    try await database.write { db in
      for row in rows {
        try row.insert(db, onConflict: .ignore)
      }
    }
  }

  /// Every leave still owed for `groupId`, oldest first.
  public func getQueued(groupId: String) async throws -> [GroupLeaveOutboxRecord] {
    try await database.read { db in
      try GroupLeaveOutboxRecord.fetchAll(
        db,
        sql: "SELECT * FROM group_leave_outbox WHERE group_id = :groupId ORDER BY queued_at ASC",
        arguments: ["groupId": groupId])
    }
  }

  /// Every leave of `groupId` that may leave at `now`: one from a DID that has a delay waits for it
  /// (`setDelay`), oldest first.
  public func getDue(groupId: String, now: Int64) async throws -> [GroupLeaveOutboxRecord] {
    try await database.read { db in
      try GroupLeaveOutboxRecord.fetchAll(
        db,
        sql: """
          SELECT o.* FROM group_leave_outbox AS o LEFT JOIN group_leave_delay AS d \
          ON d.group_id = o.group_id AND d.our_group_did = o.our_group_did \
          WHERE o.group_id = :groupId AND (d.not_before IS NULL OR d.not_before <= :now) \
          ORDER BY o.queued_at ASC
          """,
        arguments: ["groupId": groupId, "now": now])
    }
  }

  /// The times after `now` at which a held leave is free to go.
  public func getHeldUntil(now: Int64) async throws -> [Int64] {
    try await database.read { db in
      try Int64.fetchAll(
        db,
        sql: """
          SELECT DISTINCT d.not_before FROM group_leave_outbox AS o JOIN group_leave_delay AS d \
          ON d.group_id = o.group_id AND d.our_group_did = o.our_group_did \
          WHERE d.not_before > :now
          """,
        arguments: ["now": now])
    }
  }

  /// The leaves from `ourGroupDid` of `groupId` wait until `notBefore`: the second DID of a moving
  /// group sends minutes behind the first.
  public func setDelay(groupId: String, ourGroupDid: String, notBefore: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT OR REPLACE INTO group_leave_delay (group_id, our_group_did, not_before) \
          VALUES (:groupId, :ourGroupDid, :notBefore)
          """,
        arguments: ["groupId": groupId, "ourGroupDid": ourGroupDid, "notBefore": notBefore])
    }
  }

  /// Drops the leaves from `ourGroupDid` queued before `cutoff`: the ones no session ever opened
  /// for, or the refusals queued when we are out of the group.
  public func dropQueued(ourGroupDid: String, before cutoff: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_leave_outbox WHERE our_group_did = :did AND queued_at < :cutoff",
        arguments: ["did": ourGroupDid, "cutoff": cutoff])
    }
  }

  /// Every group with at least one leave still owed, the group whose oldest row was queued first
  /// leading.
  public func getGroupsWithQueuedLeave() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_id FROM group_leave_outbox GROUP BY group_id ORDER BY MIN(queued_at) ASC
          """)
    }
  }

  /// Whether a leave is still owed from `ourGroupDid`.
  public func hasQueuedFrom(ourGroupDid: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: "SELECT COUNT(*) > 0 FROM group_leave_outbox WHERE our_group_did = :ourGroupDid",
        arguments: ["ourGroupDid": ourGroupDid]) ?? false
    }
  }

  /// Takes one owed leave out of the queue.
  ///
  /// - Returns: The number of rows removed (0 or 1).
  @discardableResult
  public func remove(groupId: String, ourGroupDid: String, recipientDid: String) async throws
    -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM group_leave_outbox WHERE group_id = :groupId AND our_group_did = \
          :ourGroupDid AND recipient_did = :recipientDid
          """,
        arguments: ["groupId": groupId, "ourGroupDid": ourGroupDid, "recipientDid": recipientDid])
      return db.changesCount
    }
  }
}
