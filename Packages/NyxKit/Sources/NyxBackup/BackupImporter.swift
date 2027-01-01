import Darwin
import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol
import os

/// A restore that stopped for a reason the caller can act on: the port of `BackupException`.
struct BackupException: Error, Equatable {
  let failure: BackupFailure
}

/// Restores an archive onto a fresh install: the port of nyx-android's `BackupImporter`. Run it
/// after the PIN is set, so the key gate is open.
///
/// The stream is read once, in order, and nothing is trusted until its last byte has
/// authenticated:
/// - the rows go into one database transaction that stays open until the END record, so a flipped
///   byte, a cut stream or a bad row rolls every row back and none is ever visible;
/// - media is staged in a private directory and moved into place only after the commit;
/// - the navia entries and the settings are held and applied after the commit, settings last, and
///   the setup flag last of all (`UserRepository.saveOnboardingProfile`), so a half-restored
///   install never passes `isSetupComplete()`;
/// - the time of the newest message the archive held is kept (`RestoredHistory`), for the
///   ratchet's `have_until`.
///
/// Any failure before the setup flag is written undoes what was done (rows, navia keys, placed
/// files) and calls `OnboardingRepository.clearAll()`. The flag is the commit point: what fails
/// after it (clearing the onboarding data, the restore flag, the journal) is logged, never undone.
/// A refusal before the first write (a wrong passphrase, a newer archive, an install that is not
/// fresh) changes nothing and leaves the PIN setup as it was.
///
/// A device that is joining an account (`link`) holds its link pair and that pair's session, which
/// no snapshot brought: its undo leaves them.
final class BackupImporter: Sendable {
  static let journalName = "journal.txt"
  /// The size of the buffer a staged media file is copied through.
  static let copyBufferBytes = 64 * 1024
  /// A restored device epoch more than a day ahead of this clock is taken for a corrupt one.
  static let maxEpochAheadMs: Int64 = 24 * 60 * 60 * 1000

  /// The oldest `app_schema` an archive may carry: 19, the first with `messages.wire_id` and
  /// `wire_sender_id`.
  static let minAppSchema: Int32 = 19

  /// Defaults of NOT NULL columns that the schema does not declare in SQL but the app's entities
  /// carry, by table and column.
  private static let knownDefaults: [String: String] = ["conversations\u{0}status": "ACTIVE"]

  private static let historyPrefix = "history-"
  /// What a history leaves free on the disk, for its rows and for the rest of the device.
  static let spareBytes: Int64 = 64 * 1024 * 1024

  private let database: BackupDatabase
  private let navia: any NaviaEntryStore
  private let crypto: BackupCrypto
  private let fileStore: any BackupFileStore
  private let prefs: any BackupPrefsStore
  private let userRepository: any UserRepository
  private let onboarding: any OnboardingRepository
  private let deviceEpoch: any DeviceEpochRepository
  private let marker: any RestoreMarker
  private let history: any RestoredHistory
  private let stagingRoot: URL
  private let now: @Sendable () -> Int64
  private let log: NyxLog
  private let freeBytes: @Sendable (URL) -> Int64
  /// The staging directories of the histories that are being filed now.
  private let historiesUnderway = OSAllocatedUnfairLock(initialState: Set<String>())

  init(
    database: BackupDatabase,
    navia: any NaviaEntryStore,
    crypto: BackupCrypto,
    fileStore: any BackupFileStore,
    prefs: any BackupPrefsStore,
    userRepository: any UserRepository,
    onboarding: any OnboardingRepository,
    deviceEpoch: any DeviceEpochRepository,
    marker: any RestoreMarker,
    history: any RestoredHistory,
    stagingRoot: URL,
    now: @escaping @Sendable () -> Int64,
    log: NyxLog = NyxLog(.backup),
    freeBytes: @escaping @Sendable (URL) -> Int64 = BackupImporter.volumeFreeBytes
  ) {
    self.freeBytes = freeBytes
    self.database = database
    self.navia = navia
    self.crypto = crypto
    self.fileStore = fileStore
    self.prefs = prefs
    self.userRepository = userRepository
    self.onboarding = onboarding
    self.deviceEpoch = deviceEpoch
    self.marker = marker
    self.history = history
    self.stagingRoot = stagingRoot
    self.now = now
    self.log = log
  }

  /// The flag a restore sets, for the recovery that reads it.
  var restoreMarker: any RestoreMarker { marker }

  // MARK: History

