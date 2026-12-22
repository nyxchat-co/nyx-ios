import GRDB

/// The one row of `hidden_code` that holds the tag of the secret code: nyx-android's
/// `HiddenCodeDao`, one method per DAO method, with its SQL.
///
/// Reads and writes run through `NyxDatabase`, so they join a transaction of
/// `GRDBTransactionRunner` that the calling task runs in.
public struct HiddenCodeStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// The stored salt and tag, or nil while no code is set.
  public func get() async throws -> HiddenCodeRecord? {
    try await database.read { db in
      try HiddenCodeRecord.fetchOne(
        db, sql: "SELECT * FROM hidden_code WHERE id = :id",
        arguments: ["id": HiddenCodeRecord.rowId])
    }
  }

  /// Sets the code, replacing the one before.
  public func put(_ row: HiddenCodeRecord) async throws {
    try await database.write { db in try row.insert(db, onConflict: .replace) }
  }

  /// Removes the code, if there is one.
  public func clear() async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM hidden_code WHERE id = :id", arguments: ["id": HiddenCodeRecord.rowId])
    }
  }
}
