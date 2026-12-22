package androidx.room

import android.database.Cursor
import androidx.sqlite.db.SimpleSQLiteQuery

/**
 * Stands in for Room's `RoomDatabase` when BackupFixtures.kt compiles `ExportScope.kt`, which
 * takes one in `ExportScope.load`. The fixtures never call `load`; they build a scope with
 * `ExportScope.ofDids`.
 */
abstract class RoomDatabase {
    abstract fun query(query: SimpleSQLiteQuery): Cursor
}
