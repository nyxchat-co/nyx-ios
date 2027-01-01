import Foundation
import NyxArchiveFormat
import NyxDomain
import Testing

@testable import NyxBackup
@testable import NyxPersistence

/// A backup of a database with damaged pages, on a real encrypted file: nyx-android's
/// `BackupDamageTest`.
@Suite(.serialized, .timeLimit(.minutes(5)))
final class BackupDamageTests {
  private static let pageSize = 4096
  private static let rows = 200

  let source: BackupKit
  let target: BackupKit

  init() throws {
    // A backup without a name is not one a restore takes
    source = try BackupKit(prefs: BackupPrefs(strings: ["display_name": "Alice"]))
    target = try BackupKit()
  }

  deinit {
    source.close()
    target.close()
  }

  @Test("a backup file leaves damaged messages and what hangs off them out, and says so")
  func damagedMessages() async throws {
    try await seed()
    #expect(try await !summary(of: BackupKit.key()).incomplete)
    let readable = try await damage("messages")

    let sink = MemorySink()
    let summary = try await export(sink, key: BackupKit.key())

    #expect(summary.incomplete)
    try await target.restore(sink.bytes)
    #expect(try await ids("messages", "id", in: target) == readable)
    #expect(try await ids("link_preview_thumbs", "message_id", in: target) == readable)
    #expect(try await target.count("contacts") == Int64(Self.rows))
  }

  @Test("a transfer of a damaged database fails rather than leave anything behind")
  func damagedTransfer() async throws {
    try await seed()
    _ = try await damage("messages")
    let key = BackupKeySource.session(
      BackupKeySource.SessionKey([UInt8](repeating: 1, count: 32)))

    await #expect(throws: ChatsDamagedError.self) { try await self.summary(of: key) }
  }

  @Test("damage outside the message tables fails the backup")
  func damagedContacts() async throws {
    try await seed()
    _ = try await damage("contacts")

    await #expect(throws: ChatsDamagedError.self) {
      try await self.summary(of: BackupKit.key())
    }
  }

  @Test("every table that may lose rows has the index of its primary key")
  func primaryKeyIndexes() async throws {
    for table in ExportScope.tables where table.mayBeLost {
      let found = try await source.backupDatabase.readSnapshot { session in
        try session.rows("PRAGMA index_list(\(table.name))").contains {
          $0["name"] == .text("sqlite_autoindex_\(table.name)_1")
        }
      }
      #expect(found, "\(table.name) has no sqlite_autoindex_\(table.name)_1")
    }
  }

  // MARK: Fixtures

  private func export(_ sink: MemorySink, key: BackupKeySource) async throws -> BackupSummary {
    try await source.exporter().export(
      output: sink, source: key, includeMedia: true, cancel: CancelFlag(), progress: { _ in })
  }

  private func summary(of key: BackupKeySource) async throws -> BackupSummary {
    try await export(MemorySink(), key: key)
  }

  /// One chat with enough messages, and enough contacts, to fill many pages.
  private func seed() async throws {
    try await source.put(
      "conversations",
      [
        "id": "c-direct", "display_name": "Bob",
        "participants": BackupKit.participants(Seed.me, Seed.bob), "unread_count": 0,
        "is_pinned": false, "timestamp": 1000, "type": "DIRECT", "status": "ACTIVE",
      ])
    let text = String(repeating: "x", count: 300)
    for i in 0..<Self.rows {
      let id = "message-\(1000 + i)"
      try await source.put(
        "contacts",
        ["id": .text("contact-\(i)"), "display_name": .text(text), "did": .text("did:peer:\(i)")])
      try await source.put(
        "messages",
        [
          "id": .text(id), "wire_id": .text(id), "conversation_id": "c-direct",
          "sender_id": .text(Seed.bob), "wire_sender_id": .text(Seed.bob),
          "content": .text(text), "timestamp": .integer(Int64(1000 + i)), "status": "DELIVERED",
          "type": "TEXT",
        ])
      try await source.put(
        "link_preview_thumbs", ["message_id": .text(id), "thumb": .blob([1, 2, 3])])
    }
  }

  /// Overwrites one page of the file, trying one after another until the rows of `table` read only
  /// in part. Returns the ids of those that still do, asked for one at a time.
  private func damage(_ table: String) async throws -> Set<String> {
    let file = source.folder.url.appending(path: "db").appending(path: NyxDatabase.fileName)
    let byRowid = try await source.backupDatabase.readSnapshot { session in
      try session.rows("SELECT rowid AS r, id FROM \(table)").compactMap {
        row -> (Int64, String)? in
        guard case .integer(let rowid)? = row["r"], case .text(let id)? = row["id"] else {
          return nil
        }
        return (rowid, id)
      }
    }
    try await source.database.compact()
    await source.database.closeForLock()
    let whole = try Data(contentsOf: file)

    for page in stride(from: whole.count / Self.pageSize, to: 1, by: -1) {
      var damaged = whole
      let start = (page - 1) * Self.pageSize + 2_000
      damaged.replaceSubrange(start..<start + 64, with: Data(repeating: 0xA5, count: 64))
      for suffix in ["-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: file.path(percentEncoded: false) + suffix)
      }
      try damaged.write(to: file)
      try await source.database.openForSession()

      var readable: Set<String> = []
      for (rowid, id) in byRowid {
        let reads = try? await source.backupDatabase.readSnapshot { session in
          try session.rows("SELECT * FROM \(table) NOT INDEXED WHERE rowid = \(rowid)").count
        }
        if reads == 1 { readable.insert(id) }
      }
      if !readable.isEmpty && readable.count < byRowid.count { return readable }
      await source.database.closeForLock()
    }
    Issue.record("No page leaves \(table) readable in part")
    return []
  }

  private func ids(_ table: String, _ column: String, in kit: BackupKit) async throws -> Set<String>
  {
    Set(
      try await kit.dump(table).compactMap { row in
        if case .text(let id)? = row[column] { id } else { nil }
      })
  }
}
