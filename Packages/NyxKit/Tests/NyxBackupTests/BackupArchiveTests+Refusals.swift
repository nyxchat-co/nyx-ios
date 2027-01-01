import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxProtocol
import Testing
import os

@testable import NyxBackup
@testable import NyxPersistence

/// The tests of `BackupArchiveTests` on refusals and failures: nothing is kept; the history the ratchet's have_until names; iOS only; helpers.
extension BackupArchiveTests {
  // MARK: Refusals and failures: nothing is kept

  @Test("should fail a flipped byte before any row is visible")
  func flippedByteAfterRows() async throws {
    try await Seed.populate(source, whistle: true)
    Seed.naviaStore(source, whistle: true)
    // Media makes the archive span several segments, so the flip lands after every row record was
    // read and inserted: the rows are in the open transaction when the stream fails
    try source.file("11111111-1111.nyxb", [UInt8](repeating: 1, count: 3_000_000))
    var bytes = try await source.backup()
    bytes[bytes.count - 5] ^= 0x20

    #expect(try await target.restoreFailure(bytes) == .corrupt)

    try await assertNothingKept()
    #expect(target.onboarding.clearAllCalls == 1)
  }

  @Test("a linked device gets no pair secret of a chat, and a restored phone gets them all")
  func pairSecretsStayOnTheMainDevice() async throws {
    try await Seed.populate(source, whistle: false)
    try await source.backupDatabase.write { session in
      try session.execute("UPDATE conversations SET pair_secret = 'secret'")
    }
    let linked = try BackupKit()
    defer { linked.close() }
    let snapshot = MemorySink()
    _ = try await source.exporter().export(
      output: snapshot, source: BackupKit.key(), includeMedia: false, link: true,
      cancel: CancelFlag(), progress: { _ in })

    _ = try await linked.importer().restore(
      input: MemorySource(snapshot.bytes), source: BackupKit.key(), link: true,
      cancel: CancelFlag(), progress: { _ in })
    try await target.restore(try await source.backup())

    let onLinked = try await linked.dump("conversations").map { $0["pair_secret"] }
    let onRestored = try await target.dump("conversations").map { $0["pair_secret"] }
    #expect(onLinked == [.null, .null])
    #expect(onRestored == [.text("secret"), .text("secret")])
  }

  @Test("a link that fails keeps the PIN for the next try")
  func failedLinkKeepsThePin() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()

