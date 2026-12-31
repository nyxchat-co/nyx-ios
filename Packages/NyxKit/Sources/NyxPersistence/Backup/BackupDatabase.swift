import Foundation
import GRDB
import NyxArchiveFormat

/// A column of a table as `PRAGMA table_info` reports it.
public struct BackupColumn: Sendable, Equatable {
  public var name: String
  public var type: String
  public var notNull: Bool
  public var hasDefault: Bool

  public init(name: String, type: String, notNull: Bool, hasDefault: Bool) {
    self.name = name
    self.type = type
    self.notNull = notNull
    self.hasDefault = hasDefault
  }
}

/// The raw access to the database the backup archive needs: rows as they are stored, the table
/// layout, and the clearing of every table. nyx-android's `BackupExporter` and `BackupImporter`
/// reach the same through `RoomDatabase.query`, `openHelper` and `clearAllTables()`.
///
/// `NyxDatabase.read(_:)` and `write(_:)` are internal, so this type lives in the module. The
/// closures it takes run synchronously on a GRDB connection's queue, which is what lets the archive
/// code read and write blocking byte streams inside one transaction: `readSnapshot(_:)` holds one
/// read transaction, a consistent snapshot of every table, and `write(_:)` holds the writer.
public struct BackupDatabase: Sendable {
  /// The schema version a manifest names: nyx-android's Room version, which the schema mirrors
  /// (`AppDatabaseSchema.androidVersion`), never the iOS file's own version. Each platform refuses
  /// an archive of a version newer than its own, so the two must agree on what the number means.
  public static let appSchema = AppDatabaseSchema.androidVersion

  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Runs `body` in one read transaction: every query in it sees the same snapshot, and writes
  /// that commit meanwhile stay out of it.
  ///
  /// - Throws: `NyxDatabaseError.closed` while the database is locked; what `body` throws.
  public func readSnapshot<T: Sendable>(
    _ body: @escaping @Sendable (BackupSession) throws -> T
  ) async throws -> T {
    try await database.read { db in try body(BackupSession(db)) }
  }

  /// Runs `body` in one write transaction: everything it writes commits together when it returns
  /// and none of it does when it throws.
  ///
  /// - Throws: `NyxDatabaseError.closed` while the database is locked; what `body` throws.
  public func write<T: Sendable>(
    _ body: @escaping @Sendable (BackupSession) throws -> T
  ) async throws -> T {
    try await database.write { db in try body(BackupSession(db)) }
  }

  /// Deletes every row of every table, as Room's `clearAllTables()` does, in one transaction.
  /// Foreign keys are checked at its end, not row by row, so the order of the tables does not
  /// matter.
  public func clearAllTables() async throws {
    try await database.write { db in
      try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
      let tables = try String.fetchAll(
        db,
        sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
      for table in tables {
        try db.execute(sql: "DELETE FROM \(Self.quote(table))")
      }
    }
  }

  /// Deletes every row of `tables`, in the order given, in one transaction, with foreign keys
  /// checked at its end.
  public func clear(tables: [String]) async throws {
    try await database.write { db in
      try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
      for table in tables {
        try db.execute(sql: "DELETE FROM \(Self.quote(table))")
      }
    }
  }

  /// Whether `error` is a constraint of the database refusing a row (a `NOT NULL`, a unique key or
  /// a foreign key), which an archive can cause, as opposed to a full disk or a closed database.
  public static func isConstraintViolation(_ error: any Error) -> Bool {
    (error as? DatabaseError)?.resultCode == .SQLITE_CONSTRAINT
  }

  static func quote(_ identifier: String) -> String {
    "`" + identifier.replacingOccurrences(of: "`", with: "``") + "`"
  }
}

/// One transaction of `BackupDatabase`, valid while its closure runs. Not `Sendable`.
public final class BackupSession {
  private let db: Database

  init(_ db: Database) {
    self.db = db
  }

