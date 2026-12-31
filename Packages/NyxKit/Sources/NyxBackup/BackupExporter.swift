import Foundation
import NyxArchiveFormat
import NyxAttachments
import NyxDomain
import NyxNavia
import NyxPersistence
import NyxProtocol

/// Writes the archive: manifest, rows table by table in foreign-key order, navia entries, prefs,
/// then the media files, then END.
///
/// What is carried is decided by `ExportScope` alone. The rows are read in one read snapshot so
/// the tables agree with each other; the snapshot is held while the bytes are written, so a slow
/// sink keeps it open. Media is streamed from the files, byte for byte, never a `.part`. Nothing is
/// held in memory beyond one record and the navia values, which are zeroed where they are held once
/// the records are written. The copies made on the way (the encoded record, the encrypting stream's
/// buffers) are out of reach of the wipe.
final class BackupExporter: Sendable {
  static let minReader = 1
  static let partSuffix = ".part"
  static let maxRowsPerRecord = 500
  static let maxRecordBytes = 512 * 1024

  private let database: BackupDatabase
  private let navia: any NaviaEntryStore
  private let crypto: BackupCrypto
  private let fileStore: any BackupFileStore
  private let prefs: any BackupPrefsStore
  private let deviceEpoch: any DeviceEpochRepository
  private let appVersionCode: Int
  private let now: @Sendable () -> Int64

  init(
    database: BackupDatabase,
    navia: any NaviaEntryStore,
    crypto: BackupCrypto,
    fileStore: any BackupFileStore,
    prefs: any BackupPrefsStore,
    deviceEpoch: any DeviceEpochRepository,
    appVersionCode: Int,
    now: @escaping @Sendable () -> Int64
  ) {
    self.database = database
    self.navia = navia
    self.crypto = crypto
    self.fileStore = fileStore
    self.prefs = prefs
    self.deviceEpoch = deviceEpoch
    self.appVersionCode = appVersionCode
    self.now = now
  }

  /// The navia entries an export reads, kept in one place so that one wipe reaches their buffers.
  private struct ExportedNaviaEntries {
    var pendingWhistles: [NaviaRawEntry] = []
    var whistleAccounts: [NaviaRawEntry] = []
    var carried: [(category: String, entry: NaviaRawEntry)] = []

    mutating func wipe() {
      for index in pendingWhistles.indices { pendingWhistles[index].wipe() }
      for index in whistleAccounts.indices { whistleAccounts[index].wipe() }
      for index in carried.indices { carried[index].entry.wipe() }
    }
  }

  /// What the snapshot gave that the media records need.
  private struct Snapshot: Sendable {
    var rows: Int64
    var mediaNames: [String]
  }

