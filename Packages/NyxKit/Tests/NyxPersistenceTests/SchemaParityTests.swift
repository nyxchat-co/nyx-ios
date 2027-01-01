import CryptoKit
import Foundation
import GRDB
import NyxFixtures
import Testing

@testable import NyxPersistence

/// The app's schema against nyx-android's Room export of `AppDatabase` at version 38
/// (`room_38.json`, a byte-for-byte copy: the oracle is Android's own file, not the iOS statements):
/// each table, column, primary key, index and foreign key Room declares, read back from what SQLite
/// reports of a new database (`sqlite_master`, `PRAGMA table_info`, `index_list`, `index_xinfo`,
/// `foreign_key_list`), and nothing else. nyx-android keeps no migrations, so there is none to
/// test beside it (docs/parity.md, Persistence).
@Suite(.timeLimit(.minutes(1)))
struct SchemaParityTests {
  /// The tables a new database has beside Room's: the one SQLite keeps for `AUTOINCREMENT` keys
  /// (Room's database has it too), and the two tables that hold what Room keeps as a column
  /// (`columnsOnlyInRoom`). Room's own `room_master_table` is not created.
  static let tablesBesideRoom: Set<String> = [
    "sqlite_sequence", "group_member_moves", "group_leave_delay",
    // The ring tokens of linked devices, which Android keeps in navia's store
    "ring_tokens", "ring_given",
  ]

  /// The tables iOS creates in a shape of its own, which no check below compares with Room's:
  /// `call_seen` holds the call id and `seen_at` here, `call_hash` and `expires_at` in Room,
  /// `mailboxes` has three columns of its own and a blob for the key (`mailboxColumnsOfOurOwn`), and
  /// the wallet's tokens and marks have their own columns and types on each platform. `pay_codes`
  /// is Room's. `group_calls`, `diag_event` and the device tables that stay on the device are each
  /// platform's own too; the three a backup carries differ only in a default or a NOT NULL
  /// (`carriedDeviceTables`).
  static let tablesShapedApart: Set<String> = Set([
    "call_seen", "mailboxes", "pay_tokens", "pay_pending_issue", "pay_funded", "group_calls",
    "diag_event", "pending_unlinks", "spares_in", "spares_out", "sync_outbox", "sync_revs",
  ]).union(carriedDeviceTables)

  /// The device tables a backup carries, whose columns have Room's names.
  static let carriedDeviceTables: Set<String> = ["device_lists", "devices", "own_devices"]

  /// The columns `mailboxes` has beside Room's: the renewal time the marks on a mailbox's socket
  /// are drawn for, the paced close of a closed mailbox and the first sighting of an orphan. A
  /// backup does not write them (`AndroidShape`).
  static let mailboxColumnsOfOurOwn: Set<String> = ["renew_due_at", "close_at", "orphan_seen_at"]

  /// The tables Room has and iOS does not: the pay marks Android parks while it waits for a funded
  /// token.
  static let tablesOnlyInRoom: Set<String> = ["pay_parked"]

  /// The columns Room has on a table iOS creates, which iOS keeps in a table of its own instead
  /// (`group_member_moves`, `group_leave_delay`), by column and the SQL Room declares it with.
  static let columnsOnlyInRoom: [String: [String: String]] = [
    "group_members": ["moved_to": "`moved_to` TEXT"],
    "group_leave_outbox": ["not_before": "`not_before` INTEGER NOT NULL DEFAULT 0"],
  ]

  /// The wallet's index, which Room has not.
  static let indexesBesideRoom: Set<String> = [
    "index_pay_tokens_epoch_state", "index_devices_root_did", "index_sync_outbox_device_id",
  ]

  /// The entities iOS creates as Room declares them.
  private var compared: [RoomSchema.Entity] {
    schema.entities.filter {
      !Self.tablesShapedApart.contains($0.tableName)
        && !Self.tablesOnlyInRoom.contains($0.tableName)
    }
  }

  /// `entity`'s `createSql` without the columns iOS keeps elsewhere.
  private func createSql(of entity: RoomSchema.Entity) -> String {
    (Self.columnsOnlyInRoom[entity.tableName] ?? [:]).values.reduce(entity.createSql) {
      $0.replacing(", \($1)", with: "")
    }
  }

