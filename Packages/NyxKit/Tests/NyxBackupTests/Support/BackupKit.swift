import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing
import os

@testable import NyxBackup

/// One phone's worth of collaborators around a real database: the port of `BackupKit`.
final class BackupKit: @unchecked Sendable {
  static let passphrase = "correct horse battery staple"

  /// The key made by a passphrase, as the archive code gets it.
  static func key(_ text: String = passphrase) -> BackupKeySource { .passphrase(text) }

  /// Every table of the schema, the carried ones and the one that is left out.
  static let allTables = ExportScope.tables.map(\.name) + ExportScope.excludedTables.sorted()

  let folder: TemporaryFolder
  let database: NyxDatabase
  let backupDatabase: BackupDatabase
  let navia = FakeNaviaStore()
  let prefs: FakePrefsStore
  let epoch: KitDeviceEpoch
  let marker = FakeMarker()
  let history = KitHistory()
  let users = KitUserRepository()
  let onboarding = KitOnboarding()
  let files: DirectoryFileStore
  let crypto = BackupCrypto(argon2: HashArgon2())
  let stagingRoot: URL
  private let clock: OSAllocatedUnfairLock<Int64>

  init(
    prefs: BackupPrefs = BackupPrefs(), epoch: Int64? = nil, now: Int64 = 1_800_000_000_000
  ) throws {
    folder = TemporaryFolder("NyxBackupTests")
    let directory = folder.url.appending(path: "db", directoryHint: .isDirectory)
    database = try NyxDatabase.open(
      passphraseProvider: FakeDatabasePassphraseProvider(
        passphrase: (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }),
      directory: directory)
    backupDatabase = BackupDatabase(database: database)
    self.prefs = FakePrefsStore(prefs)
    self.epoch = KitDeviceEpoch(epoch)
    files = DirectoryFileStore(
      directory: folder.url.appending(path: "attachments", directoryHint: .isDirectory))
    stagingRoot = folder.url.appending(path: "restore-staging", directoryHint: .isDirectory)
    clock = OSAllocatedUnfairLock(initialState: now)
  }

  var now: Int64 {
    get { clock.withLock { $0 } }
    set { clock.withLock { $0 = newValue } }
  }

  func exporter(
    appVersionCode: Int = 123, fileStore: (any BackupFileStore)? = nil
  ) -> BackupExporter {
    BackupExporter(
      database: backupDatabase, navia: navia, crypto: crypto, fileStore: fileStore ?? files,
      prefs: prefs,
      deviceEpoch: epoch, appVersionCode: appVersionCode, now: { [clock] in clock.withLock { $0 } })
  }

  func importer(
    fileStore: (any BackupFileStore)? = nil,
    freeBytes: @escaping @Sendable (URL) -> Int64 = { _ in Int64.max }
  ) -> BackupImporter {
    BackupImporter(
      database: backupDatabase, navia: navia, crypto: crypto, fileStore: fileStore ?? files,
      prefs: prefs,
      userRepository: users, onboarding: onboarding, deviceEpoch: epoch, marker: marker,
      history: history, stagingRoot: stagingRoot, now: { [clock] in clock.withLock { $0 } },
      freeBytes: freeBytes)
  }

  func close() {
    try? database.close()
  }

  // MARK: Archives

  /// The archive of this phone, as the exporter writes it.
  func backup(
    includeMedia: Bool = true,
    key: BackupKeySource = BackupKit.key(),
    progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }
  ) async throws -> [UInt8] {
    let sink = MemorySink()
    _ = try await exporter().export(
      output: sink, source: key, includeMedia: includeMedia, cancel: CancelFlag(),
      progress: progress)
    return sink.bytes
  }

  /// The history archive of this phone, as the main device writes it for a linked one.
  func historyBackup(key: BackupKeySource = BackupKit.key()) async throws -> [UInt8] {
    let sink = MemorySink()
    _ = try await exporter().export(
      output: sink, source: key, includeMedia: true, history: true, cancel: CancelFlag(),
      progress: { _ in })
    return sink.bytes
  }

  /// Files the history `bytes` into this phone, which is set up already.
  @discardableResult
  func restoreHistory(_ bytes: [UInt8], key: BackupKeySource = BackupKit.key()) async throws
    -> BackupSummary
  {
    try await importer().restoreHistory(
      input: MemorySource(bytes), source: key, cancel: CancelFlag(), progress: { _ in })
  }

  /// Restores `bytes` onto this phone.
  @discardableResult
  func restore(
    _ bytes: [UInt8],
    key: BackupKeySource = BackupKit.key(),
    progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }
  ) async throws -> BackupSummary {
    try await importer().restore(
      input: MemorySource(bytes), source: key, cancel: CancelFlag(), progress: progress)
  }

  /// Why restoring `bytes` onto this phone fails.
  func restoreFailure(
    _ bytes: [UInt8], key: BackupKeySource = BackupKit.key()
  ) async throws -> BackupFailure {
    do {
      try await restore(bytes, key: key)
    } catch let error as BackupException {
      return error.failure
    }
    Issue.record("restore should have failed")
    return .corrupt
  }

  /// The archive as a stream of an arbitrary body, sealed under the test passphrase.
  func archive(
    key: BackupKeySource = BackupKit.key(), _ body: (ArchiveWriter) throws -> Void
  ) async throws -> [UInt8] {
    let sink = MemorySink()
    let output = try await crypto.encryptingOutput(to: CountingOutput(sink), source: key)
    let writer = ArchiveWriter(output: output)
    try body(writer)
    try writer.finish()
    return sink.bytes
  }

  // MARK: Files

  @discardableResult
  func file(_ name: String, _ bytes: [UInt8]? = nil) throws -> URL {
    let url = try files.fileFor(name)
    try Data(bytes ?? Array(name.utf8)).write(to: url)
    return url
  }

  func attachmentFiles() -> [String: [UInt8]] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: files.directory.path)) ?? []
    var result: [String: [UInt8]] = [:]
    for name in names {
      result[name] = (try? Data(contentsOf: files.directory.appending(path: name))).map(Array.init)
    }
    return result
  }

  // MARK: Rows

  func put(_ table: String, _ values: KeyValuePairs<String, RowValue>) async throws {
    let columns = values.map(\.key)
    let row = values.map(\.value)
    try await backupDatabase.write { session in
      try session.insert(into: table, columns: columns, values: row)
    }
  }

  /// Every row of `table`, in a stable order.
  func dump(_ table: String) async throws -> [ArchiveRow] {
    let rows = try await backupDatabase.readSnapshot { try $0.rows("SELECT * FROM \(table)") }
    return rows.sorted { String(describing: $0) < String(describing: $1) }
  }

  /// The names of the database's tables.
  func tableNames() async throws -> Set<String> {
    try await backupDatabase.readSnapshot { session in
      Set(
        try session.rows(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
        ).compactMap { row -> String? in
          if case .text(let name)? = row.columns.first?.value { name } else { nil }
        })
    }
  }

  func count(_ table: String) async throws -> Int64 {
    try await backupDatabase.readSnapshot { try $0.count("SELECT COUNT(*) FROM \(table)") }
  }

  /// A participants column: `me` is the current user.
  static func participants(_ me: String, _ others: String...) -> RowValue {
    let all = [(me, true)] + others.map { ($0, false) }
    let items = all.map { id, isSelf in
      """
      {"userId":"\(id)","displayName":"n","avatarUrl":null,"role":"MEMBER","joinedAt":1,\
      "isCurrentUser":\(isSelf)}
      """
    }
    return .text("[" + items.joined(separator: ",") + "]")
  }
}
