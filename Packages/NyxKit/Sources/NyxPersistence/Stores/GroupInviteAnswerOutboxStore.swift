import GRDB

/// The invite answer outbox of the app's database (`docs/protocols/groups.md`, "Creating and
/// joining"): nyx-android's `GroupInviteAnswerOutboxDao`, one method per DAO method, with its SQL.
///
/// Each row is one invite to a group we are already in whose inviter still has to receive our
/// `group-invite-accept`. Rows are written with the invite, and removed once the frame has been
/// handed to the socket or the answer is no longer owed. Each write is a transaction of its own,
/// or part of the `GRDBTransactionRunner` transaction the caller runs in.
public struct GroupInviteAnswerOutboxStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Queues the answer to one invite.
  ///
  /// IGNORE: an invite already queued stays as it is, with its first `queuedAt`.
  ///
  /// - Returns: The new row id, or -1 when the invite was already queued.
  @discardableResult
  public func enqueue(_ row: GroupInviteAnswerOutboxRecord) async throws -> Int64 {
    try await database.write { db in
      return try row.insertOrIgnore(db)
    }
  }

  /// Every answer still owed in `groupId`, oldest first.
  public func getQueued(groupId: String) async throws -> [GroupInviteAnswerOutboxRecord] {
    try await database.read { db in
      try GroupInviteAnswerOutboxRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM group_invite_answer_outbox WHERE group_id = :groupId ORDER BY queued_at \
          ASC
          """,
        arguments: ["groupId": groupId])
    }
  }

  /// Every group with at least one answer still owed, the group whose oldest row was queued first
  /// leading.
  public func getGroupsWithQueuedAnswer() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_id FROM group_invite_answer_outbox GROUP BY group_id ORDER BY \
          MIN(queued_at) ASC
          """)
    }
  }

  /// Takes the answer to the invite with `nonce` out of `groupId`'s queue.
  ///
  /// - Returns: The number of rows removed (0 or 1).
  @discardableResult
  public func remove(groupId: String, nonce: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_invite_answer_outbox WHERE group_id = :groupId AND nonce = :nonce",
        arguments: ["groupId": groupId, "nonce": nonce])
      return db.changesCount
    }
  }

  /// Drops `groupId`'s whole queue: the group is no longer ACTIVE for us.
  ///
  /// - Returns: The number of rows removed.
  @discardableResult
  public func clearGroup(groupId: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_invite_answer_outbox WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
      return db.changesCount
    }
  }
}
