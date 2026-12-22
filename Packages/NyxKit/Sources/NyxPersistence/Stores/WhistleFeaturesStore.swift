import GRDB

/// `whistle_features` (`docs/protocols/attachments.md`), what each whistle thread's organisation
/// takes from the source, one row per thread: nyx-android's `WhistleFeaturesDao`, one method per
/// DAO method, with its SQL.
///
/// Each write is a transaction of its own, or part of the `GRDBTransactionRunner` transaction the
/// caller runs in, and fails with SQLite's foreign key error when the row's conversation does not
/// exist. The stream is Room's `Flow`: a `ValueObservation` that gives the query's result now and
/// again after each commit that changes what it read, and fails with the query's error.
public struct WhistleFeaturesStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// `conversationId`'s row, now and on every change; nil while it has none.
  public func observe(conversationId: String) -> AsyncThrowingStream<
    WhistleFeaturesRecord?, any Error
  > {
    database.observe { db in
      try WhistleFeaturesRecord.fetchOne(
        db, sql: "SELECT * FROM whistle_features WHERE conversation_id = :conversationId",
        arguments: ["conversationId": conversationId])
    }
  }

  /// `conversationId`'s row, or nil when it has none.
  public func get(conversationId: String) async throws -> WhistleFeaturesRecord? {
    try await database.read { db in
      try WhistleFeaturesRecord.fetchOne(
        db, sql: "SELECT * FROM whistle_features WHERE conversation_id = :conversationId",
        arguments: ["conversationId": conversationId])
    }
  }

  /// Writes `row` in place of what its thread held (REPLACE). Its conversation must exist.
  public func upsert(_ row: WhistleFeaturesRecord) async throws {
    try await database.write { db in try row.insert(db, onConflict: .replace) }
  }
}
