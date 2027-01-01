import CryptoKit
import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// `AppDatabaseSchema` leaves a database at its version: a new file gets the schema, a file at the
/// version is left alone, an older file goes through its migrations, and a file no migration leads
/// from, or that the passphrase does not open, is refused as it is. Every case runs through
/// `NyxDatabase.open(passphraseProvider:directory:)`, on encrypted files.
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

    /// A file with a version and no schema.
    static let versionOnly = Planted(
      name: "a file at the version before the app's, with no tables",
      version: AppDatabaseSchema.version - 1, sql: [])

    /// A file with a schema and no version.
    static let schemaOnly = Planted(
      name: "a file with tables and user_version 0", version: 0,
      sql: ["CREATE TABLE contacts (id TEXT NOT NULL PRIMARY KEY)"])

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

  @Test("a database of a newer version is refused for an update and left as it was")
  func newerVersionIsLeftAlone() throws {
    let directory = try TestDirectory()
    try plant(.newer, in: directory)
    let before = try contents(of: directory.databaseURL)

    #expect(throws: ChatsUnreadableError()) { try openDatabase(in: directory) }

    #expect(try contents(of: directory.databaseURL) == before)
    #expect(try storedVersion(in: directory) == Planted.newer.version)
  }

  @Test(
    "a database that is not newer and no migration leads from is refused as damaged, and left as it was",
    arguments: [Planted.migrator, .roomVersion, .versionOnly, .schemaOnly])
  func otherUnknownVersionIsLeftAlone(planted: Planted) throws {
    let directory = try TestDirectory()
    try plant(planted, in: directory)
    let before = try contents(of: directory.databaseURL)

    #expect(throws: ChatsDamagedError()) { try openDatabase(in: directory) }

    #expect(try contents(of: directory.databaseURL) == before)
    #expect(try storedVersion(in: directory) == planted.version)
  }

  @Test("every version since the first release has a migration to the next")
  func everyReleasedVersionHasAMigration() {
    let steps = AppDatabaseSchema.migrations.map { [$0.from, $0.to] }
    #expect(steps == (41..<AppDatabaseSchema.version).map { [$0, $0 + 1] })
  }

  @Test("an older database goes through each migration and keeps its rows")
  func olderVersionIsMigrated() async throws {
    let directory = try TestDirectory()
    let first = try openDatabase(in: directory)
    try await first.write { db in
      try insertConversation(db, id: "conversation-1")
      try insertMessage(db, id: "message-1", conversationId: "conversation-1")
      try db.execute(sql: "PRAGMA user_version = \(AppDatabaseSchema.version - 2)")
    }
    try first.close()
    let current = AppDatabaseSchema.version
    // The second rebuilds a table that messages refer to, as a changed column needs
    let migrations = [
      AppDatabaseSchema.Migration(from: current - 2, to: current - 1, rebuilds: []) { db in
        try db.execute(sql: "UPDATE conversations SET display_name = 'migrated'")
      },
      AppDatabaseSchema.Migration(
        from: current - 1, to: current, rebuilds: ["conversations", "messages"]
      ) { db in
        let sql = try #require(
          try String.fetchOne(
            db, sql: "SELECT sql FROM sqlite_master WHERE name = 'conversations'"))
        try db.execute(sql: sql.replacing("conversations", with: "rebuilt", maxReplacements: 1))
        try db.execute(sql: "INSERT INTO rebuilt SELECT * FROM conversations")
        try db.execute(sql: "DROP TABLE conversations")
        try db.execute(sql: "ALTER TABLE rebuilt RENAME TO conversations")
      },
    ]

    let database = try openDatabase(in: directory) {
      try AppDatabaseSchema.apply(to: $0, migrations: migrations)
    }
    defer { try? database.close() }

    #expect(try await database.read { db in try userVersion(db) } == current)
    #expect(try await database.read { db in try count(db, "messages") } == 1)
    let name = try await database.read { db in
      try String.fetchOne(db, sql: "SELECT display_name FROM conversations")
    }
    #expect(name == "migrated")
  }

  @Test("a migration that fails leaves the version it started from, and its rows")
  func failedMigrationRollsBack() async throws {
    let directory = try TestDirectory()
    let older = AppDatabaseSchema.version - 1
    let first = try openDatabase(in: directory)
    try await first.write { db in
      try insertConversation(db, id: "conversation-1")
      try db.execute(sql: "PRAGMA user_version = \(older)")
    }
    try first.close()
    let before = try contents(of: directory.databaseURL)

    #expect(throws: TestFailure("step")) {
      try openDatabase(in: directory) {
        try AppDatabaseSchema.apply(
          to: $0,
          migrations: [
            .init(from: older, to: older + 1, rebuilds: []) { db in
              try db.execute(sql: "DELETE FROM conversations")
              throw TestFailure("step")
            }
          ])
      }
    }

    #expect(try contents(of: directory.databaseURL) == before)
    #expect(try storedVersion(in: directory) == older)
  }

  @Test("a database the passphrase does not open is left alone, whatever version it is at")
  func wrongPassphraseKeepsFile() async throws {
    let directory = try TestDirectory()
    try plant(.newer, in: directory)
    let before = try contents(of: directory.databaseURL)
    #expect(before.contains { $0.contains("call-1") })

    #expect(throws: ChatsDamagedError()) {
      try openDatabase(in: directory, passphrase: otherPassphrase)
    }

    #expect(try contents(of: directory.databaseURL) == before)
  }

  /// `group_calls` as 1.0.2 shipped it, the only table changed since.
  private static let shippedGroupCalls = """
    CREATE TABLE IF NOT EXISTS `group_calls` (`call_id` TEXT NOT NULL, `group_id` TEXT NOT NULL, \
    `starter_did` TEXT NOT NULL, `secret` TEXT, `video` INTEGER NOT NULL, `started_at` INTEGER NOT \
    NULL, `ended_at` INTEGER, `own` INTEGER NOT NULL, PRIMARY KEY(`call_id`), FOREIGN \
    KEY(`group_id`) REFERENCES `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """

  @Test("a 1.0.2 database keeps its group calls, and none of them reads as missed")
  func shippedDatabaseLearnsTheJoin() async throws {
    let directory = try TestDirectory()
    try plantShipped(in: directory)

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    #expect(try await database.read { db in try userVersion(db) } == AppDatabaseSchema.version)
    let rows = try await database.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM group_calls ORDER BY started_at")
        .map { row -> String in
          [
            row["call_id"] as String, String(row["video"] as Int),
            String(row["ended_at"] as Int64? ?? 0), String(row["own"] as Int),
            (row["joined_at"] as Int64?).map(String.init) ?? "NULL",
          ].joined(separator: " ")
        }
    }
    let notKept = String(GroupCall.joinNotKept)
    #expect(
      rows == [
        "ours 0 3000 1 \(notKept)", "theirs 1 5000 0 \(notKept)", "on 0 0 0 \(notKept)",
      ])
  }

  @Test("a 1.0.2 database keeps its chats and learns contact pictures, which go with their chat")
  func shippedDatabaseLearnsContactPictures() async throws {
    let directory = try TestDirectory()
    try plantShipped(in: directory)
    try withFile(of: directory) { queue in
      try queue.write { db in
        try insertConversation(db, id: "conversation-1")
        try insertMessage(db, id: "message-1", conversationId: "conversation-1")
      }
    }

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    #expect(try await database.read { db in try userVersion(db) } == AppDatabaseSchema.version)
    #expect(try await database.read { db in try count(db, "messages") } == 1)
    let store = ConversationStore(database: database)
    let jpeg = Data([0xFF, 0xD8, 0xFF, 1])
    try await store.setContactPicture(conversationId: "conversation-1", jpeg: jpeg, now: 100)
    #expect(try await store.contactPictureJpeg(conversationId: "conversation-1") == jpeg)

    try await database.write { db in
      try db.execute(sql: "DELETE FROM conversations WHERE id = 'conversation-1'")
    }
    #expect(try await database.read { db in try count(db, "contact_pictures") } == 0)
  }

  @Test("a leave queued before the upgrade is still owed, and names nobody")
  func shippedLeaveNamesNobody() async throws {
    let directory = try TestDirectory()
    try plantShipped(in: directory)

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    let store = GroupLeaveOutboxStore(database: database)
    let before = GroupLeaveOutboxRecord(
      groupId: "g2", recipientDid: "did:a", ourGroupDid: "did:me", queuedAt: 1000, erase: true)
    #expect(try await store.getQueued(groupId: "g2") == [before])

    let named = GroupLeaveOutboxRecord(
      groupId: "g2", recipientDid: "did:b", ourGroupDid: "did:me", queuedAt: 2000,
      successorDid: "did:b")
    try await store.enqueue([named])
    #expect(try await store.getQueued(groupId: "g2") == [before, named])
  }

  @Test("a 1.0.2 database learns the closings of linked devices, and holds none")
  func shippedDatabaseLearnsClosings() async throws {
    let directory = try TestDirectory()
    try plantShipped(in: directory)

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    let store = ClosingStore(database: database)
    #expect(try await database.read { db in try count(db, "device_closings") } == 0)
    let closing = DeviceClosingRecord(
      did: "did:a", ownDeviceId: "d1", via: "did:me", sig: Data([1]), account: false, link: false)
    try await store.putReported(closing)
    #expect(try await store.closings(ownDeviceId: "d1") == [closing])
  }

  @Test("a list queued before the upgrade stays queued and tells of no removal")
  func shippedQueuedListTellsOfNoRemoval() async throws {
    let directory = try TestDirectory()
    try plantShipped(
      in: directory,
      adding: [
        """
        INSERT INTO message_control_outbox (kind, conversation_id, target_sender_did, \
        target_wire_id, recipient_did, queued_at) VALUES ('DEVICES', 'g1', '', '', 'did:a', 5)
        """
      ])

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    let rows = try await MessageControlOutboxStore(database: database).getAll()
    #expect(rows.map(\.recipientDid) == ["did:a"])
    #expect(rows.map(\.removal) == [RemovalTelling.none])
  }

  /// A file as 1.0.2 left it, with a group, three calls of it and a leave still owed.
  private func plantShipped(in directory: TestDirectory, adding: [String] = []) throws {
    let shipped = [
      AppDatabaseSchema.statements, AppDatabaseSchema.callStatements,
      AppDatabaseSchema.payStatements, AppDatabaseSchema.mailboxStatements,
      AppDatabaseSchema.deviceStatements, AppDatabaseSchema.diagStatements,
    ].flatMap { $0 }
      .filter { !$0.hasPrefix("CREATE TABLE IF NOT EXISTS `contact_pictures`") }
      .filter { !$0.hasPrefix("CREATE TABLE IF NOT EXISTS `device_closings`") }
      .map {
        $0.hasPrefix("CREATE TABLE IF NOT EXISTS `group_calls`") ? Self.shippedGroupCalls : $0
      }
      .map { $0.replacing(" `successor_did` TEXT,", with: "") }
      .map { $0.replacing(" `removal` INTEGER NOT NULL DEFAULT 0,", with: "") }
    // Byte for byte what a build at 41 ran
    let digest = SHA256.hash(data: Data(shipped.joined(separator: "\n").utf8))
      .map { String(format: "%02x", $0) }.joined()
    #expect(digest == SchemaParityTests.statementDigests[41])

    try plant(
      Planted(
        name: "a 1.0.2 file", version: 41,
        sql: shipped + [
          """
          INSERT INTO conversations (id, display_name, participants, unread_count, is_pinned, \
          timestamp, type, status) VALUES ('g1', 'g1', '[]', 0, 0, 1000, 'GROUP', 'ACTIVE')
          """,
          """
          INSERT INTO group_calls VALUES \
          ('ours', 'g1', 'did:me', NULL, 0, 2000, 3000, 1), \
          ('theirs', 'g1', 'did:a', NULL, 1, 4000, 5000, 0), \
          ('on', 'g1', 'did:a', 'secret', 0, 6000, NULL, 0)
          """,
          """
          INSERT INTO group_leave_outbox (group_id, recipient_did, our_group_did, queued_at, erase) \
          VALUES ('g2', 'did:a', 'did:me', 1000, 1)
          """,
        ] + adding), in: directory)
  }

  @Test(
    "a 1.0.2 database with a damaged page still opens, and the rest reads",
    arguments: ["messages", "group_calls"])
  func shippedDatabaseWithADamagedPageOpens(table: String) async throws {
    let directory = try TestDirectory()
    try plantShipped(in: directory)
    let page = try withFile(of: directory) { queue in
      try queue.write { db in
        for i in 0..<40 { try insertMessage(db, id: "message-\(i)", conversationId: "g1") }
        return try #require(
          try Int.fetchOne(
            db, sql: "SELECT rootpage FROM sqlite_master WHERE name = ?", arguments: [table]))
      }
    }
    let file = try FileHandle(forWritingTo: directory.databaseURL)
    try file.seek(toOffset: UInt64((page - 1) * 4_096 + 2_000))
    try file.write(contentsOf: Data(repeating: 0xA5, count: 64))
    try file.close()

    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    #expect(try await database.read { db in try userVersion(db) } == AppDatabaseSchema.version)
    #expect(try await database.read { db in try count(db, "conversations") } == 1)
    // The page that was overwritten is the table's
    await #expect(throws: ChatsDamagedError()) {
      try await database.read { db in
        try Row.fetchAll(db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier)").count
      }
    }
  }

  @Test("a step that leaves a table it names referring to nothing is rolled back")
  func rebuiltTablesAreChecked() async throws {
    let directory = try TestDirectory()
    let older = AppDatabaseSchema.version - 1
    let first = try openDatabase(in: directory)
    try await first.write { db in
      try insertConversation(db, id: "conversation-1")
      try insertMessage(db, id: "message-1", conversationId: "conversation-1")
      try db.execute(sql: "PRAGMA user_version = \(older)")
    }
    try first.close()

    #expect(throws: DatabaseError.self) {
      try openDatabase(in: directory) {
        try AppDatabaseSchema.apply(
          to: $0,
          migrations: [
            .init(from: older, to: older + 1, rebuilds: ["messages"]) { db in
              try db.execute(sql: "DELETE FROM conversations")
            }
          ])
      }
    }

    #expect(try storedVersion(in: directory) == older)
  }

  /// The indices of `table` that Room's schema declares, which a connection reads through its own
  /// view of the schema; SQLite's automatic key index is not one of them.
  private func roomIndexCount(_ db: Database, on table: String) throws -> Int {
    try db.indexes(on: table).filter { $0.name.hasPrefix("index_") }.count
  }

  private func storedVersion(in directory: TestDirectory) throws -> Int {
    try withFile(of: directory) { queue in try queue.read(userVersion) }
  }

  /// Writes `planted` into the database file of `directory`, keyed as the app keys it.
  private func plant(_ planted: Planted, in directory: TestDirectory) throws {
    try FileManager.default.createDirectory(at: directory.url, withIntermediateDirectories: true)
    try withFile(of: directory) { queue in
      try queue.writeWithoutTransaction { db in
        for statement in planted.sql { try db.execute(sql: statement) }
        try db.execute(sql: "PRAGMA user_version = \(planted.version)")
      }
    }
  }

  /// The database file of `directory`, past `AppDatabaseSchema`.
  private func withFile<T>(of directory: TestDirectory, _ body: (DatabaseQueue) throws -> T) throws
    -> T
  {
    let holder = DatabasePassphrase(taking: SecretBytes(copying: testPassphrase))
    defer { holder.wipe() }
    let queue = try DatabaseQueue(
      path: directory.databaseURL.path(percentEncoded: false),
      configuration: NyxDatabase.configuration(holder))
    defer { try? queue.close() }
    return try body(queue)
  }
}
