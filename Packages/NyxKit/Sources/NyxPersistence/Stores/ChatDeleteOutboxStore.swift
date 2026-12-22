import GRDB

/// The `chat-delete` outbox of the app's database: nyx-android's `ChatDeleteOutboxDao`, one method
/// per DAO method, with its SQL.
///
/// Each row is a request still owed to the peer of a direct chat deleted for everyone. Each write
/// is a transaction of its own, or part of the `GRDBTransactionRunner` transaction the caller runs
/// in, as the delete's own is.
public struct ChatDeleteOutboxStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Queues the request.
  ///
  /// IGNORE: a request already queued for the pair keeps its first `queuedAt`.
  public func enqueue(_ row: ChatDeleteOutboxRecord) async throws {
    try await database.write { db in
      try row.insert(db, onConflict: .ignore)
    }
  }

  /// Every request still owed, oldest first.
  public func getAll() async throws -> [ChatDeleteOutboxRecord] {
    try await database.read { db in
      try ChatDeleteOutboxRecord.fetchAll(
        db, sql: "SELECT * FROM chat_delete_outbox ORDER BY queued_at ASC")
    }
  }

  /// Ends the request for the pair.
  ///
  /// - Returns: The number of rows removed (0 or 1).
  @discardableResult
  public func remove(ourDid: String, peerDid: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM chat_delete_outbox WHERE our_did = :ourDid AND peer_did = :peerDid",
        arguments: ["ourDid": ourDid, "peerDid": peerDid])
      return db.changesCount
    }
  }
}
