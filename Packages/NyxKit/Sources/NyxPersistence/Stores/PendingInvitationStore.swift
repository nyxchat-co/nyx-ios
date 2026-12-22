import GRDB

/// The incoming connection INVITEs waiting for the user's answer (`pending_invitations`,
/// `PendingInvitationRecord`): nyx-android's `PendingInvitationDao`
/// (`data/local/database/dao/PendingInvitationDao.kt`), one method per DAO method, with its SQL.
public struct PendingInvitationStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Writes `row`; an INVITE already waiting keeps its row, and its place in the order, when the
  /// same INVITE is handled again (IGNORE).
  ///
  /// - Returns: The new row id, or -1 when the invitation was already stored.
  public func insert(_ row: PendingInvitationRecord) async throws -> Int64 {
    try await database.write { db in
      try row.insert(db, onConflict: .ignore)
      return db.changesCount > 0 ? db.lastInsertedRowID : -1
    }
  }

  /// Every invitation waiting, oldest first, read again whenever they change.
  public func observeAll() -> AsyncThrowingStream<[PendingInvitationRecord], any Error> {
    database.observe { db in
      try PendingInvitationRecord.fetchAll(
        db, sql: "SELECT * FROM pending_invitations ORDER BY received_at ASC, rowid ASC")
    }
  }

  public func get(inviteId: String, senderDid: String) async throws -> PendingInvitationRecord? {
    try await database.read { db in
      try PendingInvitationRecord.fetchOne(
        db,
        sql:
          "SELECT * FROM pending_invitations WHERE invite_id = :inviteId AND sender_did = :senderDid",
        arguments: ["inviteId": inviteId, "senderDid": senderDid])
    }
  }

  /// The invitation was answered.
  ///
  /// - Returns: How many rows went.
  public func delete(inviteId: String, senderDid: String) async throws -> Int {
    try await execute(
      "DELETE FROM pending_invitations WHERE invite_id = :inviteId AND sender_did = :senderDid",
      ["inviteId": inviteId, "senderDid": senderDid])
  }

  /// Every invitation that named this nonce: once one scan is accepted, the others are moot.
  public func deleteByInviteId(_ inviteId: String) async throws -> Int {
    try await execute(
      "DELETE FROM pending_invitations WHERE invite_id = :inviteId", ["inviteId": inviteId])
  }

  /// Drops the invitations stored strictly before `cutoff`.
  ///
  /// - Returns: How many rows went.
  public func deleteReceivedBefore(_ cutoff: Int64) async throws -> Int {
    try await execute(
      "DELETE FROM pending_invitations WHERE received_at < :cutoff", ["cutoff": cutoff])
  }

  private func execute(_ sql: String, _ arguments: StatementArguments) async throws -> Int {
    try await database.write { db in
      try db.execute(sql: sql, arguments: arguments)
      return db.changesCount
    }
  }
}