  /// Writes the archive of this device to `output`, and closes it.
  ///
  /// - Throws: `CancellationError` once `cancel` is set; what the stream, the stores or the
  ///   database throw.
  func export(
    output: any ArchiveByteSink,
    source: BackupKeySource,
    includeMedia: Bool,
    link: Bool = false,
    history: Bool = false,
    cancel: CancelFlag,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async throws -> BackupSummary {
    let counting = CountingOutput(output)
    var writer: ArchiveWriter?
    do {
      try cancel.check()
      // The header goes out first, so a peer waiting on the channel sees bytes at once.
      let encrypting = try await crypto.encryptingOutput(to: counting, source: source)
      let archiveWriter = ArchiveWriter(output: encrypting)
      writer = archiveWriter

      // Navia is read first, off the database snapshot: the pending whistles and the registry of
      // whistle accounts only to learn their DIDs, the carried categories to write after the rows.
      // The entries are secrets (a DID's private keys): one holder keeps them, and wipes them as
      // soon as the snapshot has written them, or however the export ends before that
      let held = Unchecked(ExportedNaviaEntries())
      defer { held.value.wipe() }
      held.value.pendingWhistles = try await navia.exportEntries(
        category: NaviaCategory.pendingWhistles)
      held.value.whistleAccounts = try await navia.exportEntries(
        category: NaviaCategory.whistleAccounts)
      let whistleAccountDids = try held.value.whistleAccounts.map {
        try ExportScope.whistleAccountDid($0.value)
      }
      if !link && !history {
        for category in NaviaCategory.carried {
          for entry in try await navia.exportEntries(category: category) {
            held.value.carried.append((category, entry))
          }
        }
      }
      let preferences = try await prefs.read()
      var carriedPrefs = BackupPrefKeys.filter(preferences)
      if link {
        // A new device keeps its own mediator account and never runs below its own privacy level
        carriedPrefs.strings[BackupPrefKeys.mediatorDid] = nil
        carriedPrefs.strings[BackupPrefKeys.privacyLevel] = nil
        carriedPrefs.bools[BackupPrefKeys.biometrics] = nil
      }
      let prefsRecord = try Self.prefsRecord(carriedPrefs)
      // A new device has an account of its own: it takes none of this one's epoch
      let epoch: Int64 = link || history ? 0 : (try deviceEpoch.get() ?? 0)
      let createdAt = now()

      let box = Unchecked(archiveWriter)
      let report: @Sendable () -> Void = { [counting] in
        progress(BackupProgress(bytes: counting.count, records: box.value.recordCount))
      }
      let snapshot = try await database.readSnapshot { [self] session in
        let writer = box.value
        let pendingConnections = held.value.carried.filter {
          $0.category == NaviaCategory.pendingConnections
        }.map(\.entry.value)
        let loaded = try ExportScope.load(
          session: session, pendingWhistleValues: held.value.pendingWhistles.map(\.value),
          whistleAccountDids: whistleAccountDids, pendingConnectionValues: pendingConnections,
          mediatorDid: preferences.strings[BackupPrefKeys.mediatorDid])
        let scope = link ? loaded.link() : (history ? loaded.history() : loaded)
        try writer.writeRecord(
          type: RecordType.manifest,
          payload: try Self.manifest(
            scope: scope, session: session, includeMedia: includeMedia,
            appVersionCode: appVersionCode,
            createdAt: createdAt, deviceEpoch: epoch))
        report()
        var rows: Int64 = 0
        for table in scope.tables {
          rows += try Self.writeTable(
            writer: writer, session: session, scope: scope, table: table, cancel: cancel,
            report: report)
        }
        var naviaEntries = 0
        for (category, entry) in held.value.carried {
          try cancel.check()
          guard scope.keepNaviaEntry(category: category, key: entry.key, value: entry.value)
          else { continue }
          let record = try NaviaRecord(category: category, key: entry.key, value: entry.value)
            .encoded()
          try writer.writeRecord(type: RecordType.navia, payload: record)
          naviaEntries += 1
        }
        if naviaEntries > 0 { report() }
        if !history {
          try writer.writeRecord(type: RecordType.prefs, payload: prefsRecord)
          report()
        }
        let names = includeMedia ? try Self.attachmentFileNames(session, history: history) : []
        return Snapshot(rows: rows, mediaNames: names)
      }
      // The secrets are written; the media below is streamed without them
      held.value.wipe()

      var mediaFiles = 0
      for name in snapshot.mediaNames {
        try cancel.check()
        guard let file = try exportableFile(name) else { continue }
        let content = try FileContentInput(url: file.url)
        defer { content.close() }
        try archiveWriter.writeMedia(
          name: name, size: file.size,
          content: ReportingInput(content, cancel: cancel, onRead: report))
        mediaFiles += 1
        report()
      }
      let records = archiveWriter.recordCount
      try archiveWriter.finish()
      writer = nil
      progress(BackupProgress(bytes: counting.count, records: records))
      Diag.event(.backupExport, (.outcome, 0))
      return BackupSummary(
        records: records, rows: snapshot.rows, mediaFiles: mediaFiles, bytes: counting.count)
    } catch {
      if !(error is CancellationError) { Diag.event(.backupExport, (.outcome, 1)) }
      // The sink is closed once whichever way the stream ended
      writer?.abort()
      try? counting.close()
      throw error
    }
  }

  // MARK: Contacts

  /// The columns of a chat's row a `contact` item blanks: a secret of this device, its draft and
  /// its unread marks.
  private static let blankedChatColumns: [String: RowValue] = [
    "pair_secret": .null, "scan_nonce": .null, "scan_intake": .null, "draft_text": .null,
    "draft_reply_to_id": .null, "draft_at": .null, "unread_count": .integer(0),
    "marked_unread": .integer(0), "unread_mention": .integer(0), "mention_alerted": .integer(0),
  ]

  /// The rows of the direct chat or group `conversationId`, in the tables a new device needs to
  /// know it by, as a `contact` item carries them; nil when there is no such chat.
  func contactRow(of conversationId: String) async throws -> ContactRow? {
    let quoted = "'" + conversationId.replacingOccurrences(of: "'", with: "''") + "'"
    return try await database.readSnapshot { session in
      let direct = try session.rows(
        "SELECT participants FROM conversations WHERE id = \(quoted) AND type = 'DIRECT'")
      var people: [String] = []
      if case .text(let column)? = direct.first?["participants"] {
        people = ConversationMapper.participantIds(column).map {
          "'" + $0.replacingOccurrences(of: "'", with: "''") + "'"
        }
      }
      let conditions: [(table: String, condition: String)] = [
        ("conversations", "id = \(quoted) AND type IN ('DIRECT', 'GROUP')"),
        ("contacts", "did IN (\(people.joined(separator: ", ")))"),
        ("group_members", "group_id = \(quoted)"),
        ("conversation_avatars", "conversation_id = \(quoted)"),
      ]
      var kind: String?
      var name = ""
      var records: [String] = []
      for (table, condition) in conditions {
        let base = ExportScope.tables.first { $0.name == table }
        let spec = TableSpec(table, condition, columns: base?.columns ?? [])
        var rows: [JSONObject] = []
        try session.forEachRow(spec.selectSQL) { row in
          var carried = AndroidShape.export(table, row)
          if table == "conversations" {
            if case .text(let type)? = carried["type"] {
              kind = type == "GROUP" ? ContactRow.group : ContactRow.direct
            }
            if case .text(let display)? = carried["display_name"] { name = display }
            carried = ArchiveRow(
              carried.columns.map { column in
                guard let blank = Self.blankedChatColumns[column.name] else { return column }
                return ArchiveRow.Column(column.name, blank)
              })
          }
          rows.append(try RowCodec.encodeRow(carried))
        }
        if rows.isEmpty { continue }
        records.append(
          String(decoding: RowCodec.encodeRecord(table: table, rows: rows), as: UTF8.self))
      }
      guard let kind else { return nil }
      return ContactRow(conv: conversationId, kind: kind, name: name, data: records)
    }
  }

  // MARK: Media

  /// The attachment file names a carried row names, sorted by code unit; the order of Kotlin's
  /// `sorted()`.
  private static func attachmentFileNames(_ session: BackupSession, history: Bool) throws
    -> [String]
  {
    var seen: Set<[UInt8]> = []
    var names: [String] = []
    let sql = history ? ExportScope.historyFilesSQL : ExportScope.attachmentFilesSQL
    try session.forEachRow(sql) { row in
      guard case .text(let name)? = row.columns.first?.value else { return }
      if seen.insert(Array(name.utf8)).inserted { names.append(name) }
    }
    return names.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
  }

  /// The file `name` names, when it is a finished attachment file that exists and fits a record;
  /// never a `.part`.
  private func exportableFile(_ name: String) throws -> (url: URL, size: Int64)? {
    if Array(name.utf8).suffix(Self.partSuffix.utf8.count).elementsEqual(Self.partSuffix.utf8) {
      return nil
    }
    let url: URL
    do {
      url = try fileStore.fileFor(name)
    } catch is LocalFileNameError {
      return nil
    }
    guard
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: url.path(percentEncoded: false)),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let size = (attributes[.size] as? NSNumber)?.int64Value
    else { return nil }
    guard ArchiveWriter.fitsRecord(nameBytes: name.utf8.count, size: size) else { return nil }
    return (url, size)
  }

