import NyxArchiveFormat
import NyxDomain
import NyxPersistence

/// Finds what still reads in a table with damaged pages: nyx-android's `DamagedRows`. SQLCipher
/// gives a connection up over one such page, so every attempt is a read of its own, and none of
/// this runs inside the export's.
struct DamagedRows {
  private static let pageRows = 256
  /// How many damaged places a table may have before the backup gives up on it.
  private static let maxSpots = 256
  private static let closeBy: Int64 = 1024
  private static let rowidColumn = "nyx_rowid"

  let database: BackupDatabase
  let cancel: CancelFlag

  /// The rowids of `table` whose rows read, in order, or nil when the whole table reads.
  func readable(_ table: String) async throws -> [Int64]? {
    var rowids: [Int64] = []
    var from: Int64 = 0
    var limit = Self.pageRows
    var spots = 0
    var indexed: [Int64]??
    while true {
      let page = try await read(table, from: from, limit: limit)
      if let page {
        guard let last = page.last else { break }
        rowids += page
        guard last < .max else { break }
        from = last + 1
      } else if limit > 1 {
        limit /= 2
      } else {
        spots += 1
        if spots > Self.maxSpots {
          throw ExportScopeError("A table is damaged in too many places")
        }
        if indexed == nil { indexed = .some(try await rowidsByIndex(table)) }
        guard let next = try await readableAfter(table, from, index: indexed ?? nil) else { break }
        from = next
        limit = Self.pageRows
      }
    }
    return spots == 0 ? nil : rowids
  }

  /// The first rowid past `from`, which does not read, from which rows read again; nil when
  /// nothing past it does. The index of the primary key names every row there is from pages of its
  /// own, so each is tried in turn and none between two damaged places is passed over: one read
  /// for each damaged row. Every table that may be lost has a text primary key, so the index is
  /// there.
  private func readableAfter(_ table: String, _ from: Int64, index: [Int64]?) async throws
    -> Int64?
  {
    guard let index else { return try await probeAfter(table, from) }
    for rowid in index where rowid > from {
      if try await read(table, from: rowid, limit: 1) != nil { return rowid }
    }
    return nil
  }

  /// Every rowid of `table` in order, as the index of its primary key has them; nil when that index
  /// is damaged too.
  private func rowidsByIndex(_ table: String) async throws -> [Int64]? {
    try await rowids(
      "SELECT rowid AS \(Self.rowidColumn) FROM \(table) INDEXED BY sqlite_autoindex_\(table)_1"
    )?.sorted()
  }

  /// `readableAfter` without the index: every rowid close by, then doubling jumps. A readable
  /// stretch further on, shorter than the jump that passes over it, is lost with what is around it.
  private func probeAfter(_ table: String, _ from: Int64) async throws -> Int64? {
    guard from <= Int64.max - Self.closeBy else { return nil }
    for rowid in (from + 1)...(from + Self.closeBy) {
      if try await read(table, from: rowid, limit: 1) != nil { return rowid }
    }
    var failing = from + Self.closeBy
    var step = Self.closeBy
    var reading: Int64
    while true {
      let (next, overflow) = failing.addingReportingOverflow(step)
      if overflow { return nil }
      reading = next
      if try await read(table, from: reading, limit: 1) != nil { break }
      failing = reading
      if step > Int64.max / 2 { return nil }
      step *= 2
    }
    while reading - failing > 1 {
      let middle = failing + (reading - failing) / 2
      if try await read(table, from: middle, limit: 1) == nil {
        failing = middle
      } else {
        reading = middle
      }
    }
    return reading
  }

  /// Up to `limit` rowids from `from` on, with every column of each row read; nil when that meets
  /// damage.
  private func read(_ table: String, from: Int64, limit: Int) async throws -> [Int64]? {
    try await rowids(
      "SELECT rowid AS \(Self.rowidColumn), * FROM \(table) NOT INDEXED "
        + "WHERE rowid >= \(from) ORDER BY rowid LIMIT \(limit)")
  }

  /// The rowids `sql` gives, in a read of its own; nil when it meets damage. Asked twice: another
  /// read of the app that met damage can leave its connection to this one before it is replaced.
  private func rowids(_ sql: String) async throws -> [Int64]? {
    for _ in 0..<2 {
      try cancel.check()
      do {
        return try await database.readSnapshot { session in
          var found: [Int64] = []
          try session.forEachRow(sql) { row in
            if case .integer(let rowid)? = row[Self.rowidColumn] { found.append(rowid) }
          }
          return found
        }
      } catch is ChatsDamagedError {
        continue
      }
    }
    return nil
  }
}