  /// Files the history a main device hands over after linking: messages, reactions, recipients,
  /// previews and attachments, into a device that is already set up. `HistoryFiling` says which of
  /// them it takes, so a history filed twice changes nothing; nothing else of this device changes,
  /// and an archive that holds anything but those rows is refused whole.
  ///
  /// The database has one writer, so nothing slow is waited for while the rows hold it: the
  /// archive is first taken to a file, still encrypted, and `onTaken` says that `input` has no more
  /// to give; its files are then decrypted and put in place, and only the rows are read inside the
  /// transaction. A committed item therefore has its file, and a run that ends before the commit
  /// leaves files no row names: they all go here, or with the sweep after the next PIN where the
  /// process died.
  func restoreHistory(
    input: any ArchiveByteSource,
    source: BackupKeySource,
    cancel: CancelFlag,
    onTaken: @Sendable () -> Void = {},
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async throws -> BackupSummary {
    guard try await userRepository.isSetupComplete() else {
      throw BackupException(failure: .io(cause: "NoAccount"))
    }
    let tracking = TrackingInput(input)
    let name = Self.historyPrefix + UUID().uuidString.lowercased()
    let staging = stagingRoot.appending(path: name, directoryHint: .isDirectory)
    historiesUnderway.withLock { _ = $0.insert(name) }
    var placed: [String] = []
    let result: Result<BackupSummary, any Error>
    do {
      result = .success(
        try await fileHistory(
          tracking, staging: staging, source: source, cancel: cancel, onTaken: onTaken,
          progress: progress, placed: &placed))
    } catch {
      result = .failure(error)
    }
    if case .success = result {
      // A task of its own, so a cancelled caller does not leave the files behind
      let unused = placed
      await Task.detached { [self] in await dropUnnamed(unused) }.value
    } else {
      // No row of them was committed, and the database may be closed or gone: every file goes
      for name in placed { removeFile(name) }
    }
    for file in placed { fileStore.release(file) }
    try? FileManager.default.removeItem(at: staging)
    historiesUnderway.withLock { _ = $0.remove(name) }
    do {
      return try result.get()
    } catch {
      if error is CancellationError || cancel.isCancelled { throw CancellationError() }
      throw BackupException(failure: classify(error, tracking: tracking, source: source))
    }
  }

  private func fileHistory(
    _ tracking: TrackingInput, staging: URL, source: BackupKeySource, cancel: CancelFlag,
    onTaken: @Sendable () -> Void, progress: @escaping @Sendable (BackupProgress) -> Void,
    placed: inout [String]
  ) async throws -> BackupSummary {
    try cancel.check()
    try prepareStagingRoot()
    dropHistoriesLeftBehind()
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let archive = staging.appending(path: "archive", directoryHint: .notDirectory)
    try await Self.offPool { [self] in
      try takeWhole(tracking, into: archive, cancel: cancel) {
        progress(BackupProgress(bytes: tracking.count, records: 0))
      }
    }
    onTaken()

    let collected = Unchecked(Collected())
    let first = Unchecked(try await openHistory(archive, source: source))
    // The end of the archive is reached here, so all of it is authentic before anything is placed
    let rowRecords = try await Self.offPool {
      var rowRecords = 0
      while true {
        try cancel.check()
        switch try first.value.next() {
        case .end: return rowRecords
        case .media(let media, _, let content):
          try collected.value.stage(name: media, content: content, into: staging)
        case .data(let type, _):
          guard type == RecordType.rows else { throw ArchiveError.corrupt }
          rowRecords += 1
        }
        progress(BackupProgress(bytes: tracking.count, records: first.value.recordCount))
      }
    }
    let records = first.value.recordCount

    let named = try await database.readSnapshot { try HistoryFiling.filesNamed($0) }
    for file in collected.value.stagedNames {
      let destination = try fileStore.fileFor(file)
      if named.contains(file)
        && FileManager.default.fileExists(atPath: destination.path(percentEncoded: false))
      {
        continue
      }
      placed.append(file)
      fileStore.hold(file)
      try place(staging.appending(path: file, directoryHint: .notDirectory), at: destination)
    }

    let again = Unchecked(try await openHistory(archive, source: source))
    let time = now()
    try await database.write { session in
      let reader = again.value
      var inserter = RowInserter(session)
      var filing = try HistoryFiling(session, now: time)
      var rows: Int64 = 0
      var left = rowRecords
      // The files follow the rows, and are not read again
      while left > 0 {
        try cancel.check()
        guard case .data(_, let payload) = try reader.next() else { continue }
        let decoded = try RowCodec.decodeRecord(payload)
        guard ExportScope.historyTables.contains(where: { $0.name == decoded.table }) else {
          throw ArchiveError.corrupt
        }
        rows += try inserter.insert(.init(table: decoded.table, rows: try filing.take(decoded)))
        left -= 1
      }
      try filing.settle(files: collected.value.stagedNames)
      collected.value.rows = rows
    }
    progress(BackupProgress(bytes: tracking.count, records: records))
    return BackupSummary(
      records: records, rows: collected.value.rows,
      mediaFiles: collected.value.stagedNames.count, bytes: tracking.count)
  }

  /// Runs `work`, which blocks on a stream or a file for as long as a history takes, on a thread
  /// that is not one of the cooperative pool.
  private static func offPool<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result(catching: work))
      }
    }
  }

  /// What a history that was cut by the end of the process left in the staging directory.
  private func dropHistoriesLeftBehind() {
    let manager = FileManager.default
    let underway = historiesUnderway.withLock { $0 }
    for item
      in (try? manager.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil)) ?? []
    where item.lastPathComponent.hasPrefix(Self.historyPrefix)
      && !underway.contains(item.lastPathComponent)
    {
      try? manager.removeItem(at: item)
    }
  }

  /// Copies `input` to `archive` to its end. The stream does not say how long it is, but the files
  /// in it are needed a second time, decrypted, so it stops as soon as there is no room for as much
  /// again.
  private func takeWhole(
    _ input: TrackingInput, into archive: URL, cancel: CancelFlag, report: () -> Void
  ) throws {
    let sink = try FileArchiveSink(url: archive)
    defer { sink.cancel() }
    var buffer = [UInt8](repeating: 0, count: Self.copyBufferBytes)
    var reported: Int64 = 0
    while true {
      try cancel.check()
      if freeBytes(stagingRoot) < input.count + Self.spareBytes {
        throw FileArchiveError.system(ENOSPC)
      }
      let read = try buffer.withUnsafeMutableBytes { try input.read(into: $0) }
      if read == 0 { break }
      try buffer.withUnsafeBytes { try sink.write(UnsafeRawBufferPointer(rebasing: $0[..<read])) }
      if input.count - reported >= Int64(ReportingInput.reportEveryBytes) {
        reported = input.count
        report()
      }
    }
    // Not synced: the file is of use to this run only
  }

  private func openHistory(_ archive: URL, source: BackupKeySource) async throws -> ArchiveReader {
    let input = TrackingInput(try FileArchiveSource(url: archive, requireMagic: false))
    let opened: OpenedArchive
    do {
      opened = try await crypto.decryptingInput(from: input, source: source)
    } catch is ArchiveAuthError {
      throw ArchiveError.corrupt
    }
    let reader = ArchiveReader(input: opened.input)
    _ = try readManifest(reader)
    return reader
  }

  private func removeFile(_ name: String) {
    guard let file = try? fileStore.fileFor(name) else { return }
    try? FileManager.default.removeItem(at: file)
  }

  /// Takes back the files of a filed history that no row names: those of messages it did not take.
  private func dropUnnamed(_ names: [String]) async {
    if names.isEmpty { return }
    do {
      let named = try await database.readSnapshot { try HistoryFiling.filesNamed($0) }
      for name in names where !named.contains(name) { removeFile(name) }
    } catch {
      log.warning("Files of a history are left to the sweep: \(errorTypeName(error))")
    }
  }

  /// The free space of the volume `directory` is on.
  static func volumeFreeBytes(_ directory: URL) -> Int64 {
    let values = try? directory.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
      return important
    }
    // Unknown is not none: the writes themselves fail on a full disk
    return values?.volumeAvailableCapacity.map(Int64.init) ?? Int64.max
  }

  // MARK: Contacts

  private static let contactTables = [
    "conversations", "contacts", "group_members", "conversation_avatars",
  ]

  /// Files the chats a `contact` item carries into a device that is set up already: a chat it
  /// holds is left out, unless it was accepted since (`accepted`) or is a group we left and joined
  /// again (`rejoin`), and so is one whose rows are not those of its kind. Those two change a chat
  /// this device has, so the main device alone asks for them: it is the one that joins and pairs,
  /// for a linked device too. Each chat is written whole or not at all, and a filed one is marked
  /// as made after the link (`DeviceStore.newChats()`).
  ///
  /// - Returns: the ids of the chats filed or turned open, not of one that waits for the other
  ///   person.
  func fileContacts(_ items: [ContactRow], fromMain: Bool) async throws -> [String] {
    try await database.write { session in
      var inserter = RowInserter(session)
      var filed: [String] = []
      for item in items {
        guard let records = try? item.data.map({ try RowCodec.decodeRecord(Array($0.utf8)) }),
          Self.isOneChat(item, records)
        else { continue }
        let known = try session.exists(
          "SELECT 1 FROM conversations WHERE id = ?", [.text(item.conv)])
        try session.execute("SAVEPOINT contact_item")
        do {
          if known {
            if fromMain,
              try Self.accepted(item.conv, records, session, &inserter)
                || Self.rejoin(item.conv, records, session, &inserter)
            {
              try Self.markNew(item.conv, session)
              filed.append(item.conv)
            }
            try session.execute("RELEASE contact_item")
            continue
          }
          for record in records {
            try Self.insert(record, session, &inserter)
          }
          try Self.markNew(item.conv, session)
          try session.execute("RELEASE contact_item")
          let waits =
            records.first { $0.table == "conversations" }?.rows.first
            .flatMap { Self.stored($0["status"]) } == ConversationStatus.pending.rawValue
          if !waits { filed.append(item.conv) }
        } catch {
          try session.execute("ROLLBACK TO contact_item")
          try session.execute("RELEASE contact_item")
        }
      }
      // The main device has joined a group we are filed in: an invite to it that waits here is
      // answered
      for item in items where item.kind == ContactRow.group {
        try session.execute(
          """
          UPDATE incoming_group_invites SET status = 'ACCEPTED' \
          WHERE group_id = ? AND status IN ('PENDING', 'REVIVED') AND EXISTS \
          (SELECT 1 FROM group_members WHERE group_id = ? AND is_self = 1 AND left_at IS NULL)
          """,
          [.text(item.conv), .text(item.conv)])
      }
      return filed
    }
  }

  private static func insert(
    _ record: RowCodec.Decoded, _ session: BackupSession, _ inserter: inout RowInserter
  ) throws {
    var rows = record.rows
    if record.table == "contacts" {
      // the person may be a contact here already, under another chat
      rows = try rows.filter {
        try !session.exists("SELECT 1 FROM contacts WHERE did = ?", [$0["did"] ?? .null])
      }
    }
    _ = try inserter.insert(RowCodec.Decoded(table: record.table, rows: rows))
  }

  /// What a chat that turns active takes from the device that paired it. A pin or a mute stays.
  private static let takenWhenActive = [
    "status", "participants", "display_name", "name_rev", "has_avatar", "avatar_rev",
    "verified_via", "verified_at",
  ]

  /// A direct chat still waiting for its acceptance here, and active in `records`: it becomes
  /// active here too, with its contact and picture, as a chat made after the link.
  ///
  /// - Returns: whether it did.
  private static func accepted(
    _ id: String, _ records: [RowCodec.Decoded], _ session: BackupSession,
    _ inserter: inout RowInserter
  ) throws -> Bool {
    guard let chat = records.first(where: { $0.table == "conversations" })?.rows.first,
      stored(chat["status"]) == ConversationStatus.active.rawValue,
      chat["participants"] != nil,
      try session.exists(
        "SELECT 1 FROM conversations WHERE id = ? AND type = 'DIRECT' AND status = 'PENDING'",
        [.text(id)])
    else { return false }
    let taken = takenWhenActive.filter { chat[$0] != nil }
    try session.execute(
      "UPDATE conversations SET \(taken.map { "\($0) = ?" }.joined(separator: ", ")) WHERE id = ?",
      taken.compactMap { chat[$0] } + [.text(id)])
    for record in records where record.table == "contacts" {
      try insert(record, session, &inserter)
    }
    let pictured = try session.exists(
      "SELECT 1 FROM conversation_avatars WHERE conversation_id = ?", [.text(id)])
    for record in records where record.table == "conversation_avatars" && !pictured {
      try insert(record, session, &inserter)
    }
    return true
  }

  private static func markNew(_ id: String, _ session: BackupSession) throws {
    try session.execute(
      "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, 1)",
      [.text(DeviceStore.newChatPrefix + id)])
  }

  /// Takes the newer membership of the group `id` that `records` carry: we left the group and joined
  /// it again. Its members come in and our old messages are ours under the new group DID, as where
  /// the group was joined. The leave itself may still be on its way, by another mailbox, and is then
  /// of the earlier membership. Records of the membership we have, or of one before it, change
  /// nothing: a late item does not bring back a group we left.
  ///
  /// - Returns: whether the chat is that of the new membership now.
  private static func rejoin(
    _ id: String, _ records: [RowCodec.Decoded], _ session: BackupSession,
    _ inserter: inout RowInserter
  ) throws -> Bool {
    let known = try session.rows(
      "SELECT participants FROM conversations WHERE id = \(quoted(id)) AND type = 'GROUP'")
    let ourselves =
      known.first.flatMap { stored($0["participants"]) }
      .map(ConversationMapper.deserializeParticipants)?.filter(\.isCurrentUser) ?? []
    let joinedBefore = ourselves.map(\.joinedAt).max()
    let chat = records.first { $0.table == "conversations" }?.rows.first
    guard let members = records.first(where: { $0.table == "group_members" }),
      let ours = members.rows.first(where: {
        $0["is_self"] == .integer(1) && ($0["left_at"] ?? .null) == .null
      }),
      let ourDid = stored(ours["group_did"]), case .integer(let joinedAt)? = ours["added_at"],
      let joinedBefore, joinedAt > joinedBefore, let participants = chat?["participants"]
    else { return false }

    try session.execute(
      "DELETE FROM group_members WHERE group_id = ? AND left_at IS NULL", [.text(id)])
    for row in members.rows {
      try session.execute(
        "DELETE FROM group_members WHERE group_id = ? AND group_did = ?",
        [.text(id), row["group_did"] ?? .null])
    }
    _ = try inserter.insert(members)
    try session.execute(
      "UPDATE conversations SET status = 'ACTIVE', participants = ? WHERE id = ?",
      [participants, .text(id)])
    for old in ourselves.map(\.userId) where old != ourDid {
      try session.execute(
        """
        INSERT OR IGNORE INTO ended_group_memberships (our_group_did, group_id, reason, ended_at) \
        VALUES (?, ?, 'LEFT', ?)
        """, [.text(old), .text(id), .integer(joinedAt)])
      try session.execute(
        "UPDATE messages SET sender_id = ? WHERE conversation_id = ? AND sender_id = ?",
        [.text(ourDid), .text(id), .text(old)])
      try session.execute(
        """
        UPDATE OR IGNORE message_reactions SET reactor_did = ? WHERE reactor_did = ? \
        AND message_id IN (SELECT id FROM messages WHERE conversation_id = ?)
        """, [.text(ourDid), .text(old), .text(id)])
    }
    return true
  }

  private static func quoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
  }

  /// Whether `records` are the rows of the one chat `item` names, of its kind, and nothing else.
  private static func isOneChat(_ item: ContactRow, _ records: [RowCodec.Decoded]) -> Bool {
    let tables = records.map(\.table)
    guard Set(tables).count == tables.count, tables.allSatisfy(contactTables.contains),
      let chat = records.first(where: { $0.table == "conversations" })?.rows,
      chat.count == 1, stored(chat[0]["id"]) == item.conv
    else { return false }
    let isGroup = item.kind == ContactRow.group
    guard stored(chat[0]["type"]) == (isGroup ? "GROUP" : "DIRECT") else { return false }
    return records.allSatisfy { record in
      switch record.table {
      case "conversation_avatars":
        record.rows.allSatisfy { stored($0["conversation_id"]) == item.conv }
      case "group_members":
        isGroup && record.rows.allSatisfy { stored($0["group_id"]) == item.conv }
      case "contacts":
        !isGroup && record.rows.count <= 1
      default:
        true
      }
    }
  }

  private static func stored(_ value: RowValue?) -> String? {
    if case .text(let text)? = value { text } else { nil }
  }

  // MARK: Recovery

  /// Wipes what an interrupted restore left, if one did: the `restore_pending` flag is set and
  /// setup never completed. Removes every database row, the navia entries and media files the
  /// restore journalled before writing them, and the staging directory; then clears the flag. If
  /// the flag is set but setup completed, only the flag goes. A wipe that fails leaves the flag
  /// set, so the next call tries again. Called at the start of every restore; the onboarding flow
  /// calls it once the PIN is set (the key gate is closed before that, so it cannot run earlier).
  ///
  /// It runs in a task of its own, so a cancelled caller does not cut the wipe short.
  func recoverInterruptedRestore() async throws {
    try await recover(beforeLink: false)
  }

  private func recover(beforeLink: Bool) async throws {
    try await Task.detached { [self] in try await wipeInterrupted(beforeLink: beforeLink) }.value
  }

  private func wipeInterrupted(beforeLink: Bool) async throws {
    guard try marker.isPending() else { return }
    if try await userRepository.isSetupComplete() {
      try marker.clear()
      try? FileManager.default.removeItem(at: journalURL)
      return
    }
    if await undoJournal(beforeLink ? .linked : .all) {
      for item
        in (try? FileManager.default.contentsOfDirectory(
          at: stagingRoot, includingPropertiesForKeys: nil)) ?? []
      {
        try? FileManager.default.removeItem(at: item)
      }
      try marker.clear()
    }
  }

  // MARK: Restore

  /// Restores the archive `input` holds onto this install.
  ///
  /// - Throws: `BackupException` for a failure the caller can act on; `CancellationError` once
  ///   `cancel` is set or the task is, after what was written is undone; any other error is an
  ///   I/O failure.
  func restore(
    input: any ArchiveByteSource,
    source: BackupKeySource,
    link: Bool = false,
    cancel: CancelFlag,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async throws -> BackupSummary {
    try await recover(beforeLink: link)
    guard try await isFreshInstall() else { throw BackupException(failure: .notFreshInstall) }
    // A join taken up again after a restart opened its keys with the login, which leaves no PIN
    // here
    let pin = try await onboarding.getPin().flatMap { $0.isEmpty ? nil : $0 }
    guard pin != nil || link else {
      throw BackupException(failure: .io(cause: "PinNotSetError"))
    }

    let tracking = TrackingInput(input)
    let staging = stagingRoot.appending(
      path: "restore-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
    let collected = Unchecked(Collected())
    var writeStarted = false
    var committed = false
    defer {
      try? FileManager.default.removeItem(at: staging)
      // The Navia values are secrets: zeroed where the restore held them, however it ended
      Self.wipeNaviaValues(collected)
    }
    do {
      try cancel.check()
      let opened: OpenedArchive
      do {
        opened = try await crypto.decryptingInput(from: tracking, source: source)
      } catch is ArchiveAuthError {
        if case .passphrase = source { throw BackupException(failure: .wrongPassphrase) }
        // Header tag differs
        throw ArchiveError.corrupt
      }
      let reader = ArchiveReader(input: opened.input)
      let manifest = try readManifest(reader)
      progress(BackupProgress(bytes: tracking.count, records: reader.recordCount))

      // From here something may be written. The flag is on disk before the first write, and stays
      // until setup has completed or everything written is undone.
      writeStarted = true
      try prepareStagingRoot()
      try? FileManager.default.removeItem(at: journalURL)
      try marker.set()
      try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

      let readerBox = Unchecked(reader)
      try await database.write { [self] session in
        let reader = readerBox.value
        var inserter = RowInserter(session)
        while true {
          try cancel.check()
          let record = try reader.next()
          switch record {
          case .end:
            collected.value.newestMessageMs = try Self.newestMessageMs(session)
            try Self.applyFixUps(session, restored: collected.value.stagedNames, link: link)
            return
          case .media(let name, _, let content):
            try collected.value.stage(name: name, content: content, into: staging)
          case .data(let type, let payload):
            switch type {
            case RecordType.rows:
              collected.value.rows += try inserter.insert(RowCodec.decodeRecord(payload))
            case RecordType.navia:
              // The snapshot of a link carries no key: an entry in one is not from a main device
              if link { throw ArchiveError.corrupt }
              collected.value.navia.append(
                try NaviaRecord.decoded(
                  from: payload, allowedCategories: Set(NaviaCategory.carried)))
            case RecordType.prefs:
              collected.value.prefs = try Self.parsePrefs(payload, link: link)
            default:
              throw ArchiveError.corrupt
            }
          }
          progress(BackupProgress(bytes: tracking.count, records: reader.recordCount))
        }
      }
      committed = true

      try placeMedia(collected.value, staging: staging)
      try await importNavia(collected.value.navia)
      try history.set(collected.value.newestMessageMs)
      // Imported: nothing below reads the secrets again
      Self.wipeNaviaValues(collected)
      try await commitSettings(collected.value, manifest: manifest, link: link)
      // Setup is complete: the restore has succeeded, and nothing below may undo it. What fails
      // here is left for `recover()`, which clears a flag a completed setup left set.
      await finishRestore()
      let records = readerBox.value.recordCount
      progress(BackupProgress(bytes: tracking.count, records: records))
      Diag.event(.backupImport, (.outcome, 0))
      return BackupSummary(
        records: records, rows: collected.value.rows,
        mediaFiles: collected.value.stagedNames.count, bytes: tracking.count)
    } catch {
      let cancelled = error is CancellationError || cancel.isCancelled
      let failure = classify(error, tracking: tracking, source: source)
      if !cancelled { Diag.event(.backupImport, (.outcome, 1)) }
      if writeStarted {
        // Rows only need undoing once committed; before that the transaction rolled back. The
        // journal undoes navia keys and files, and the flag stays if any of it fails. A task of
        // its own, so a cancelled caller does not cut the undo short.
        let rows: Rows = !committed ? .none : link ? .linked : .all
        await Task.detached { [self] in await undo(rows) }.value
        // A device that is joining an account tries again from the code, with the PIN it already chose
        if link, let pin { try? await onboarding.setPin(pin) }
      }
      if cancelled { throw CancellationError() }
      throw BackupException(failure: failure)
    }
  }

  private static func wipeNaviaValues(_ collected: Unchecked<Collected>) {
    for index in collected.value.navia.indices { collected.value.navia[index].value.wipeBytes() }
  }

  /// The rows an undo takes back.
  private enum Rows: Equatable {
    case none
    /// Those a link's snapshot brought: not the link pair.
    case linked
    case all
  }

  private func undo(_ rows: Rows) async {
    let undone = await undoJournal(rows)
    do {
      try await onboarding.clearAll()
    } catch {
      log.warning("Clearing onboarding data failed: \(errorTypeName(error))")
    }
    if undone {
      do {
        try marker.clear()
      } catch {
        log.warning("Clearing the restore flag failed: \(errorTypeName(error))")
      }
    }
  }

  private func classify(
    _ error: any Error, tracking: TrackingInput, source: BackupKeySource
  ) -> BackupFailure {
    if let error = error as? BackupException { return error.failure }
    switch error {
    case ArchiveError.tooNew:
      return .newerSchema
    case is ArchiveAuthError:
      if case .passphrase = source { return .wrongPassphrase }
      return .corrupt
    case ArchiveError.corrupt, ArchiveError.cipher:
      return .corrupt
    case FileArchiveError.system(ENOSPC):
      return .noSpace
    default:
      // A row the schema refuses is a bad archive; a full disk, a failure of the source or any
      // other error is not.
      if BackupDatabase.isConstraintViolation(error) { return .corrupt }
      if databaseRefusal(in: error) is StorageUnavailableError { return .noSpace }
      return .io(error)
    }
  }

  // MARK: Journal

  private var journalURL: URL {
    stagingRoot.appending(path: Self.journalName, directoryHint: .notDirectory)
  }

  private func prepareStagingRoot() throws {
    try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
    try? stagingRoot.excludeFromBackup()
  }

  /// Appends a line to the journal and syncs it, before the write it names. Both fields are
  /// encoded as `JournalField` does: a navia or settings key comes from the archive, which may
  /// spell it with a tab or a line break, and that must stay one field of one line.
  private func journal(_ kind: String, _ a: String, _ b: String = "") throws {
    try prepareStagingRoot()
    let descriptor = open(
      journalURL.path(percentEncoded: false), O_WRONLY | O_CREAT | O_APPEND, 0o600)
    guard descriptor >= 0 else { throw FileArchiveError.system(errno) }
    defer { close(descriptor) }
    let line = Array("\(kind)\t\(JournalField.encode(a))\t\(JournalField.encode(b))\n".utf8)
    var offset = 0
    while offset < line.count {
      let written = line.withUnsafeBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return 0 }
        return Darwin.write(descriptor, base + offset, buffer.count - offset)
      }
      if written < 0 {
        if errno == EINTR { continue }
        throw FileArchiveError.system(errno)
      }
      offset += written
    }
    guard fsync(descriptor) == 0 else { throw FileArchiveError.system(errno) }
  }

  private func clearTables(_ rows: Rows) async -> Bool {
    do {
      switch rows {
      case .none: break
      case .linked:
        try await database.clear(
          tables: ExportScope.linkTables.reversed().map(\.name).filter { $0 != "own_devices" })
      case .all: try await database.clearAllTables()
      }
      return true
    } catch {
      log.warning("Clearing tables failed: \(errorTypeName(error))")
      return false
    }
  }

  /// Takes back what the journal names (and the `rows` of the database, with the restored
  /// history): navia entries, placed media files, the settings the restore wrote where there were
  /// none (`P`) and the device epoch it wrote where there was none (`E`). A navia key that is
  /// already gone counts as removed.
  /// A line with fewer than three fields, or one that does not decode, is skipped. A `P` line takes
  /// a setting back only when an archive may carry its key: the journal is not trusted to name any
  /// other. Returns whether all of it was undone; the journal stays otherwise.
  private func undoJournal(_ rows: Rows) async -> Bool {
    var ok = await clearTables(rows)
    if rows != .none {
      do {
        try history.clear()
      } catch {
        log.warning("Clearing the restored history failed: \(errorTypeName(error))")
        ok = false
      }
    }
    let file = journalURL
    if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
      let lines: [[UInt8]]
      do {
        lines = Self.split(Array(try Data(contentsOf: file)), on: UInt8(ascii: "\n"))
          .filter { !$0.isEmpty }
      } catch {
        log.warning("Reading the restore journal failed: \(errorTypeName(error))")
        return false
      }
      for line in lines {
        let parts = Self.split(line, on: UInt8(ascii: "\t")).map {
          String(decoding: $0, as: UTF8.self)
        }
        if parts.count < 3 { continue }
        // A line cut short by a crash mid-write, its write never begun, does not decode
        guard let first = JournalField.decode(parts[1]), let second = JournalField.decode(parts[2])
        else { continue }
        do {
          switch parts[0] {
          case "N":
            try await navia.remove(category: first, key: second)
          case "F":
            try? FileManager.default.removeItem(at: try fileStore.fileFor(first))
          case "P":
            // A setting the restore wrote where there was none: a mediator DID of the archive's
            // phone would otherwise outlive the undo and name this install's mediator wrongly.
            if Self.isCarriedKey(first) { try await prefs.remove(keys: [first]) }
          case "E":
            try deviceEpoch.clear()
          default:
            break
          }
        } catch {
          if isMissingNaviaEntry(error) { continue }
          log.warning("Undoing a restore step failed: \(errorTypeName(error))")
          ok = false
        }
      }
    }
    if ok { try? FileManager.default.removeItem(at: file) }
    return ok
  }

  private static func isCarriedKey(_ key: String) -> Bool {
    BackupPrefKeys.isCarriedString(key) || BackupPrefKeys.isCarriedLong(key)
      || BackupPrefKeys.isCarriedBool(key)
  }

  /// `bytes` cut at every `separator`, empty parts kept: Kotlin's `split`.
  private static func split(_ bytes: [UInt8], on separator: UInt8) -> [[UInt8]] {
    bytes.split(separator: separator, omittingEmptySubsequences: false).map(Array.init)
  }

  // MARK: Checks

  private func isFreshInstall() async throws -> Bool {
    if try await userRepository.isSetupComplete() { return false }
    let empty = try await database.readSnapshot { session in
      try session.count("SELECT COUNT(*) FROM conversations") == 0
        && session.count("SELECT COUNT(*) FROM contacts") == 0
    }
    return empty
  }

  private struct Manifest {
    let minReader: Int32
    let appSchema: Int32
    let deviceEpoch: Int64
  }

  /// Reads and checks the first record, which must be the manifest.
  private func readManifest(_ reader: ArchiveReader) throws -> Manifest {
    // The key-check tag already passed, so a segment that fails now is damaged, not a wrong key.
    guard case .data(let type, let payload) = try reader.next(), type == RecordType.manifest else {
      throw ArchiveError.corrupt
    }
    let manifest: Manifest
    do {
      let object = try JSONObject(parsing: String(decoding: payload, as: UTF8.self))
      manifest = Manifest(
        minReader: try object.androidInt("min_reader"),
        appSchema: try object.androidInt("app_schema"),
        deviceEpoch: object.optLong("device_epoch", fallback: 0))
    } catch {
      throw ArchiveError.corrupt
    }
    if manifest.minReader > Int32(BackupExporter.minReader)
      || manifest.appSchema > Int32(BackupDatabase.appSchema)
    {
      throw ArchiveError.tooNew
    }
    if manifest.appSchema < 1 { throw ArchiveError.corrupt }
    // Schema 19 is the first with messages.wire_id and wire_sender_id. An older archive has none to
    // read, and the column would be filled with an empty id, which either fails on the unique
    // (wire_sender_id, wire_id) index or stores a message nothing can name. Nothing is live, so
    // older archives are not read.
    if manifest.appSchema < Self.minAppSchema { throw ArchiveError.corrupt }
    return manifest
  }

  // MARK: Collected

  /// What the stream gave that is applied after the rows commit.
  private final class Collected {
    var rows: Int64 = 0
    var newestMessageMs: Int64 = 0
    var navia: [NaviaRecord] = []
    var prefs = BackupPrefs()
    var stagedNames: [String] = []
    private var seen: Set<[UInt8]> = []

    /// Stages the media file `name` under `staging`.
    func stage(name: String, content: any ArchiveInput, into staging: URL) throws {
      guard BackupImporter.isMediaName(name) else { throw ArchiveError.corrupt }
      guard seen.insert(Array(name.utf8)).inserted else { throw ArchiveError.corrupt }
      stagedNames.append(name)
      try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
      let sink = try FileArchiveSink(
        url: staging.appending(path: name, directoryHint: .notDirectory))
      var buffer = [UInt8](repeating: 0, count: BackupImporter.copyBufferBytes)
      do {
        while true {
          let read = try buffer.withUnsafeMutableBytes { try content.read(into: $0) }
          if read == 0 { break }
          try buffer.withUnsafeBytes {
            try sink.write(UnsafeRawBufferPointer(rebasing: $0[..<read]))
          }
        }
        try sink.close()
      } catch {
        sink.cancel()
        throw error
      }
    }
  }

  /// `^[A-Za-z0-9_-]{1,64}\.nyxb$`: a name no path can hide in.
  static func isMediaName(_ name: String) -> Bool {
    let bytes = Array(name.utf8)
    let suffix = Array(".nyxb".utf8)
    guard bytes.count > suffix.count, bytes.suffix(suffix.count).elementsEqual(suffix) else {
      return false
    }
    let stem = bytes.dropLast(suffix.count)
    return (1...64).contains(stem.count)
      && stem.allSatisfy { byte in
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
          || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
          || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "_")
          || byte == UInt8(ascii: "-")
      }
  }

  // MARK: Settings records

  private static func parsePrefs(_ payload: [UInt8], link: Bool = false) throws -> BackupPrefs {
    let object: JSONObject
    do {
      object = try JSONObject(parsing: String(decoding: payload, as: UTF8.self))
    } catch {
      throw ArchiveError.corrupt
    }
    var prefs = BackupPrefs()
    if let strings = object.optJSONObject("strings") {
      for key in strings.keys { prefs.strings[key] = try strings.androidString(key) }
    }
    if let longs = object.optJSONObject("longs") {
      for key in longs.keys { prefs.longs[key] = try longs.androidLong(key) }
    }
    if let bools = object.optJSONObject("bools") {
      for key in bools.keys { prefs.bools[key] = try bools.androidBoolean(key) }
    }
    if link {
      // This device keeps its own mediator account and its own privacy level
      for key in prefs.strings.keys
      where BackupPrefKeys.same(key, BackupPrefKeys.mediatorDid)
        || BackupPrefKeys.same(key, BackupPrefKeys.privacyLevel)
      {
        prefs.strings[key] = nil
      }
    }
    return BackupPrefKeys.filter(prefs)
  }

  // MARK: Fix-ups

  /// The time of the newest message the archive held, `0` when it held none: what a peer is told to
  /// resend from. A scheduled message is not one yet, its time is still to come; one still sending
  /// had not left, so it says nothing of what the peer sent since. Read before `applyFixUps` turns
  /// `SENDING` into `FAILED`.
  private static func newestMessageMs(_ session: BackupSession) throws -> Int64 {
    try session.count(
      "SELECT MAX(timestamp) FROM messages WHERE status NOT IN ('SCHEDULED', 'SENDING')")
  }

  /// Settles what a restore cannot carry over, inside the same transaction as the rows:
  /// - `SENDING` becomes `FAILED`, for messages and for their recipients, and so does
  ///   `AWAITING_SESSION` (the sessions it waited for are not carried);
  /// - an unfinished item (`PREPARING`, `ENCRYPTED`, `UPLOADING`) whose file did not arrive is
  ///   dropped and its message fails; one whose file did arrive is kept, an upload starting over;
  /// - a download in progress starts over, and a finished received one whose file did not arrive
  ///   can be fetched again; one with no blob id (a note to self keeps its items on this device
  ///   only) has nothing to fetch and ends `EXPIRED`.
  /// - every mailbox counts one more restore (`gen`), so the mediator closes the phone the backup
  ///   came from; a device being linked has only the mailbox of its own link pair.
  private static func applyFixUps(_ session: BackupSession, restored: [String], link: Bool) throws {
    let failed = RowValue.text(MessageStatus.failed.rawValue)
    let sending = RowValue.text(MessageStatus.sending.rawValue)
    try session.execute("UPDATE messages SET status = ? WHERE status = ?", [failed, sending])
    try session.execute(
      "UPDATE message_recipients SET status = ? WHERE status = ?", [failed, sending])
    if !link { try session.execute("UPDATE mailboxes SET gen = gen + 1") }
    // A copy that waited for a session waited on a session this device no longer has
    try session.execute(
      "UPDATE message_recipients SET status = ? WHERE status = ?",
      [failed, .text(MessageRecipientStatus.awaitingSession.rawValue)])

    struct Item {
      let id: String
      let messageId: String
      let state: String
      let file: String?
      let hasBlob: Bool
    }
    var items: [Item] = []
    try session.forEachRow(
      "SELECT id, message_id, transfer_state, local_file, blob_id FROM attachments"
    ) { row in
      let values = row.columns.map(\.value)
      items.append(
        Item(
          id: text(values[0]) ?? "", messageId: text(values[1]) ?? "",
          state: text(values[2]) ?? "", file: text(values[3]), hasBlob: text(values[4]) != nil))
    }
    let restoredNames = Set(restored.map { Array($0.utf8) })
    for item in items {
      let hasFile = item.file.map { restoredNames.contains(Array($0.utf8)) } ?? false
      switch item.state {
      case "PREPARING", "ENCRYPTED", "UPLOADING":
        if !hasFile {
          try session.execute("DELETE FROM attachments WHERE id = ?", [.text(item.id)])
          try session.execute(
            "UPDATE messages SET status = ? WHERE id = ?", [failed, .text(item.messageId)])
        } else if item.state == "UPLOADING" {
          try session.execute(
            "UPDATE attachments SET transfer_state = 'ENCRYPTED', transferred_bytes = 0, upload_url = NULL WHERE id = ?",
            [.text(item.id)])
        }
      case "DOWNLOADING":
        try session.execute(
          "UPDATE attachments SET transfer_state = 'REMOTE', transferred_bytes = 0, local_file = NULL WHERE id = ?",
          [.text(item.id)])
      case "AVAILABLE":
        if !hasFile {
          try session.execute(
            "UPDATE attachments SET transfer_state = ?, transferred_bytes = 0, local_file = NULL WHERE id = ?",
            [.text(item.hasBlob ? "REMOTE" : "EXPIRED"), .text(item.id)])
        }
      default:
        break
      }
    }
  }

  /// A column's text as `Cursor.getString` gives it; nil for null.
  private static func text(_ value: RowValue) -> String? {
    switch value {
    case .null: nil
    case .text(let text): text
    case .integer(let number): String(number)
    case .real(let number): String(number)
    case .blob: nil
    }
  }

  // MARK: After the commit

  private func placeMedia(_ collected: Collected, staging: URL) throws {
    for name in collected.stagedNames {
      let destination = try fileStore.fileFor(name)
      try journal("F", name)
      try place(staging.appending(path: name, directoryHint: .notDirectory), at: destination)
    }
  }

  private func place(_ from: URL, at destination: URL) throws {
    let manager = FileManager.default
    try? manager.removeItem(at: destination)
    do {
      try manager.moveItem(at: from, to: destination)
    } catch {
      try manager.copyItem(at: from, to: destination)
      try? manager.removeItem(at: from)
    }
  }

  private func importNavia(_ items: [NaviaRecord]) async throws {
    for category in NaviaCategory.carried {
      let entries = items.filter { $0.category == category }
      if entries.isEmpty { continue }
      for entry in entries { try journal("N", category, entry.key) }
      try await navia.importEntries(
        category: category, entries: entries.map { NaviaRawEntry(key: $0.key, value: $0.value) })
    }
  }

  /// `max(now, archived + 1)`, unless the archived epoch is absurd (more than a day ahead, or at
  /// the top of the range).
  private func restoredEpoch(_ archived: Int64) -> Int64 {
    let current = now()
    if archived >= Int64.max || archived > current &+ Self.maxEpochAheadMs { return current }
    return max(current, archived + 1)
  }

  private func commitSettings(_ collected: Collected, manifest: Manifest, link: Bool) async throws {
    let carried = collected.prefs
    guard
      let displayName = carried.strings[BackupPrefKeys.displayName],
      !AndroidText.isBlank(displayName)
    else { throw ArchiveError.corrupt }
    let held = try await prefs.read()
    // The new phone has no enrolled biometric key; the user turns it on again.
    var written = carried
    written.bools[BackupPrefKeys.biometrics] = false
    if link {
      for key in BackupPrefKeys.askedInSetup where held.strings[key] != nil {
        written.strings[key] = nil
      }
    }
    // What the writes below add where there was nothing is journalled first, so an undo or a
    // recovery before the setup flag takes it back. A value that was there stays, overwritten.
    try journalNewSettings(written, held: held)
    try await prefs.write(written)
    if try deviceEpoch.get() == nil { try journal("E", "") }
    try deviceEpoch.set(restoredEpoch(manifest.deviceEpoch))
    // The marker: saves the profile and sets the setup flag, last of all.
    try await userRepository.saveOnboardingProfile(
      displayName: displayName, avatar: carried.strings[BackupPrefKeys.avatar],
      biometricsEnabled: false)
  }

  /// Journals the key of each setting of `written` that the store holds no value for yet (`held`),
  /// as `write` names it (the profile's display name and avatar are the profile's, not written).
  private func journalNewSettings(_ written: BackupPrefs, held: BackupPrefs) throws {
    var keys: [String] = []
    for key in written.strings.keys
    where !BackupPrefKeys.same(key, BackupPrefKeys.displayName)
      && !BackupPrefKeys.same(key, BackupPrefKeys.avatar) && held.strings[key] == nil
    {
      keys.append(key)
    }
    keys += written.longs.keys.filter { held.longs[$0] == nil }
    keys += written.bools.keys.filter { held.bools[$0] == nil }
    for key in keys.sorted() { try journal("P", key) }
  }

  /// The housekeeping after the setup flag: the onboarding data, the restore flag and the journal.
  /// A step that fails is logged and the others still run.
  private func finishRestore() async {
    do {
      try await onboarding.clearAll()
    } catch {
      log.warning("Clearing onboarding data failed: \(errorTypeName(error))")
    }
    do {
      try marker.clear()
    } catch {
      log.warning("Clearing the restore flag failed: \(errorTypeName(error))")
    }
    try? FileManager.default.removeItem(at: journalURL)
  }

  // MARK: Rows

  /// Inserts decoded rows through prepared statements, so a row's values are never put in a log
  /// line.
  private struct RowInserter {
    private let session: BackupSession
    private var columns: [String: [BackupColumn]] = [:]

    init(_ session: BackupSession) {
      self.session = session
    }

    /// The number of rows written.
    mutating func insert(_ decoded: RowCodec.Decoded) throws -> Int64 {
      // The table is named by the allow-list, never by the archive's text
      guard
        let table = ExportScope.tables.first(where: {
          $0.name.utf8.elementsEqual(decoded.table.utf8)
        })?
        .name
      else { return 0 }
      if columns[table] == nil { columns[table] = try session.columns(of: table) }
      let known = columns[table] ?? []
      var count: Int64 = 0
      for archived in decoded.rows {
        let row = try AndroidShape.restore(table, archived)
        let used = known.filter { row[$0.name] != nil || ($0.notNull && !$0.hasDefault) }
        var values: [RowValue] = []
        for column in used {
          let value = row[column.name] ?? Self.zero(of: column, in: table)
          if case .null = value, column.notNull { throw ArchiveError.corrupt }
          values.append(value)
        }
        try session.insert(into: table, columns: used.map(\.name), values: values)
        try AndroidShape.afterInsert(table, archived, session)
        count += 1
      }
      return count
    }

    /// What a column an older archive lacks gets: the default in `knownDefaults`, else the type's
    /// zero.
    private static func zero(of column: BackupColumn, in table: String) -> RowValue {
      if let value = BackupImporter.knownDefaults["\(table)\u{0}\(column.name)"] {
        return .text(value)
      }
      switch column.type.uppercased() {
      case "INTEGER": return .integer(0)
      case "BLOB": return .blob([])
      default: return .text("")
      }
    }
  }
}
