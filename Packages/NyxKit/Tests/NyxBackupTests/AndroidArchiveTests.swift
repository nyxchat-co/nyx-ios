import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxFixtures
import NyxProtocol
import Testing

@testable import NyxBackup
@testable import NyxPersistence

/// The manifest and settings records nyx-android writes in `backup_archive_fixture.json`, read by
/// the importer, and the manifest the exporter writes back, held to Android's. The archive's row
/// records are the row codec's cases, not a database a restore could take, so only these two
/// records are used.
@Suite(.timeLimit(.minutes(2)))
final class AndroidArchiveTests {
  private let source: BackupKit
  private let target: BackupKit

  init() throws {
    source = try BackupKit(
      prefs: BackupPrefs(strings: ["display_name": "Alice"]), epoch: 1_799_999_000_000)
    target = try BackupKit()
  }

  deinit {
    source.close()
    target.close()
  }

  /// The payload of the first record of `type` in the fixture's passphrase archive.
  private static func androidRecord(_ type: Int) throws -> [UInt8] {
    let root = try JSONObject(
      parsing: String(decoding: Fixtures.data("backup_archive_fixture.json"), as: UTF8.self))
    let items = try #require(root.optJSONArray("archives")?.optJSONObject(0)?.optJSONArray("items"))
    for index in 0..<items.count {
      let item = try #require(items.optJSONObject(index))
      guard item.optLong("type", fallback: -1) == Int64(type) else { continue }
      let digits = Array(try item.getString("payload").utf8)
      return stride(from: 0, to: digits.count, by: 2).map {
        UInt8(String(decoding: digits[$0...$0 + 1], as: UTF8.self), radix: 16) ?? 0
      }
    }
    throw FixtureError(type: type)
  }

  private struct FixtureError: Error { let type: Int }

  @Test("restores from the manifest and settings of an archive nyx-android wrote")
  func restoresAnAndroidManifestAndSettings() async throws {
    let manifest = try Self.androidRecord(RecordType.manifest)
    let prefs = try Self.androidRecord(RecordType.prefs)
    let archive = try await target.archive { writer in
      try writer.writeRecord(type: RecordType.manifest, payload: manifest)
      try writer.writeRecord(type: RecordType.prefs, payload: prefs)
    }

    try await target.restore(archive)

    #expect(target.users.setupComplete)
    #expect(target.prefs.written?.strings["language_code"] == "sr")
  }