    // A link snapshot holds no navia entry, so this archive fails once the write has started
    await #expect(throws: BackupException.self) {
      try await target.importer().restore(
        input: MemorySource(bytes), source: BackupKit.key(), link: true, cancel: CancelFlag(),
        progress: { _ in })
    }

    #expect(target.onboarding.clearAllCalls == 1)
    #expect(target.onboarding.pin == "pin-record")
  }

  @Test(
    "a link is restored with no PIN beside it, and leaves the generation of a mailbox as it was")
  func linkAfterARestartNeedsNoPin() async throws {
    // The mailbox of the link pair, which this device made for itself
    try await target.put(
      "mailboxes", ["did": "did:peer:mailbox", "wake_key": .blob([1]), "state": "LIVE", "gen": 3])
    let snapshot = try await linkSnapshot()
    target.onboarding.pin = nil

    _ = try await target.importer().restore(
      input: MemorySource(snapshot), source: BackupKit.key(), link: true, cancel: CancelFlag(),
      progress: { _ in })

    #expect(try await target.dump("mailboxes").map { $0["gen"] } == [.integer(3)])
  }

  @Test("a link leaves the language and the look the setup stored, a restore takes the archive's")
  func linkKeepsTheAnswersOfTheSetup() async throws {
    source.prefs.current.strings["theme_mode"] = "LIGHT"
    let snapshot = try await linkSnapshot()
    let archive = try await source.backup()
    func written(
      _ bytes: [UInt8], link: Bool, held: [String: String]
    ) async throws -> [String: String] {
      let kit = try BackupKit(prefs: BackupPrefs(strings: held))
      defer { kit.close() }
      _ = try await kit.importer().restore(
        input: MemorySource(bytes), source: BackupKit.key(), link: link, cancel: CancelFlag(),
        progress: { _ in })
      return try #require(kit.prefs.written).strings
    }
    let held = ["language_code": "de", "theme_mode": "DARK", "voice_playback_speed": "2.0"]

    let answered = try await written(snapshot, link: true, held: held)
    let fresh = try await written(snapshot, link: true, held: [:])
    let restored = try await written(archive, link: false, held: held)

    #expect(answered["language_code"] == nil && answered["theme_mode"] == nil)
    #expect(answered["voice_playback_speed"] == "1.5")
    #expect([fresh["language_code"], fresh["theme_mode"]] == ["sr", "LIGHT"])
    #expect([restored["language_code"], restored["theme_mode"]] == ["sr", "LIGHT"])
  }

  @Test("what a broken off link left goes before the next one, and the link pair stays")
  func interruptedLinkKeepsThePair() async throws {
    try await target.put(
      "own_devices",
      [
        "id": "main", "name": "Phone", "platform": "ios", "main": true, "link_our_did": "o",
        "link_peer_did": "p",
      ])
    try await target.put(
      "contacts", ["id": "half", "display_name": "Half", "did": "did:peer:half"])
    try target.marker.set()

    _ = try await target.importer().restore(
      input: MemorySource(try await linkSnapshot()), source: BackupKit.key(), link: true,
      cancel: CancelFlag(), progress: { _ in })

    #expect(try await target.count("own_devices") == 1)
    #expect(try await target.dump("contacts").map { $0["id"] } == [.text("contact-bob")])
  }

  @Test("a restore that a launch finds cut off takes the link pair with the rest")
  func interruptedRestoreAtLaunchTakesEverything() async throws {
    try await target.put(
      "own_devices",
      [
        "id": "main", "name": "Phone", "platform": "ios", "main": true, "link_our_did": "o",
        "link_peer_did": "p",
      ])
    try target.marker.set()

    try await target.importer().recoverInterruptedRestore()

    #expect(try await target.count("own_devices") == 0)
  }

  private func linkSnapshot() async throws -> [UInt8] {
    try await Seed.populate(source, whistle: false)
    let snapshot = MemorySink()
    _ = try await source.exporter().export(
      output: snapshot, source: BackupKit.key(), includeMedia: false, link: true,
      cancel: CancelFlag(), progress: { _ in })
    return snapshot.bytes
  }

  @Test("should fail a flipped byte in the middle of the stream")
  func flippedByteInTheMiddle() async throws {
    try await Seed.populate(source, whistle: false)
    var bytes = try await source.backup()
    bytes[bytes.count / 2] ^= 0x01

    let failure = try await target.restoreFailure(bytes)

    #expect(failure == .corrupt || failure == .wrongPassphrase)
    try await assertNothingKept()
  }

  @Test("should fail a truncated stream before any row is visible")
  func truncatedStreams() async throws {
    try await Seed.populate(source, whistle: true)
    let bytes = try await source.backup()

    for cut in [
      bytes.count - 1, bytes.count - 40, bytes.count / 2, ArchiveHeader.size + 10,
      ArchiveHeader.size, 30, 0,
    ] {
      let kit = try BackupKit()
      defer { kit.close() }
      let failure = try await kit.restoreFailure(Array(bytes[0..<cut]))
      #expect(failure == .corrupt || failure == .wrongPassphrase, "cut \(cut) gave \(failure)")
      try await assertNothingKept(kit)
    }
  }

  @Test("should fail a truncation at a segment boundary")
  func truncationAtSegmentBoundary() async throws {
    try await Seed.populate(source, whistle: false)
    try source.file("11111111-1111.nyxb", [UInt8](repeating: 1, count: 3_000_000))
    let bytes = try await source.backup()

    let failure = try await target.restoreFailure(
      Array(bytes[0..<(ArchiveHeader.size + 2 * 1024 * 1024)]))

    #expect(failure == .corrupt)
    try await assertNothingKept()
  }

  @Test("should refuse a wrong passphrase and leave the PIN setup alone")
  func refusesWrongPassphrase() async throws {
    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()

    #expect(
      try await target.restoreFailure(bytes, key: BackupKit.key("not it")) == .wrongPassphrase)

    try await assertNothingKept()
    #expect(target.onboarding.clearAllCalls == 0)
    #expect(target.onboarding.pin != nil)
  }

  @Test("should refuse an archive from a newer schema, telling the caller to update")
  func refusesNewerSchema() async throws {
    let newer = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array("{\"min_reader\":1,\"app_schema\":\(BackupDatabase.appSchema + 1)}".utf8))
      try writer.writeRecord(
        type: RecordType.prefs, payload: Array("{\"strings\":{\"display_name\":\"A\"}}".utf8))
    }

    #expect(try await target.restoreFailure(newer) == .newerSchema)

    try await assertNothingKept()
    #expect(target.onboarding.clearAllCalls == 0)
  }

  @Test("should refuse an archive whose minimum reader is newer")
  func refusesNewerMinimumReader() async throws {
    let newer = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array("{\"min_reader\":2,\"app_schema\":\(BackupDatabase.appSchema)}".utf8))
    }
    #expect(try await target.restoreFailure(newer) == .newerSchema)
  }

  @Test(
    "should refuse an archive of a schema older than the one that keys a message by its wire id")
  func refusesAnArchiveBeforeTheWireId() async throws {
    let old = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array(
          "{\"min_reader\":1,\"app_schema\":\(BackupImporter.minAppSchema - 1)}".utf8))
      try writer.writeRecord(
        type: RecordType.prefs, payload: Array("{\"strings\":{\"display_name\":\"A\"}}".utf8))
    }

    #expect(try await target.restoreFailure(old) == .corrupt)
    try await assertNothingKept()
  }

  @Test("should refuse to restore into an install that is not fresh")
  func refusesNonFreshInstall() async throws {
    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()

    target.users.setupComplete = true
    #expect(try await target.restoreFailure(bytes) == .notFreshInstall)

    target.users.setupComplete = false
    try await target.put("contacts", ["id": "x", "display_name": "x", "did": "did:peer:x"])
    #expect(try await target.restoreFailure(bytes) == .notFreshInstall)
    #expect(try await target.count("contacts") == 1)
    #expect(target.onboarding.clearAllCalls == 0)
  }

  @Test("should refuse to restore before the PIN is set up", arguments: [nil, ""] as [String?])
  func refusesWithoutPin(pin: String?) async throws {
    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()

    target.onboarding.pin = pin

    #expect(try await target.restoreFailure(bytes) == .io(cause: "PinNotSetError"))
    try await assertNothingKept()
    #expect(!target.marker.pending)
  }

  @Test("should roll everything back when a late step fails, and never pass the setup check")
  func rollsBackOnLateFailure() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    // The new phone already holds one of the keys: the navia import fails after the rows committed
    target.navia.put("secret", "did:peer:bob#key-1", "x")
    target.navia.put("secret", "did:peer:me-g#key-1", "already here")

    let failure = try await target.restoreFailure(bytes)

    guard case .io = failure else {
      Issue.record("expected an I/O failure, got \(failure)")
      return
    }
    for table in BackupKit.allTables { #expect(try await target.count(table) == 0) }
    #expect(!target.users.setupComplete)
    #expect(target.attachmentFiles().isEmpty)
    #expect(target.onboarding.clearAllCalls == 1)
    #expect(target.epoch.value == nil)
    #expect(!target.navia.keys("secret").contains("\(Seed.me)#key-1"))
  }

  @Test("should take back the settings and the epoch it wrote when the setup flag is not written")
  func undoesTheSettingsBeforeTheFlag() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    // The settings and the epoch are written, and saving the profile, which sets the flag, fails
    target.users.failSave = true

    await #expect(throws: BackupException.self) { try await target.restore(bytes) }

    // The archive's phone's mediator DID and the epoch do not outlive the undo
    #expect(target.prefs.removed.contains("my_did_for_mediator"))
    #expect(target.prefs.removed.contains("language_code"))
    #expect(!target.prefs.removed.contains("display_name"))
    #expect(!target.prefs.removed.contains("avatar"))
    try await assertNothingKept()
    #expect(!target.marker.pending)
  }

  @Test("should take back the settings and the epoch of a restore that died, at the next start")
  func recoversTheSettingsBeforeTheFlag() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    // The undo cannot reach the settings, as when the process dies: the flag stays, with the
    // journal
    target.users.failSave = true
    target.prefs.failRemove = true
    target.epoch.failClear = true
    await #expect(throws: BackupException.self) { try await target.restore(bytes) }
    #expect(target.marker.pending)
    #expect(target.prefs.written != nil)
    #expect(target.epoch.value != nil)
    target.prefs.failRemove = false
    target.epoch.failClear = false

    try await target.importer().recoverInterruptedRestore()

    #expect(!target.marker.pending)
    try await assertNothingKept()
  }

  @Test("should keep a setting that was there before the restore, overwritten")
  func keepsASettingThatWasThere() async throws {
    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()
    target.prefs.current = BackupPrefs(strings: ["language_code": "de"])
    target.users.failSave = true

    await #expect(throws: BackupException.self) { try await target.restore(bytes) }

    #expect(!target.prefs.removed.contains("language_code"))
    #expect(target.prefs.removed.contains("my_did_for_mediator"))
  }

  // MARK: The history the ratchet's have_until names

  func historyConversation() async throws {
    try await source.put(
      "conversations",
      [
        "id": "c-history", "display_name": "History",
        "participants": BackupKit.participants("did:peer:me-h", "did:peer:peer-h"),
        "unread_count": 0, "is_pinned": false, "muted_until": nil, "timestamp": 1,
        "type": "DIRECT", "status": "ACTIVE",
      ])
  }

  func historyMessage(_ id: String, timestamp: Int64, status: String) async throws {
    try await source.put(
      "messages",
      [
        "id": .text(id), "wire_id": .text(id), "conversation_id": "c-history",
        "sender_id": "did:peer:me-h", "wire_sender_id": "did:peer:me-h", "content": .text(id),
        "timestamp": .integer(timestamp), "status": .text(status), "type": "TEXT",
      ])
  }

  @Test(
    "should keep the time of the newest message the archive held, not counting a scheduled one or one still sending"
  )
  func keepsTheTimeOfTheNewestMessage() async throws {
    try await historyConversation()
    try await historyMessage("held", timestamp: 2_000, status: "SENT")
    try await historyMessage("sending", timestamp: 9_000, status: "SENDING")
    try await historyMessage("scheduled", timestamp: 99_000, status: "SCHEDULED")

    try await target.restore(try await source.backup())

    #expect(target.history.value == 2_000)
  }

  @Test("should keep zero, not nothing, when the archive held no message")
  func keepsZeroWhenTheArchiveHeldNoMessage() async throws {
    try await target.restore(try await source.backup())

    #expect(target.history.value == 0)
  }

  @Test(
    "should not keep the history when the restore is undone, or when a restore that died is wiped")
  func dropsTheHistoryWithAnUndoneRestore() async throws {
    try await historyConversation()
    try await historyMessage("held", timestamp: 2_000, status: "SENT")
    let bytes = try await source.backup()
    target.users.failSave = true

    _ = try await target.restoreFailure(bytes)
    #expect(target.history.value == nil)

    // The undo cannot reach it, as when the process dies: the next start takes it back
    target.onboarding.pin = "pin-record"
    target.users.failSave = true
    target.history.failClear = true
    _ = try await target.restoreFailure(bytes)
    #expect(target.history.value == 2_000)
    target.history.failClear = false
    try await target.importer().recoverInterruptedRestore()
    #expect(target.history.value == nil)
    #expect(!target.marker.pending)
  }

  @Test("a restore that finds no space says so and keeps nothing")
  func fullDiskFailsTheRestore() async throws {
    try await Seed.populate(source, whistle: false)
    try await source.put(
      "contacts",
      [
        "id": "long", "display_name": .text(String(repeating: "x", count: 100_000)),
        "did": "did:peer:long",
      ])
    let bytes = try await source.backup()
    // SQLite takes no page beyond the ones the empty database has
    _ = try await target.backupDatabase.write { try $0.rows("PRAGMA max_page_count = 1").count }

    #expect(try await target.restoreFailure(bytes) == .noSpace)
    try await assertNothingKept()
  }

  @Test("a restore whose history cannot be written fails and undoes what it did")
  func historyThatCannotBeWrittenFailsTheRestore() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    target.history.failSet = true

    let failure = try await target.restoreFailure(bytes)

    guard case .io = failure else {
      Issue.record("expected an io failure, got \(failure)")
      return
    }
    try await assertNothingKept()
    #expect(!target.marker.pending)
  }

  @Test(
    "a restore whose history cannot be taken back leaves its flag, so the next start tries again")
  func historyThatCannotBeClearedKeepsTheFlag() async throws {
    try await historyConversation()
    try await historyMessage("held", timestamp: 2_000, status: "SENT")
    let bytes = try await source.backup()
    target.users.failSave = true
    target.history.failClear = true

    _ = try await target.restoreFailure(bytes)

    #expect(target.marker.pending)
  }

  @Test("should keep the epoch that was there before the restore, overwritten")
  func keepsTheEpochThatWasThere() async throws {
    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()
    target.epoch.value = 1_700_000_000_000
    target.users.failSave = true

    await #expect(throws: BackupException.self) { try await target.restore(bytes) }

    #expect(target.epoch.value != nil)
  }

  @Test("should journal a settings key the archive spells with a line break as that one key")
  func journalsASettingsKeyWithALineBreak() async throws {
    // The key as the archive's JSON spells it (escapes), and as the settings read it
    let keyInJson = "auto_download_rule_x\\nN\\tsecret\\tdid:peer:me#key-1"
    let key = "auto_download_rule_x\nN\tsecret\tdid:peer:me#key-1"
    let hostile = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array(
          "{\"min_reader\":1,\"app_schema\":\(BackupDatabase.appSchema),\"device_epoch\":0}".utf8))
      try writer.writeRecord(
        type: RecordType.prefs,
        payload: Array("{\"strings\":{\"display_name\":\"A\",\"\(keyInJson)\":\"v\"}}".utf8))
    }
    target.users.failSave = true

    await #expect(throws: BackupException.self) { try await target.restore(hostile) }

    // One settings key, whole: it did not become a journal line of its own for the navia store
    #expect(target.prefs.removed.contains(key))
    #expect(target.navia.removed.isEmpty)
    #expect(!target.marker.pending)
  }

  @Test("should journal a navia key the archive spells with a line break as that one key")
  func journalsANaviaKeyWithALineBreak() async throws {
    let key = "x\nP\tdirectory_min_version"
    let record = try NaviaRecord(category: "secret", key: key, value: Array("v".utf8)).encoded()
    let hostile = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array(
          "{\"min_reader\":1,\"app_schema\":\(BackupDatabase.appSchema),\"device_epoch\":0}".utf8))
      try writer.writeRecord(type: RecordType.navia, payload: record)
      try writer.writeRecord(
        type: RecordType.prefs, payload: Array("{\"strings\":{\"display_name\":\"A\"}}".utf8))
    }
    target.users.failSave = true

    await #expect(throws: BackupException.self) { try await target.restore(hostile) }

    // The navia entry went with its whole key; the rest of it did not become a settings line
    #expect(target.navia.keys("secret").isEmpty)
    #expect(!target.prefs.removed.contains("directory_min_version"))
    #expect(!target.marker.pending)
  }

  @Test("should take back only the settings an archive may carry when the journal names others")
  func recoversOnlyCarriedSettings() async throws {
    try FileManager.default.createDirectory(
      at: target.stagingRoot, withIntermediateDirectories: true)
    try Data(
      "P\tpin_attempts\t\nP\tdirectory_min_version\t\nP\tlanguage_code\t\n".utf8
    ).write(to: target.stagingRoot.appending(path: BackupImporter.journalName))
    try target.marker.set()

    try await target.importer().recoverInterruptedRestore()

    #expect(target.prefs.removed == ["language_code"])
    #expect(!target.marker.pending)
  }

  @Test("should skip a journal line with fewer than three fields or one that does not decode")
  func recoversSkippingMalformedLines() async throws {
    try FileManager.default.createDirectory(
      at: target.stagingRoot, withIntermediateDirectories: true)
    // A line cut short mid-write, one whose escape is cut, and a whole one after them
    let journal =
      "P\tlanguage_code\nP\tlanguage_code%2\t\nN\tsecret\t%zz\nP\tvoice_playback_speed\t\n"
    try Data(journal.utf8)
      .write(to: target.stagingRoot.appending(path: BackupImporter.journalName))
    try target.marker.set()

    try await target.importer().recoverInterruptedRestore()

    #expect(target.prefs.removed == ["voice_playback_speed"])
    #expect(target.navia.removed.isEmpty)
    #expect(!target.marker.pending)
  }

  @Test("should refuse an archive with a media name that could escape the directory")
  func refusesEscapingMediaName() async throws {
    let hostile = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array("{\"min_reader\":1,\"app_schema\":\(BackupDatabase.appSchema)}".utf8))
      try writer.writeMedia(
        name: "../evil.nyxb", size: 3, content: MemoryInput([0, 0, 0]))
      try writer.writeRecord(
        type: RecordType.prefs, payload: Array("{\"strings\":{\"display_name\":\"A\"}}".utf8))
    }

    #expect(try await target.restoreFailure(hostile) == .corrupt)

    #expect(
      !FileManager.default.fileExists(
        atPath: target.stagingRoot.appending(path: "evil.nyxb").path(percentEncoded: false)))
    #expect(
      !FileManager.default.fileExists(
        atPath: target.folder.url.appending(path: "evil.nyxb").path(percentEncoded: false)))
  }

  @Test("should not touch the stream's contents on a source that fails")
  func failingSource() async throws {
    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()

    do {
      _ = try await target.importer().restore(
        input: FailingSource(bytes, failingAfter: 2000), source: BackupKit.key(),
        cancel: CancelFlag(), progress: { _ in })
      Issue.record("restore should have failed")
    } catch let error as BackupException {
      guard case .io = error.failure else {
        Issue.record("expected an I/O failure, got \(error.failure)")
        return
      }
    }
    try await assertNothingKept()
  }

  // MARK: iOS only

  @Test(
    "cancelling a read that is blocked rolls every row back, undoes the journal and fails the restore"
  )
  func cancellingABlockedReadRollsBack() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    // Media makes the archive span several segments, so the read blocks after every row record was
    // inserted into the open transaction
    try source.file("11111111-1111.nyxb", [UInt8](repeating: 1, count: 3_000_000))
    let bytes = try await source.backup()
    let blocking = BlockingSource(bytes, blockingAt: bytes.count - 1_000_000)
    let archive = BackupArchiveImpl(exporter: target.exporter(), importer: target.importer())

    let task = Task {
      await archive.restore(input: blocking, source: BackupKit.key(), progress: { _ in })
    }
    #expect(await Task.detached { blocking.waitUntilBlocked() }.value)
    task.cancel()
    let result = await task.value

    guard case .failed(.io) = result else {
      Issue.record("expected an I/O failure, got \(result)")
      return
    }
    try await assertNothingKept()
    #expect(target.onboarding.clearAllCalls == 1)
    #expect(!target.marker.pending)
  }

  @Test(
    "a cancel after the rows committed undoes them, the keys and the settings, and clears the PIN")
  func cancelAfterTheCommitIsUndone() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    // The task is cancelled as the navia keys go in, after the rows committed
    target.navia.importError = CancellationError()

    await #expect(throws: CancellationError.self) { try await target.restore(bytes) }

    try await assertNothingKept()
    #expect(target.onboarding.clearAllCalls == 1)
    #expect(target.onboarding.pin == nil, "the PIN of the setup is cleared")
    #expect(!target.marker.pending)
    #expect(
      !FileManager.default.fileExists(
        atPath: target.stagingRoot.appending(path: BackupImporter.journalName).path(
          percentEncoded: false)))
  }

  @Test("a cancel while the rows are read rolls them back and clears the PIN, as the importer does")
  func cancelWhileReadingIsUndone() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    try source.file("11111111-1111.nyxb", [UInt8](repeating: 1, count: 3_000_000))
    let bytes = try await source.backup()
    let cancel = CancelFlag()
    let records = OSAllocatedUnfairLock(initialState: 0)

    await #expect(throws: CancellationError.self) {
      try await target.importer().restore(
        input: MemorySource(bytes), source: BackupKit.key(), cancel: cancel,
        progress: { _ in
          // The third record is read, and the user leaves
          if records.withLock({
            $0 += 1
            return $0
          }) == 3 {
            cancel.cancel()
          }
        })
    }

    try await assertNothingKept()
    #expect(target.onboarding.clearAllCalls == 1)
    #expect(target.onboarding.pin == nil)
    #expect(!target.marker.pending)
  }

  @Test("after a failed restore the same collaborators take a full restore in the same process")
  func restoreAfterFailureInTheSameProcess() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    // Several segments, so the flip lands after the rows were written
    try source.file("11111111-1111.nyxb", [UInt8](repeating: 1, count: 3_000_000))
    let bytes = try await source.backup()
    var flipped = bytes
    flipped[flipped.count - 5] ^= 0x20
    #expect(try await target.restoreFailure(flipped) == .corrupt)
    #expect(target.onboarding.pin == nil)

    // The user sets a PIN again, as onboarding does after the wipe
    target.onboarding.pin = "second-pin"
    try await target.restore(bytes)

    #expect(target.users.setupComplete)
    #expect(target.users.saved != nil)
    #expect(try await target.count("conversations") == 2)
    #expect(!target.marker.pending)
    #expect(
      !FileManager.default.fileExists(
        atPath: target.stagingRoot.appending(path: BackupImporter.journalName).path(
          percentEncoded: false)))
  }

  @Test("a restore that reaches the settings step with a blank display name fails and is undone")
  func blankDisplayName() async throws {
    let blank = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array("{\"min_reader\":1,\"app_schema\":\(BackupDatabase.appSchema)}".utf8))
      try writer.writeRecord(
        type: RecordType.prefs, payload: Array("{\"strings\":{\"display_name\":\"  \"}}".utf8))
    }
    #expect(try await target.restoreFailure(blank) == .corrupt)
    try await assertNothingKept()
  }

  @Test("the staging directory, which holds the journal and the staged media, is out of backups")
  func stagingRootIsExcludedFromBackups() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    try source.file("11111111-1111.nyxb", [UInt8](repeating: 1, count: 1_000))
    try await target.restore(try await source.backup())

    let fresh = URL(filePath: target.stagingRoot.path(percentEncoded: false))
    let values = try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  // MARK: Helpers

  static func readAll(_ input: any ArchiveInput) throws -> [UInt8] {
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = try buffer.withUnsafeMutableBytes { try input.read(into: $0) }
      if count == 0 { return bytes }
      bytes += buffer[..<count]
    }
  }
}
