import Foundation
import GRDB
import NyxFoundation
import Testing

@testable import NyxPersistence

/// `AppDatabaseSchema` leaves a database at its version: a new file gets the schema, a file at the
/// version is left alone, a file written under any other version is erased and gets the schema,
/// and a file the passphrase does not open is neither opened nor erased. Every case but one runs
/// through `NyxDatabase.open(passphraseProvider:directory:)`, on encrypted files; the one that
/// makes the read of the version throw calls `AppDatabaseSchema.apply(to:reading:)` on a queue of
/// its own. nyx-android keeps no migrations either (docs/parity.md, Persistence), so no test here
/// has an Android counterpart.
@Suite(.timeLimit(.minutes(1)))
struct AppDatabaseSchemaTests {
  /// A file a build with a schema of its own left: the SQL it ran and the version it stored.
  struct Planted: CustomTestStringConvertible, Sendable {
    let name: String
    let version: Int
    let sql: [String]

    var testDescription: String { name }

    /// What an iOS build with GRDB's migrator left: its record of the migrations, and tables of
    /// the old schema 14, in a file whose `user_version` was never set.
    static let migrator = Planted(
      name: "an earlier iOS file at user_version 0", version: 0,
      sql: [
        "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)",
        "INSERT INTO grdb_migrations (identifier) VALUES ('android14')",
        "CREATE TABLE conversations (id TEXT NOT NULL PRIMARY KEY, display_name TEXT)",
        "INSERT INTO conversations (id, display_name) VALUES ('conversation-1', 'Ana')",
      ])

    /// A file of a newer build, whose schema this build has never heard of.
    static let newer = Planted(
      name: "a file at the version after the app's", version: AppDatabaseSchema.version + 1,
      sql: [
        "CREATE TABLE calls (id TEXT NOT NULL PRIMARY KEY)",
        "INSERT INTO calls (id) VALUES ('call-1')",
      ])

    /// A file at Room's version, which is not iOS's.
    static let roomVersion = Planted(
      name: "a file at Room's version", version: AppDatabaseSchema.androidVersion,
      sql: [
        "CREATE TABLE conversations (id TEXT NOT NULL PRIMARY KEY, display_name TEXT)",
        "INSERT INTO conversations (id, display_name) VALUES ('conversation-1', 'Ana')",
      ])

    /// A file with a version and no schema, as an erase that was cut short before the schema was
    /// created leaves it.
    static let versionOnly = Planted(
      name: "a file at the version before the app's, with no tables",
      version: AppDatabaseSchema.version - 1, sql: [])

    /// A file with a schema and no version.
    static let schemaOnly = Planted(
      name: "a file with tables and user_version 0", version: 0,
      sql: ["CREATE TABLE contacts (id TEXT NOT NULL PRIMARY KEY)"])

    static let all = [migrator, newer, roomVersion, versionOnly, schemaOnly]
  }

  @Test("a new database is at the app's version, with the schema's tables")
  func newDatabase() async throws {
    let directory = try TestDirectory()

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    #expect(try await database.read { db in try userVersion(db) } == AppDatabaseSchema.version)
    let tables = try await database.read { db in try tableNames(db) }
    #expect(tables.contains("messages") && tables.contains("link_preview_thumbs"))
    #expect(!tables.contains("grdb_migrations"))
    // A reader sees the indices and foreign keys the writer created
    #expect(try await database.read { db in try roomIndexCount(db, on: "messages") } == 8)
    #expect(try await database.read { db in try db.foreignKeys(on: "messages").count } == 1)
  }

  @Test("a database at the app's version opens as it is")
  func sameVersionKeepsData() async throws {
    let directory = try TestDirectory()
    let first = try openDatabase(in: directory)
    try await first.write { db in try insertConversation(db, id: "conversation-1") }
    try first.close()
    let before = try contents(of: directory.databaseURL)

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    #expect(try await database.read { db in try count(db, "conversations") } == 1)
    #expect(try await database.read { db in try userVersion(db) } == AppDatabaseSchema.version)
    try database.close()
    #expect(try contents(of: directory.databaseURL) == before)
  }

  @Test(
    "a database written under another version is erased and created again",
    arguments: Planted.all)
  func otherVersionIsRecreated(planted: Planted) async throws {
    let directory = try TestDirectory()
    try plant(planted, in: directory)
    let fresh = try TestDirectory()
    try openDatabase(in: fresh).close()

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    #expect(try await database.read { db in try userVersion(db) } == AppDatabaseSchema.version)
    #expect(try await database.read { db in try count(db, "conversations") } == 0)
    #expect(try await database.read { db in try roomIndexCount(db, on: "messages") } == 8)
    try database.close()
    // Nothing of the old file is left: its objects and rows are those of a new database
    #expect(try contents(of: directory.databaseURL) == contents(of: fresh.databaseURL))
  }

  @Test("a database the passphrase does not open is not erased, whatever version it is at")
  func wrongPassphraseKeepsFile() async throws {
    let directory = try TestDirectory()
    try plant(.newer, in: directory)
    let before = try contents(of: directory.databaseURL)
    #expect(before.contains { $0.contains("call-1") })

    let error = #expect(throws: DatabaseError.self) {
      try openDatabase(in: directory, passphrase: otherPassphrase)
    }

    #expect(error?.resultCode == .SQLITE_NOTADB)
    #expect(try contents(of: directory.databaseURL) == before)
  }

  @Test("a database whose version cannot be read is not erased")
  func unreadableVersionKeepsFile() throws {
    let directory = try TestDirectory()
    try plant(.newer, in: directory)
    let before = try contents(of: directory.databaseURL)
    #expect(before.contains { $0.contains("call-1") })
    let holder = DatabasePassphrase(taking: SecretBytes(copying: testPassphrase))
    defer { holder.wipe() }
    let queue = try DatabaseQueue(
      path: directory.databaseURL.path(percentEncoded: false),
      configuration: NyxDatabase.configuration(holder))
    defer { try? queue.close() }

    // The file opens with its key; the read inside `apply` is what fails
    let error = #expect(throws: DatabaseError.self) {
      try AppDatabaseSchema.apply(to: queue) { _ in
        throw DatabaseError(resultCode: .SQLITE_IOERR, message: "disk I/O error")
      }
    }

    #expect(error?.resultCode == .SQLITE_IOERR)
    #expect(try contents(of: directory.databaseURL) == before)
    #expect(try queue.read { db in try userVersion(db) } == Planted.newer.version)
  }

  /// The indices of `table` that Room's schema declares, which a connection reads through its own
  /// view of the schema; SQLite's automatic key index is not one of them.
  private func roomIndexCount(_ db: Database, on table: String) throws -> Int {
    try db.indexes(on: table).filter { $0.name.hasPrefix("index_") }.count
  }

  /// Writes `planted` into the database file of `directory`, keyed as the app keys it.
  private func plant(_ planted: Planted, in directory: TestDirectory) throws {
    try FileManager.default.createDirectory(at: directory.url, withIntermediateDirectories: true)
    let holder = DatabasePassphrase(taking: SecretBytes(copying: testPassphrase))
    defer { holder.wipe() }
    let queue = try DatabaseQueue(
      path: directory.databaseURL.path(percentEncoded: false),
      configuration: NyxDatabase.configuration(holder))
    defer { try? queue.close() }
    try queue.writeWithoutTransaction { db in
      for statement in planted.sql { try db.execute(sql: statement) }
      try db.execute(sql: "PRAGMA user_version = \(planted.version)")
    }
  }
}
