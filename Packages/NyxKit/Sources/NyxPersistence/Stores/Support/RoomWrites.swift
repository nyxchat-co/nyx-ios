import GRDB

// The writes Room generates for a DAO's `@Insert`, `@Upsert` and `@Update` methods, on GRDB
// records, with Room's conflict strategies:
//
// - `@Insert(onConflict = REPLACE)`: `insert(_:onConflict: .replace)`, `INSERT OR REPLACE`. A row
//   it replaces is deleted first, so the foreign keys' `ON DELETE CASCADE` takes that row's
//   children with it, on both platforms.
// - `@Insert(onConflict = IGNORE)`: `insertOrIgnore(_:)` below, or `insert(_:onConflict: .ignore)`
//   where the DAO method returns nothing.
// - `@Insert(onConflict = ABORT)`: `insert(_:)`, which throws the constraint's `DatabaseError`.
// - `@Upsert`: `upsertRow(_:)` below.
// - `@Update`: `updateRow(_:)` below.
// - `@Delete`: `delete(_:)`, by primary key.
//
// A DAO method that takes a list runs in one transaction, as every `NyxDatabase.write` does: when
// one row fails, none of the list is written.

extension PersistableRecord {
  /// Room's `@Insert(onConflict = OnConflictStrategy.IGNORE)` of a method that returns the row id:
  /// `INSERT OR IGNORE`, then the new row's id, or -1 when a constraint left the row out, which is
  /// what `SQLiteStatement.executeInsert` answers on Android.
  func insertOrIgnore(_ db: Database) throws -> Int64 {
    try insert(db, onConflict: .ignore)
    return db.changesCount > 0 ? db.lastInsertedRowID : -1
  }

  /// Room's `@Upsert`: an `INSERT` that becomes an `UPDATE` of every column by primary key when a
  /// uniqueness constraint (the primary key or a unique index) refuses the row. Any other failure,
  /// a foreign key or a `NOT NULL`, is thrown. Unlike `INSERT OR REPLACE`, the row in place is
  /// never deleted, so nothing cascades from it.
  func upsertRow(_ db: Database) throws {
    do {
      try insert(db)
    } catch let error as DatabaseError
      where error.extendedResultCode == .SQLITE_CONSTRAINT_PRIMARYKEY
      || error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE
    {
      try updateRow(db)
    }
  }

  /// Room's `@Update`: an `UPDATE` of every column by primary key. Returns how many rows changed:
  /// 0 when no row has the key, where GRDB's `update(_:)` throws.
  @discardableResult
  func updateRow(_ db: Database) throws -> Int {
    do {
      try update(db)
      return db.changesCount
    } catch RecordError.recordNotFound {
      return 0
    }
  }
}
