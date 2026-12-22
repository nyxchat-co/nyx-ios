package androidx.sqlite.db

/** Stands in for `SimpleSQLiteQuery`, which `ExportScope.load` builds; see `RoomDatabase.kt`. */
class SimpleSQLiteQuery(val sql: String)
