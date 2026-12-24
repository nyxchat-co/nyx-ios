import GRDB

/// The group roster outbox of the app's database: nyx-android's `GroupRosterOutboxDao`, one method
/// per DAO method, with its SQL.
///
/// Each row is one member who still has to receive the group's roster. Rows are written when an
/// accept adds a member and removed once that member's frame has been handed to the socket. Each
/// write is a transaction of its own, or part of the `GRDBTransactionRunner` transaction the
/// caller runs in.
public struct GroupRosterOutboxStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Queues the roster for every row's recipient, in one transaction.
  ///
  /// REPLACE: re-queuing a recipient who is already waiting refreshes `queuedAt` and keeps a
  /// single row.
  public func enqueue(_ rows: [GroupRosterOutboxRecord]) async throws {
    try await database.write { db in
      for row in rows {
        try row.insert(db, onConflict: .replace)
      }
    }
  }

  /// Queues the roster for one member, unless it is queued for them already.
  public func enqueueIfAbsent(_ row: GroupRosterOutboxRecord) async throws {
    try await database.write { db in try row.insert(db, onConflict: .ignore) }
  }

  public func getAllQueued() async throws -> [GroupRosterOutboxRecord] {
    try await database.read { db in try GroupRosterOutboxRecord.fetchAll(db) }
  }

  /// The group DIDs of every member still waiting for `groupId`'s roster.
  public func getQueuedRecipients(groupId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db, sql: "SELECT recipient_did FROM group_roster_outbox WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
    }
  }

  /// Every group with at least one queued recipient, the group whose oldest row was queued first
  /// leading.
  public func getGroupsWithQueuedRoster() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_id FROM group_roster_outbox GROUP BY group_id ORDER BY MIN(queued_at) ASC
          """)
    }
  }

  /// Takes one recipient out of `groupId`'s queue.
  ///
  /// - Returns: The number of rows removed (0 or 1).
  @discardableResult
  public func remove(groupId: String, recipientDid: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM group_roster_outbox WHERE group_id = :groupId AND recipient_did = \
          :recipientDid
          """,
        arguments: ["groupId": groupId, "recipientDid": recipientDid])
      return db.changesCount
    }
  }

  /// Drops `groupId`'s whole queue.
  ///
  /// - Returns: The number of rows removed.
  @discardableResult
  public func clearGroup(groupId: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_roster_outbox WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
      return db.changesCount
    }
  }
}