  @Test("writes the manifest members nyx-android writes, under its format and schema")
  func manifestMatchesAndroids() async throws {
    try await Seed.populate(source, whistle: false)
    let key = BackupKeySource.session(.init([UInt8](repeating: 9, count: 32)))
    let opened = try await source.crypto.decryptingInput(
      from: TrackingInput(MemorySource(try await source.backup(key: key))), source: key)
    let reader = ArchiveReader(input: opened.input)

    guard case .data(let type, let payload) = try reader.next(), type == RecordType.manifest else {
      Issue.record("the first record is the manifest")
      return
    }
    let manifest = try JSONObject(parsing: String(decoding: payload, as: UTF8.self))
    let android = try JSONObject(
      parsing: String(decoding: try Self.androidRecord(RecordType.manifest), as: UTF8.self))

    #expect(Set(manifest.keys) == Set(android.keys))
    for name in ["format", "min_reader"] {
      #expect(
        manifest.optLong(name, fallback: -1) == android.optLong(name, fallback: -2), "\(name)")
    }
    // The fixture is an older Android's, which restores too; iOS names the schema it mirrors
    #expect(android.optLong("app_schema", fallback: -1) == 30)
    #expect(manifest.optLong("app_schema", fallback: -1) == 35)
    #expect(BackupDatabase.appSchema == AppDatabaseSchema.androidVersion)
    #expect(manifest.optLong("app_version_code", fallback: -1) == 123)
    #expect(manifest.optLong("device_epoch", fallback: -1) == 1_799_999_000_000)
    #expect(manifest.optLong("created_at", fallback: -1) == source.now)
    #expect(manifest.optBoolean("has_media", fallback: false))
    #expect(manifest.optJSONObject("counts")?.optLong("conversations", fallback: -1) == 2)
  }

  // MARK: A full round trip

  /// The `restore` section of the fixture: the manifest and the rows records nyx-android's
  /// `RowCodec` wrote, and the table of an older build that no scope names.
  private static func restoreSection() throws -> (
    manifest: [UInt8], records: [RowCodec.Decoded], payloads: [[UInt8]], ignored: [UInt8]
  ) {
    let root = try JSONObject(
      parsing: String(decoding: Fixtures.data("backup_archive_fixture.json"), as: UTF8.self))
    let section = try #require(root.optJSONObject("restore"))
    func bytes(_ hex: String) -> [UInt8] {
      let digits = Array(hex.utf8)
      return stride(from: 0, to: digits.count, by: 2).map {
        UInt8(String(decoding: digits[$0...$0 + 1], as: UTF8.self), radix: 16) ?? 0
      }
    }
    let list = try #require(section.optJSONArray("records"))
    var payloads: [[UInt8]] = []
    for index in 0..<list.count {
      payloads.append(bytes(try #require(list.optJSONObject(index)).getString("payload")))
    }
    let ignored = try #require(section.optJSONObject("ignored")).getString("payload")
    return (
      bytes(try section.getString("manifest")), try payloads.map(RowCodec.decodeRecord), payloads,
      bytes(ignored)
    )
  }

  /// The rows records of an archive `kit` writes, by table.
  private func exported(from kit: BackupKit) async throws -> [String: [ArchiveRow]] {
    let key = BackupKeySource.session(.init([UInt8](repeating: 9, count: 32)))
    let opened = try await kit.crypto.decryptingInput(
      from: TrackingInput(MemorySource(try await kit.backup(key: key))), source: key)
    let reader = ArchiveReader(input: opened.input)
    var tables: [String: [ArchiveRow]] = [:]
    loop: while true {
      switch try reader.next() {
      case .data(let type, let payload) where type == RecordType.rows:
        let decoded = try RowCodec.decodeRecord(payload)
        tables[decoded.table, default: []] += decoded.rows
      case .end: break loop
      default: continue
      }
    }
    return tables
  }

  @Test("restores every row nyx-android wrote and writes them back as Android reads them")
  func roundTripsAndroidRows() async throws {
    let android = try Self.restoreSection()
    let prefs = try Self.androidRecord(RecordType.prefs)
    let archive = try await target.archive { writer in
      try writer.writeRecord(type: RecordType.manifest, payload: android.manifest)
      for payload in android.payloads {
        try writer.writeRecord(type: RecordType.rows, payload: payload)
      }
      try writer.writeRecord(type: RecordType.rows, payload: android.ignored)
      try writer.writeRecord(type: RecordType.prefs, payload: prefs)
    }

    try await target.restore(archive)

    // A table no scope names is not restored: the wallet's tokens stay out, whoever wrote them
    #expect(try await target.count("pay_tokens") == 0)
    // Android's `moved_to` and `not_before` are the rows iOS keeps in two tables of its own
    #expect(
      try await target.dump("group_member_moves") == [
        ArchiveRow([
          .init("group_id", "c-group"), .init("from_did", "did:peer:2.g-old"),
          .init("to_did", "did:peer:2.g-new"),
        ])
      ])
    #expect(
      try await target.dump("group_leave_delay") == [
        ArchiveRow([
          .init("group_id", "c-group"), .init("our_group_did", "did:peer:2.g-self"),
          .init("not_before", .integer(1_800_000_000_500)),
        ])
      ])
    // A mailbox's key is bytes here, its closing time the paced `close_at`
    let closing = try await target.dump("mailboxes").first {
      $0["did"] == "did:peer:2.mbx-closing"
    }
    #expect(closing?["state"] == "closed")
    #expect(closing?["close_at"] == .integer(1_800_000_500_000))
    let key: [UInt8] = (0..<32).map { UInt8(truncatingIfNeeded: $0 * 7 + 5) }
    #expect(closing?["wake_key"] == RowValue.blob(key))

    // What iOS writes after the restore holds every column and value Android wrote, but a
    // mailbox's restore count, which the restore raised by one
    let written = try await exported(from: target)
    for record in android.records {
      let rows = try #require(written[record.table], "\(record.table) is written")
      #expect(rows.count == record.rows.count, "\(record.table) keeps its rows")
      for expected in record.rows {
        var mine = expected.columns
        if record.table == "mailboxes", let gen = mine.firstIndex(where: { $0.name == "gen" }) {
          mine[gen].value = .integer(3)
        }
        let found = rows.contains { row in
          mine.allSatisfy { row[$0.name] == $0.value }
        }
        #expect(found, "\(record.table) writes \(mine.first?.value ?? .null) as Android wrote it")
        if record.table == "mailboxes" {
          let row = rows.first { $0["did"] == expected["did"] }
          // `moves_to` is Android's from schema 34; an archive from before the fixture was
          // regenerated has none, and a restored row writes it empty
          #expect(
            Set(row?.columns.map(\.name) ?? [])
              == Set(expected.columns.map(\.name)).union(["moves_to"]),
            "a mailbox is written in Android's columns, no more")
        }
      }
    }
    #expect(written["pay_tokens"] == nil)
  }
}
