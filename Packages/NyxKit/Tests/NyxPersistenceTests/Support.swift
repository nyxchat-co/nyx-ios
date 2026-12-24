import Foundation
import GRDB
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The root of the nyx-ios repository, for the sources the tests read through `#filePath`, like
/// `Fixtures`.
let repositoryRoot = URL(filePath: #filePath)
  .deletingLastPathComponent()  // Tests/NyxPersistenceTests
  .deletingLastPathComponent()  // Tests
  .deletingLastPathComponent()  // Packages/NyxKit
  .deletingLastPathComponent()  // Packages
  .deletingLastPathComponent()  // the repository

/// A 32-byte passphrase, the size of the SQLCipher passphrase the vault holds.
let testPassphrase: [UInt8] = (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }

/// Another 32-byte passphrase.
let otherPassphrase: [UInt8] = (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 53 &+ 7) }

/// A directory of its own for one test's database, removed when the value is released.
final class TestDirectory: Sendable {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appending(path: "NyxPersistenceTests", directoryHint: .isDirectory)
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
  }

  /// The database file in the directory.
  var databaseURL: URL { url.appending(path: NyxDatabase.fileName, directoryHint: .notDirectory) }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }
}

/// Opens the database in `directory` with `passphrase`.
func openDatabase(
  in directory: TestDirectory,
  passphrase: [UInt8] = testPassphrase,
  applySchema: @escaping @Sendable (DatabasePool) throws -> Void = {
    try AppDatabaseSchema.apply(to: $0)
  }
) throws -> NyxDatabase {
  try NyxDatabase.open(
    passphraseProvider: FakeDatabasePassphraseProvider(passphrase: passphrase),
    directory: directory.url, applySchema: applySchema)
}

/// A conversation row, every `NOT NULL` column set.
func insertConversation(_ db: Database, id: String, name: String = "Ana") throws {
  try db.execute(
    sql: """
      INSERT INTO conversations (id, display_name, participants, unread_count, is_pinned, \
      timestamp, type, status) VALUES (?, ?, '[]', 0, 0, 1700000000000, 'DIRECT', \
      'ACTIVE')
      """,
    arguments: [id, name])
}

/// A message row in `conversationId`.
func insertMessage(_ db: Database, id: String, conversationId: String, content: String = "hello")
  throws
{
  try db.execute(
    sql: """
      INSERT INTO messages (id, wire_id, conversation_id, sender_id, wire_sender_id, content, \
      timestamp, status, type) \
      VALUES (?, ?, ?, 'did:key:zAna', 'did:key:zAna', ?, 1700000000000, 'DELIVERED', 'TEXT')
      """,
    arguments: [id, id, conversationId, content])
}

/// What the database file at `url` holds, read with `passphrase` past `AppDatabaseSchema`: each
/// schema object's SQL, then every row of each table, to compare a file before and after an open.
func contents(of url: URL, passphrase: [UInt8] = testPassphrase) throws -> [String] {
  let holder = DatabasePassphrase(taking: SecretBytes(copying: passphrase))
  defer { holder.wipe() }
  let queue = try DatabaseQueue(
    path: url.path(percentEncoded: false), configuration: NyxDatabase.configuration(holder))
  defer { try? queue.close() }
  return try queue.read { db in
    var lines = try Row.fetchAll(
      db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name"
    ).map(\.description)
    for table in try tableNames(db) {
      lines += try Row.fetchAll(
        db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier) ORDER BY rowid"
      ).map { "\(table): \($0)" }
    }
    return lines
  }
}

/// The number of rows of `table`.
func count(_ db: Database, _ table: String) throws -> Int {
  try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1
}

/// The schema version in `PRAGMA user_version`.
func userVersion(_ db: Database) throws -> Int {
  try Int.fetchOne(db, sql: "PRAGMA user_version") ?? -1
}

/// The names of the tables in `sqlite_master`, sorted.
func tableNames(_ db: Database) throws -> [String] {
  try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
}

/// The row count of `conversations`, read by `reads` reads of `database` that each wait until all
/// have started, so they hold `reads` reader connections at once.
func overlappingReads(_ reads: Int, of database: NyxDatabase) async throws -> [Int] {
  let rendezvous = Rendezvous(count: reads)
  return try await withThrowingTaskGroup(of: Int.self) { group in
    for _ in 0..<reads {
      group.addTask {
        try await database.read { db in
          try rendezvous.arriveAndWait()
          return try count(db, "conversations")
        }
      }
    }
    return try await group.reduce(into: []) { $0.append($1) }
  }
}

/// Waits until `count` callers have arrived, each on a thread of its own, or throws after
/// `timeout` seconds: for reads that must overlap.
final class Rendezvous: @unchecked Sendable {
  struct TimedOut: Error {}

  private let condition = NSCondition()
  private let expected: Int
  private var arrived = 0

  init(count: Int) {
    expected = count
  }

  func arriveAndWait(timeout: TimeInterval = 10) throws {
    condition.lock()
    defer { condition.unlock() }
    arrived += 1
    condition.broadcast()
    let deadline = Date(timeIntervalSinceNow: timeout)
    while arrived < expected {
      guard condition.wait(until: deadline) else { throw TimedOut() }
    }
  }
}