  // MARK: Rows

  private static func writeTable(
    writer: ArchiveWriter, session: BackupSession, scope: ExportScope, table: TableSpec,
    cancel: CancelFlag, report: () -> Void
  ) throws -> Int64 {
    var written: Int64 = 0
    var chunk: [JSONObject] = []
    var chunkBytes = 0
    func flush() throws {
      if chunk.isEmpty { return }
      try writer.writeRecord(
        type: RecordType.rows, payload: RowCodec.encodeRecord(table: table.name, rows: chunk))
      chunk = []
      chunkBytes = 0
      report()
    }
    try session.forEachRow(table.selectSQL) { row in
      try cancel.check()
      guard scope.keepRow(table, row) else { return }
      var carried = AndroidShape.export(table.name, row)
      if !table.blanked.isEmpty {
        carried = ArchiveRow(
          carried.columns.map { column in
            table.blanked.contains(column.name) ? ArchiveRow.Column(column.name, .null) : column
          })
      }
      chunk.append(try RowCodec.encodeRow(carried))
      chunkBytes += estimate(carried)
      written += 1
      if chunk.count >= maxRowsPerRecord || chunkBytes >= maxRecordBytes { try flush() }
    }
    try flush()
    return written
  }

  /// About how many bytes a row takes in its record, to cut chunks by size.
  private static func estimate(_ row: ArchiveRow) -> Int {
    row.columns.reduce(0) { total, column in
      let value =
        switch column.value {
        case .text(let text): text.utf16.count
        case .blob(let bytes): bytes.count * 4 / 3 + 16
        default: 20
        }
      return total + column.name.utf16.count + 8 + value
    }
  }