  /// Calls `body` with each row `sql` gives, in order, one at a time: a table too large to hold is
  /// read as it is written. A value is what SQLite stores: an integer, a real, a string, a BLOB or
  /// null.
  public func forEachRow(_ sql: String, _ body: (ArchiveRow) throws -> Void) throws {
    let cursor = try Row.fetchCursor(db, sql: sql)
    while let row = try cursor.next() {
      try body(Self.archiveRow(row))
    }
  }

  /// Every row `sql` gives.
  public func rows(_ sql: String) throws -> [ArchiveRow] {
    var rows: [ArchiveRow] = []
    try forEachRow(sql) { rows.append($0) }
    return rows
  }

  /// The rows `sql` gives with `arguments` bound in order.
  public func rows(_ sql: String, _ arguments: [RowValue]) throws -> [ArchiveRow] {
    try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments.map(Self.databaseValue)))
      .map(Self.archiveRow)
  }

  /// The first column of the first row as an integer, or 0 when there is no row.
  public func count(_ sql: String) throws -> Int64 {
    try Int64.fetchOne(db, sql: sql) ?? 0
  }

  /// The first row `sql` gives with `arguments` bound in order, or nil when it gives none.
  public func firstRow(_ sql: String, _ arguments: [RowValue]) throws -> ArchiveRow? {
    try Row.fetchOne(db, sql: sql, arguments: StatementArguments(arguments.map(Self.databaseValue)))
      .map(Self.archiveRow)
  }

  /// Whether `sql`, with `arguments` bound in order, gives a row.
  public func exists(_ sql: String, _ arguments: [RowValue]) throws -> Bool {
    try firstRow(sql, arguments) != nil
  }

  /// The columns of `table`, in order.
  public func columns(of table: String) throws -> [BackupColumn] {
    try Row.fetchAll(db, sql: "PRAGMA table_info(\(BackupDatabase.quote(table)))").map { row in
      let defaultValue: DatabaseValue = row["dflt_value"]
      return BackupColumn(
        name: row["name"] ?? "", type: row["type"] ?? "", notNull: (row["notnull"] ?? 0) == 1,
        hasDefault: !defaultValue.isNull)
    }
  }

  /// Runs `sql` with `arguments` bound in order.
  public func execute(_ sql: String, _ arguments: [RowValue] = []) throws {
    try db.execute(sql: sql, arguments: StatementArguments(arguments.map(Self.databaseValue)))
  }

  /// Inserts one row into `table`, naming `columns`, through a statement that is prepared once per
  /// column list, so a value is never part of a statement's text.
  ///
  /// - Throws: GRDB's `DatabaseError` when a constraint refuses the row
  ///   (`BackupDatabase.isConstraintViolation(_:)`).
  public func insert(into table: String, columns: [String], values: [RowValue]) throws {
    precondition(columns.count == values.count, "One value for each column")
    let names = columns.map(BackupDatabase.quote).joined(separator: ",")
    let marks = columns.map { _ in "?" }.joined(separator: ",")
    let statement = try db.cachedStatement(
      sql: "INSERT INTO \(BackupDatabase.quote(table)) (\(names)) VALUES (\(marks))")
    try statement.execute(arguments: StatementArguments(values.map(Self.databaseValue)))
  }

  private static func archiveRow(_ row: Row) -> ArchiveRow {
    ArchiveRow(
      row.columnNames.enumerated().map { index, name in
        let stored: DatabaseValue = row[index]
        return ArchiveRow.Column(name, value(stored))
      })
  }

  private static func value(_ value: DatabaseValue) -> RowValue {
    switch value.storage {
    case .null: .null
    case .int64(let number): .integer(number)
    case .double(let number): .real(number)
    case .string(let text): .text(text)
    case .blob(let data): .blob(Array(data))
    }
  }

  private static func databaseValue(_ value: RowValue) -> DatabaseValue {
    switch value {
    case .null: .null
    case .integer(let number): number.databaseValue
    case .real(let number): number.databaseValue
    case .text(let text): text.databaseValue
    case .blob(let bytes): Data(bytes).databaseValue
    }
  }
}