  /// Room's export, as the fixture pins it.
  private let schema: RoomSchema

  init() throws {
    schema = try RoomSchema(data: Fixtures.data("room_38.json"))
  }

  @Test("room_38.json is the fixture PROVENANCE.md pins, at the version the statements mirror")
  func fixtureIsPinned() throws {
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)
    let row = try #require(
      provenance.split(separator: "\n").first { $0.hasPrefix("| `room_38.json` |") })
    let pinned = try #require(row.split(separator: "`").dropLast().last)
    let digest = SHA256.hash(data: try Fixtures.data("room_38.json"))
      .map { String(format: "%02x", $0) }.joined()

    #expect(digest == String(pinned))
    #expect(schema.version == AppDatabaseSchema.androidVersion)
    #expect(schema.entities.count == 53)
  }

  /// The sha256 of `AppDatabaseSchema.statements`, joined by a line feed, at each schema version
  /// a build has used. The statements are what creates a file's tables, and a file at a version is
  /// never created again, so a change to them needs a new version: it fails here until the version
  /// is raised and the new statements' digest is added under it.
  static let statementDigests: [Int: String] = [
    1: "d03acc632f53af1a586baed63992c5ba750ad431475065c9b0e5fcd4553dec7a",
    2: "36ac1fba946840201437accb182ee34d709eb9cf4f440d4a7024a6918dc57811",
    3: "b4c2cdd903a811f5fa7e90989e8c37899ca9e9feac02d42abcf23b90262665f6",
    4: "1fa7ad11f4c61f411b63ca515e792993d47858a315db85a82560daee2940f21f",
    5: "740d3197a7495bd9b31bd5561a025b162914a4bbb700b762e9acb0c318701488",
    6: "a229d8cd94c87098df13ceea7818985f0f05b0c5f3d653d73eb96c62f1f64295",
    7: "42962d74ad7c7b576940b6eadc5722d872ea6f279326b0063a516a2a17aa820f",
    8: "f10e0a94444cd3496f93c04a1644c93f4c9a678b76a1eefae06bf83441a80a4a",
    9: "4484b3b3790d7c065bd80d8b20c2df5c310f5c615c5dbffb3b83b5961a3dc0d1",
    10: "5d755f8c72a23b34485bc62ecf0b6a429994916c401935d84cea734204677a9f",
    11: "3c4dfd0d080805f1feab5d8fddee8ff7447b5261165ba1da105810200dac5c54",
    12: "72f05bb8efc138658b3a94839b786cbe7997c103791f0f7b24ef5ff56f04e7f5",
    13: "76fa3f90b4c3dd3446420e61725313eb8e9e9f79ff2d810e0897ceabc23de2ac",
    14: "760ae2a7d3862acb1c241bf0f6048918b4b61f9db405af899b6bf5776f2ba17a",
    15: "1db56a4c2c042e8415d9d6bcb97279ecc39e9364a91699e8403a2368be1888ec",
    16: "567a8d236a52c125d89b489c01ff632ad4d1d21dd5a04c9c7af65659050202f6",
    17: "0afbfd4fb81dfc956782b6d98f05b900c8fa2d904cf0df5333883301afed24d7",
    18: "af49b144a6fd49691e5dc72b340b728ca5ba089f020ad52e22aa8d03817ef62e",
    19: "b6a40c9153a07469a94977b043ad65f10f155179963d98200ef7015048466e34",
    20: "203da0e43e631e9b5bf88ce8e6c38f5524a1403c5827f13971548af97753d5cb",
    22: "6fe4143d46fb1f8f367d10a1e17d203b4f594ab7c343a7e35cf60c47fc118670",
    23: "f442a6a8055e8e4444daab815f39ea934ebe80d86d72e274a03fdd2f3bff1a95",
    24: "d7231f8d10a8f93e9ee8a679b7bebe1ba77bbb2ccf213cb81203488d4e8e2bd4",
    25: "8d3a92d22fdbb851887cefe53a1732f0e818eb0405ff8825cd5c277023f675f9",
    26: "bc70b81d0f23d4cccf16a0fc757a03f2053c9a7cd1c09681e8c4052a526329ef",
    28: "6c2d3ab10a51c9236f2e23c0e397812790ab417a9692ce633554d3e4bf891d8c",
    29: "3d698ce181f33a2a488684bf94ab10f423c75ea246819eba36d84b2f679d7800",
    31: "cc9643a023f33c75e2db9d0bc56bb4598534cfc698fbbd002d89b7ccbe116cd7",
    32: "48d694a9e824e38669afb1f6c8b150dacf1d4adcbed9231c810f78c5e5a459d8",
    33: "43978e2e1872b82e929810085f8c9c0f3096b96cbcfad37f4c3e0f2fd282d788",
    34: "a93e0159906e4aa1538d41153885104818a84382350a066e6a409e43958adadf",
    35: "d9d6bfd122dbd286fe9c3af032cba33fb20c93266cdb36fb28f9248dd8c0bed0",
    36: "8c5cd680875b457319847488d32428d40e3d24e27cbc8fc0e805f1b6806e1469",
    37: "759fc06c8b4a84897a05e97872e91a407b6eca5442e63402a4fae99846e79353",
    38: "fd68261d92a468a3e871147d25c904f55c35cd90b4054d5b768d2f1b332da16c",
    39: "5e1783a3b4c7e3067f90e298090303468d755507fc074f9ddb5bc3043c970817",
    40: "73b6a14533061936639b0cb62257e8ba63d80d46bc723951e1851a433f32d5c7",
    41: "952d34d2faf2a9c87ee0eabd8302d8a157d74a1ed5d613117faf45740ae4fa43",
    42: "12da3b9455316dbe268a782a0e39f9738edaa77da6989dd9b263f61bd0ba2bba",
    43: "0b5f5a704958827492f98aa6adccfc21dc7e7cfaf2f7844ee68a75892d315e13",
    44: "ec62251f86ac83e367c5c3cf868f64b272cdafe593c8393e041ac1abf2b22016",
    45: "f65d76533ba65f78e0183aab2bea0c5dddf7f12977ed6db9d3c8503a6030f48b",
  ]

  /// What is wrong with the statements of `version` having `digest`, given the `known` digests of
  /// the versions a build has used; nil when nothing is. The text names the way out: the version
  /// is raised and the new digest added under it, never written over an earlier version's.
  static func statementsProblem(digest: String, version: Int, known: [Int: String]) -> String? {
    if known[version] != digest {
      return "the statements changed (digest \(digest)): raise AppDatabaseSchema.version, then add "
        + "that digest under the new version in statementDigests; an earlier version's digest "
        + "stays as it is"
    }
    if known.keys.max() != version {
      return "statementDigests holds a version beyond AppDatabaseSchema.version \(version)"
    }
    return nil
  }

  @Test("the statements change only with the version, as a file at a version is never recreated")
  func statementsAreTiedToTheVersion() {
    let digest = SHA256.hash(
      data: Data(
        (AppDatabaseSchema.statements + AppDatabaseSchema.callStatements
          + AppDatabaseSchema.payStatements + AppDatabaseSchema.mailboxStatements
          + AppDatabaseSchema.deviceStatements + AppDatabaseSchema.diagStatements)
          .joined(separator: "\n").utf8)
    ).map { String(format: "%02x", $0) }.joined()

    #expect(
      Self.statementsProblem(
        digest: digest, version: AppDatabaseSchema.version, known: Self.statementDigests) == nil)
  }

  @Test("a changed statement set is told to raise the version, not to replace a digest")
  func changedStatementsAreToldToRaiseTheVersion() throws {
    let known = [1: "aaaa"]

    let changed = try #require(Self.statementsProblem(digest: "bbbb", version: 1, known: known))
    let beyond = try #require(
      Self.statementsProblem(digest: "aaaa", version: 1, known: [1: "aaaa", 2: "cccc"]))

    #expect(changed.contains("raise AppDatabaseSchema.version"))
    #expect(changed.contains("under the new version"))
    #expect(changed.contains("an earlier version's digest stays as it is"))
    #expect(!changed.contains("replace"))
    #expect(beyond.contains("beyond"))
    #expect(Self.statementsProblem(digest: "aaaa", version: 1, known: known) == nil)
  }

  @Test("a new database has exactly Room's tables, beside SQLite's own")
  func tables() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    let tables = try await database.read { db in try tableNames(db) }

    #expect(
      Set(tables)
        == Set(schema.entities.map(\.tableName)).subtracting(Self.tablesOnlyInRoom)
        .union(Self.tablesBesideRoom))
    #expect(
      try await database.read { db in try userVersion(db) } == AppDatabaseSchema.version)
  }

  @Test("each table has Room's columns, in order, with their types, NOT NULLs, defaults and keys")
  func columns() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    for entity in compared {
      let name = entity.tableName
      let columns = try await database.read { db in
        try Row.fetchAll(db, sql: "PRAGMA table_info(\(name.quotedDatabaseIdentifier))")
          .map { row in
            Column(
              name: row["name"], type: row["type"], notNull: row["notnull"] == 1,
              defaultValue: row["dflt_value"], primaryKeyPosition: row["pk"])
          }
      }
      let expected =
        entity.fields.map { field in
          Column(
            name: field.columnName, type: field.affinity, notNull: field.notNull,
            defaultValue: field.defaultValue,
            primaryKeyPosition: (entity.primaryKey.columnNames.firstIndex(of: field.columnName))
              .map { $0 + 1 } ?? 0)
        }
        .filter { Self.columnsOnlyInRoom[name]?[$0.name] == nil }
      #expect(columns == expected, "\(name)")
    }
  }

  @Test(
    "the mailboxes have Room's columns and keys, with a blob for the key, and three of our own"
  )
  func mailboxColumns() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }
    let entity = try #require(schema.entities.first { $0.tableName == "mailboxes" })

    let columns = try await database.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(`mailboxes`)").map { row in
        Column(
          name: row["name"], type: row["type"], notNull: row["notnull"] == 1,
          defaultValue: row["dflt_value"], primaryKeyPosition: row["pk"])
      }
    }

    let room = entity.fields.map { field in
      Column(
        name: field.columnName, type: field.columnName == "wake_key" ? "BLOB" : field.affinity,
        notNull: field.notNull, defaultValue: field.defaultValue,
        primaryKeyPosition: entity.primaryKey.columnNames.firstIndex(of: field.columnName).map {
          $0 + 1
        } ?? 0)
    }
    let beyondRoom = Self.mailboxColumnsOfOurOwn
    // Rows travel by column name, so `moves_to` may stand elsewhere than in Room's
    #expect(Set(columns.filter { !beyondRoom.contains($0.name) }) == Set(room))
    #expect(Set(columns.map(\.name)).subtracting(room.map(\.name)) == beyondRoom)
  }

  @Test("the device tables a backup carries have Room's columns by name")
  func carriedDeviceColumns() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    for entity in schema.entities where Self.carriedDeviceTables.contains(entity.tableName) {
      let names = try await database.read { db in
        try Row.fetchAll(
          db, sql: "PRAGMA table_info(\(entity.tableName.quotedDatabaseIdentifier))"
        ).map { row -> String in row["name"] }
      }
      #expect(Set(names) == Set(entity.fields.map(\.columnName)), "\(entity.tableName)")
    }
  }

  @Test("an autoGenerate primary key is AUTOINCREMENT, and no other key is")
  func autoIncrement() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    for entity in compared {
      let name = entity.tableName
      let sql = try await database.read { db in
        try String.fetchOne(
          db, sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
          arguments: [name])
      }
      let declares = try #require(sql).contains("PRIMARY KEY AUTOINCREMENT")
      #expect(declares == entity.primaryKey.autoGenerate, "\(name)")
    }
    #expect(compared.filter(\.primaryKey.autoGenerate).count == 2)
  }

  @Test("each table has Room's indices, by name, unique or not, on its columns in order")
  func indices() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    for entity in compared {
      let name = entity.tableName
      let found = try await database.read { db in
        let list = try Row.fetchAll(
          db, sql: "PRAGMA index_list(\(name.quotedDatabaseIdentifier))")
        let origins: [String] = list.map { $0["origin"] }
        let partial: [Int] = list.map { $0["partial"] }
        // Room declares no UNIQUE constraint and no partial index; a table's own primary key
        // index ("pk") is SQLite's, not an index of Room's
        #expect(!origins.contains("u") && !partial.contains(1), "\(name)")
        return try zip(list, origins).filter { $0.1 == "c" }.map { row, _ in
          let indexName: String = row["name"]
          let unique: Bool = row["unique"]
          let keys = try Row.fetchAll(
            db, sql: "PRAGMA index_xinfo(\(indexName.quotedDatabaseIdentifier))"
          )
          .compactMap { key -> IndexKey? in
            let isKey: Bool = key["key"]
            guard isKey else { return nil }
            return IndexKey(position: key["seqno"], column: key["name"], descending: key["desc"])
          }
          .sorted { $0.position < $1.position }
          return Index(
            name: indexName, unique: unique, columns: keys.map(\.column),
            orders: keys.map { $0.descending ? "DESC" : "ASC" })
        }
      }
      let expected = entity.indices.map { index in
        Index(
          name: index.name, unique: index.unique, columns: index.columnNames,
          orders: index.orders.isEmpty
            ? Array(repeating: "ASC", count: index.columnNames.count) : index.orders)
      }
      #expect(Set(found) == Set(expected), "\(name)")
      #expect(found.count == expected.count, "\(name)")
    }
  }

  @Test("each table has Room's foreign keys, with their ON UPDATE and ON DELETE actions")
  func foreignKeys() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    for entity in compared {
      let name = entity.tableName
      let found = try await database.read { db in
        let rows = try Row.fetchAll(
          db, sql: "PRAGMA foreign_key_list(\(name.quotedDatabaseIdentifier))")
        let references = rows.map { row in
          ForeignKeyColumn(
            id: row["id"], position: row["seq"], table: row["table"], column: row["from"],
            referencedColumn: row["to"], onUpdate: row["on_update"], onDelete: row["on_delete"],
            match: row["match"])
        }
        return Dictionary(grouping: references, by: \.id).values.map { columns in
          let ordered = columns.sorted { $0.position < $1.position }
          let first = ordered[0]
          #expect(ordered.allSatisfy { $0.match == "NONE" }, "\(name)")
          return ForeignKey(
            table: first.table, columns: ordered.map(\.column),
            referencedColumns: ordered.map(\.referencedColumn), onUpdate: first.onUpdate,
            onDelete: first.onDelete)
        }
      }
      let expected = entity.foreignKeys.map { key in
        ForeignKey(
          table: key.table, columns: key.columns, referencedColumns: key.referencedColumns,
          onUpdate: key.onUpdate, onDelete: key.onDelete)
      }
      #expect(Set(found) == Set(expected), "\(name)")
      #expect(found.count == expected.count, "\(name)")
    }
    #expect(compared.reduce(0) { $0 + $1.foreignKeys.count } == 15)
  }

  @Test("each table and index is created by Room's createSql, as Room's migrations copy it")
  func createStatements() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    var expected: [String: String] = [:]
    for entity in compared {
      expected[entity.tableName] = Self.stored(createSql(of: entity), table: entity.tableName)
      for index in entity.indices {
        expected[index.name] = Self.stored(index.createSql, table: entity.tableName)
      }
    }
    let stored = try await database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT name, sql FROM sqlite_master \
          WHERE sql IS NOT NULL AND name <> 'sqlite_sequence'
          """
      )
      .reduce(into: [String: String]()) { $0[$1["name"]] = $1["sql"] }
    }
    let apart = Self.tablesShapedApart.union(Self.tablesBesideRoom).union(Self.indexesBesideRoom)

    #expect(stored.filter { !apart.contains($0.key) } == expected)
  }

  @Test("the schema's statements are Room's createSql, in Room's order")
  func statementsAreRoomsCreateSql() throws {
    var expected: [String] = []
    // `pay_codes`, `group_ring_keys` and `device_closings` stand with the wallet's, the calls' and
    // the device statements
    let elsewhere: Set<String> = ["pay_codes", "group_ring_keys", "device_closings"]
    for entity in compared where !elsewhere.contains(entity.tableName) {
      expected.append(
        createSql(of: entity).replacing("${TABLE_NAME}", with: entity.tableName))
      for index in entity.indices {
        expected.append(index.createSql.replacing("${TABLE_NAME}", with: entity.tableName))
      }
    }

    #expect(AppDatabaseSchema.statements == expected)
    let codes = try #require(schema.entities.first { $0.tableName == "pay_codes" })
    #expect(
      AppDatabaseSchema.payStatements.contains(
        codes.createSql.replacing("${TABLE_NAME}", with: "pay_codes")))
  }

  @Test("foreign keys are enforced, and a delete cascades as Room declares")
  func foreignKeysEnforced() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    try await database.write { db in
      try insertConversation(db, id: "conversation-1")
      try insertMessage(db, id: "message-1", conversationId: "conversation-1")
    }
    await #expect(throws: DatabaseError.self) {
      try await database.write { db in
        try insertMessage(db, id: "message-2", conversationId: "no-such-conversation")
      }
    }
    try await database.write { db in
      try db.execute(sql: "DELETE FROM conversations WHERE id = 'conversation-1'")
    }

    #expect(try await database.read { db in try count(db, "messages") } == 0)
    #expect(try await database.read { db in try Int.fetchOne(db, sql: "PRAGMA foreign_keys") } == 1)
  }

  /// `createSql` with its table named, as SQLite stores it: without `IF NOT EXISTS`.
  private static func stored(_ createSql: String, table: String) -> String {
    createSql.replacing("${TABLE_NAME}", with: table).replacing(" IF NOT EXISTS ", with: " ")
  }

  private struct Column: Hashable, CustomStringConvertible {
    let name: String
    let type: String
    let notNull: Bool
    let defaultValue: String?
    let primaryKeyPosition: Int

    var description: String {
      "\(name) \(type) notNull=\(notNull) default=\(defaultValue ?? "-") pk=\(primaryKeyPosition)"
    }
  }

  private struct Index: Hashable {
    let name: String
    let unique: Bool
    let columns: [String]
    let orders: [String]
  }

  /// One column of an index, as `PRAGMA index_xinfo` reports it.
  private struct IndexKey {
    let position: Int
    let column: String
    let descending: Bool
  }

  /// One column of a foreign key, as `PRAGMA foreign_key_list` reports it.
  private struct ForeignKeyColumn {
    let id: Int
    let position: Int
    let table: String
    let column: String
    let referencedColumn: String
    let onUpdate: String
    let onDelete: String
    let match: String
  }

  private struct ForeignKey: Hashable {
    let table: String
    let columns: [String]
    let referencedColumns: [String]
    let onUpdate: String
    let onDelete: String
  }
}

/// Room's schema export (`formatVersion` 1), read strictly: a key this reader does not know, at
/// any level, fails the read instead of being skipped.
struct RoomSchema {
  struct ReadError: Error, CustomStringConvertible {
    let description: String
  }

  struct Entity {
    let tableName: String
    let createSql: String
    let fields: [Field]
    let primaryKey: PrimaryKey
    let indices: [Index]
    let foreignKeys: [ForeignKey]
  }

  struct Field {
    let columnName: String
    let affinity: String
    let notNull: Bool
    let defaultValue: String?
  }

  struct PrimaryKey {
    let autoGenerate: Bool
    let columnNames: [String]
  }

  struct Index {
    let name: String
    let unique: Bool
    let columnNames: [String]
    let orders: [String]
    let createSql: String
  }

  struct ForeignKey {
    let table: String
    let onDelete: String
    let onUpdate: String
    let columns: [String]
    let referencedColumns: [String]
  }

  let version: Int
  let entities: [Entity]

  init(data: Data) throws {
    let root = try Self.object(
      JSONSerialization.jsonObject(with: data), keys: ["formatVersion", "database"])
    guard try Self.value(root, "formatVersion", as: Int.self) == 1 else {
      throw ReadError(description: "formatVersion is not 1")
    }
    let database = try Self.object(
      root["database"], keys: ["version", "identityHash", "entities", "setupQueries"])
    version = try Self.value(database, "version", as: Int.self)
    entities = try Self.value(database, "entities", as: [Any].self).map(Self.entity)
  }

  private static func entity(_ any: Any) throws -> Entity {
    let entity = try object(
      any,
      keys: ["tableName", "createSql", "fields", "primaryKey", "indices", "foreignKeys"],
      required: ["tableName", "createSql", "fields", "primaryKey"])
    let primaryKey = try object(entity["primaryKey"], keys: ["autoGenerate", "columnNames"])
    return Entity(
      tableName: try value(entity, "tableName", as: String.self),
      createSql: try value(entity, "createSql", as: String.self),
      fields: try value(entity, "fields", as: [Any].self).map { any in
        let field = try object(
          any, keys: ["fieldPath", "columnName", "affinity", "notNull", "defaultValue"],
          required: ["fieldPath", "columnName", "affinity"])
        return Field(
          columnName: try value(field, "columnName", as: String.self),
          affinity: try value(field, "affinity", as: String.self),
          notNull: try field["notNull"].map { try cast($0, as: Bool.self) } ?? false,
          defaultValue: try field["defaultValue"].map { try cast($0, as: String.self) })
      },
      primaryKey: PrimaryKey(
        autoGenerate: try value(primaryKey, "autoGenerate", as: Bool.self),
        columnNames: try value(primaryKey, "columnNames", as: [String].self)),
      indices: try (entity["indices"].map { try cast($0, as: [Any].self) } ?? []).map { any in
        let index = try object(any, keys: ["name", "unique", "columnNames", "orders", "createSql"])
        return Index(
          name: try value(index, "name", as: String.self),
          unique: try value(index, "unique", as: Bool.self),
          columnNames: try value(index, "columnNames", as: [String].self),
          orders: try value(index, "orders", as: [String].self),
          createSql: try value(index, "createSql", as: String.self))
      },
      foreignKeys: try (entity["foreignKeys"].map { try cast($0, as: [Any].self) } ?? []).map {
        any in
        let key = try object(
          any, keys: ["table", "onDelete", "onUpdate", "columns", "referencedColumns"])
        return ForeignKey(
          table: try value(key, "table", as: String.self),
          onDelete: try value(key, "onDelete", as: String.self),
          onUpdate: try value(key, "onUpdate", as: String.self),
          columns: try value(key, "columns", as: [String].self),
          referencedColumns: try value(key, "referencedColumns", as: [String].self))
      })
  }

  /// `any` as a JSON object whose keys are all in `keys`, with every key of `required` (all of
  /// `keys` when nil) present.
  private static func object(_ any: Any?, keys: Set<String>, required: Set<String>? = nil) throws
    -> [String: Any]
  {
    let object = try cast(any as Any, as: [String: Any].self)
    let unknown = Set(object.keys).subtracting(keys)
    guard unknown.isEmpty else {
      throw ReadError(description: "unknown keys \(unknown.sorted())")
    }
    let missing = (required ?? keys).subtracting(object.keys)
    guard missing.isEmpty else {
      throw ReadError(description: "missing keys \(missing.sorted())")
    }
    return object
  }

  private static func value<T>(_ object: [String: Any], _ key: String, as type: T.Type) throws -> T
  {
    try cast(object[key] as Any, as: type)
  }

  private static func cast<T>(_ any: Any, as type: T.Type) throws -> T {
    // JSONSerialization reads true and false as NSNumber, which also casts to Int
    if T.self == Bool.self, let number = any as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    {
      throw ReadError(description: "\(any) is not a Boolean")
    }
    if T.self == Int.self, let number = any as? NSNumber,
      CFGetTypeID(number) == CFBooleanGetTypeID()
    {
      throw ReadError(description: "\(any) is not a number")
    }
    guard let value = any as? T else {
      throw ReadError(description: "\(any) is not a \(T.self)")
    }
    return value
  }
}