  // MARK: Records

  private static func manifest(
    scope: ExportScope, session: BackupSession, includeMedia: Bool, appVersionCode: Int,
    createdAt: Int64, deviceEpoch: Int64
  ) throws -> [UInt8] {
    var counts = JSONObject()
    for table in scope.tables { counts.put(table.name, try session.count(table.countSQL)) }
    var manifest = JSONObject()
    manifest.put("format", Int64(ArchiveHeader.currentFormat))
    manifest.put("min_reader", Int64(minReader))
    manifest.put("app_schema", Int64(BackupDatabase.appSchema))
    manifest.put("app_version_code", Int64(appVersionCode))
    manifest.put("created_at", createdAt)
    manifest.put("device_epoch", deviceEpoch)
    manifest.put("counts", counts)
    manifest.put("has_media", includeMedia)
    return try bytes(of: manifest)
  }

  private static func prefsRecord(_ prefs: BackupPrefs) throws -> [UInt8] {
    var strings = JSONObject()
    for key in sorted(prefs.strings.keys) { strings.put(key, prefs.strings[key] ?? "") }
    var longs = JSONObject()
    for key in sorted(prefs.longs.keys) { longs.put(key, prefs.longs[key] ?? 0) }
    var bools = JSONObject()
    for key in sorted(prefs.bools.keys) { bools.put(key, prefs.bools[key] ?? false) }
    var record = JSONObject()
    record.put("strings", strings)
    record.put("longs", longs)
    record.put("bools", bools)
    return try bytes(of: record)
  }

  /// The keys in code-unit order, so the record is the same every time it is written.
  private static func sorted(_ keys: some Collection<String>) -> [String] {
    keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
  }

  private static func bytes(of object: JSONObject) throws -> [UInt8] {
    guard let text = object.serialized() else { throw ArchiveWriteError.invalidArgument }
    return Array(text.utf8)
  }
}
