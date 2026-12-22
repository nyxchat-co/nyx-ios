import GRDB

/// The diagnostic log's table, `diag_event`: one row per event line, which the log appends in
/// batches and a report reads whole.
public struct DiagEventStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Stores `lines`, each with its own time (UTC seconds), in the order given.
  public func append(_ lines: [(t: Int64, line: String)]) async throws {
    try await database.write { db in
      for entry in lines {
        try db.execute(
          sql: "INSERT INTO diag_event (t, line) VALUES (:t, :line)",
          arguments: ["t": entry.t, "line": entry.line])
      }
    }
  }

  /// Every stored line, oldest first.
  public func lines() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(db, sql: "SELECT line FROM diag_event ORDER BY n")
    }
  }

  /// Drops the lines older than `cutoff` (UTC seconds) and, of the rest, all but the newest `keep`.
  public func sweep(before cutoff: Int64, keep: Int) async throws {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM diag_event WHERE t < :cutoff", arguments: ["cutoff": cutoff])
      try db.execute(
        sql: """
          DELETE FROM diag_event WHERE n NOT IN \
          (SELECT n FROM diag_event ORDER BY n DESC LIMIT :keep)
          """, arguments: ["keep": keep])
    }
  }

  public func clear() async throws {
    try await database.write { db in try db.execute(sql: "DELETE FROM diag_event") }
  }
}
