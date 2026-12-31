import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxNavia
import NyxProtocol
import Testing
import os

@testable import NyxBackup
@testable import NyxPersistence

/// The archive end to end: an old phone's state out, a fresh phone's state in. Ported from
/// nyx-android's `BackupArchiveTest`, with a real encrypted database in place of Room's in-memory
/// one, a Navia store held in a dictionary, and the stand-in for Argon2id of `BackupCryptoTests`.
///
/// The cases that need a different shape here are listed in docs/parity.md. The ones below the
/// last Android case have no counterpart there.
@Suite(.timeLimit(.minutes(3)))
final class BackupArchiveTests {
  let source: BackupKit
  let target: BackupKit

  private static let carriedPrefs = BackupPrefs(
    strings: [
      "display_name": "Alice",
      "avatar": "avatar-data",
      "language_code": "sr",
      "my_did_for_mediator": Seed.me,
      "voice_playback_speed": "1.5",
      "link_previews_enabled": "false",
      "auto_download_rule_direct_image": "WIFI",
    ],
    longs: ["app_lock_timeout_ms": 60_000],
    bools: ["biometrics_enabled": true])

  init() throws {
    source = try BackupKit(prefs: Self.carriedPrefs, epoch: 1_799_999_000_000)
    target = try BackupKit()
  }

  deinit {
    source.close()
    target.close()
  }

  func assertNothingKept(_ kit: BackupKit? = nil) async throws {
    let kit = kit ?? target
    for table in BackupKit.allTables {
      #expect(try await kit.count(table) == 0, "\(table) is empty")
    }
    #expect(kit.navia.isEmpty)
    #expect(!kit.users.setupComplete)
    #expect(kit.attachmentFiles().isEmpty)
    #expect(kit.prefs.written == nil)
    #expect(kit.epoch.value == nil)
    #expect(kit.history.value == nil)
  }

  private func tableNames() -> [String] { ExportScope.tables.map(\.name) }

  // MARK: Round trip

  private func column(_ rows: [ArchiveRow], _ name: String) -> [String] {
    rows.compactMap { row in
      if case .text(let text)? = row[name] { text } else { nil }
    }
  }

  @Test("should carry two messages with one wire id from different senders, each with its children")
  func carriesTwoMessagesWithOneWireId() async throws {
    try await Seed.populate(source, whistle: false)
    try await Seed.sameWireIdFromTwoSenders(source)

    try await target.restore(try await source.backup())

    // Both rows come back with their ids and the shared wire id
    let messages = try await target.dump("messages")
    func row(_ id: String) -> ArchiveRow? {
      messages.first { if case .text(id)? = $0["id"] { true } else { false } }
    }
    #expect(row("m3")?["wire_id"] == .text("m3"))
    #expect(row("m6")?["wire_id"] == .text("m3"))
    #expect(row("m3")?["sender_id"] == .text(Seed.bob))
    #expect(row("m6")?["sender_id"] == .text(Seed.me))
    // and each keeps its children: the attachment and its preview on Bob's, the link thumbnail
    // and the recipient row on ours
    #expect(column(try await target.dump("attachments"), "message_id") == ["m3"])
    #expect(
      Set(column(try await target.dump("link_preview_thumbs"), "message_id")) == ["m1", "m6"])
    #expect(column(try await target.dump("message_recipients"), "message_id").contains("m6"))
  }

  @Test(
    "should carry the DID a refiled message travelled under apart from the one it is attributed to")
  func carriesTheWireSender() async throws {
    try await Seed.populate(source, whistle: false)
    try await source.put(
      "messages",
      [
        "id": "m7", "wire_id": "m7", "conversation_id": "c-direct", "sender_id": .text(Seed.me),
        "wire_sender_id": "did:peer:me-before-rejoin", "content": "from before the rejoin",
        "timestamp": 1005, "status": "SENT", "type": "TEXT",
      ])

    try await target.restore(try await source.backup())

    let restored = try await target.dump("messages").first {
      if case .text("m7")? = $0["id"] { true } else { false }
    }
    #expect(restored?["sender_id"] == .text(Seed.me))
    #expect(restored?["wire_sender_id"] == .text("did:peer:me-before-rejoin"))
  }

  @Test("should restore everything the source held except whistle data")
  func restoresEverythingExceptWhistle() async throws {
    try await Seed.populate(source, whistle: true)
    Seed.naviaStore(source, whistle: true)
    let reference = try BackupKit()
    defer { reference.close() }
    try await Seed.populate(reference, whistle: false)

    try await target.restore(try await source.backup())

    for table in tableNames() {
      #expect(try await reference.dump(table) == target.dump(table), "rows of \(table)")
    }
    #expect(try await target.count("whistle_features") == 0)
    #expect(try await target.count("inbox_journal") == 0, "the inbound journal is not carried")
    #expect(
      try await target.count("pending_invitations") == 0, "waiting invitations are not carried")
    #expect(reference.attachmentFiles().keys == target.attachmentFiles().keys)
    for (name, bytes) in reference.attachmentFiles() {
      #expect(target.attachmentFiles()[name] == bytes)
    }
  }

  @Test(
    "should carry the navia secrets and pending connections of non whistle DIDs and nothing else")
  func carriesNaviaSecrets() async throws {
    try await Seed.populate(source, whistle: true)
    Seed.naviaStore(source, whistle: true)

    try await target.restore(try await source.backup())

    #expect(
      target.navia.keys("secret") == [
        "\(Seed.me)#key-1", "\(Seed.me)#key-2", "did:peer:me-g#key-1", "did:peer:invite#key-1",
      ])
    #expect(target.navia.text("secret", "\(Seed.me)#key-1") == "me-signing")
    #expect(target.navia.keys("pending_connections") == ["nonce-1", "__pending_index"])
    #expect(
      target.navia.text("pending_connections", "__pending_index") == #""{\"entries\":[]}""#)
    #expect(target.navia.keys("pending_whistles").isEmpty)
    #expect(target.navia.keys("messages").isEmpty)
  }

  @Test("should write no whistle material anywhere in the archive bytes")
  func noWhistleBytes() async throws {
    try await Seed.populate(source, whistle: true)
    Seed.naviaStore(source, whistle: true)
    // A stream under a session key is still ciphertext, so decrypt it and search
    let key = BackupKeySource.session(.init([UInt8](repeating: 7, count: 32)))
    let sink = MemorySink()
    _ = try await source.exporter().export(
      output: sink, source: key, includeMedia: true, cancel: CancelFlag(), progress: { _ in })
    let opened = try await source.crypto.decryptingInput(
      from: TrackingInput(MemorySource(sink.bytes)), source: key)
    let plain = try Self.readAll(opened.input)

    for marker in [
      Seed.whistleMe, Seed.org, Seed.opener, "secret tip", "c-whistle", "org-1",
      "whistle-signing", "opener-signing", "org-key", "no row names this one",
    ] {
      #expect(plain.firstRange(of: Array(marker.utf8)) == nil, "\(marker) leaked")
    }
    #expect(plain.firstRange(of: Array("hello".utf8)) != nil)
    // Navia values travel as raw bytes, so a carried secret is searchable too: this guards the
    // search itself
    #expect(plain.firstRange(of: Array("me-signing".utf8)) != nil)
  }

  @Test(
    "should keep a whistle DID that only the registry names, and the registry, out of the archive")
  func keepsRegistryWhistleOut() async throws {
    let closed = "did:peer:closed-whistle"
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    // The thread and its pending record are gone; the contact rows, a pending connection and the
    // secret remain, and only the registry says whose they are
    try await source.put(
      "contacts", ["id": "contact-closed", "display_name": "W", "did": .text(closed)])
    source.navia.insert("pending_connections", "nonce-closed", "{\"did\":\"\(closed)\"}")
    source.navia.put("secret", "\(closed)#key-1", "closed-signing")
    source.navia.insert(
      "whistle_accounts", NaviaManager.whistleAccountKey(closed),
      "{\"did\":\"\(closed)\",\"established\":true}")

    try await target.restore(try await source.backup())

    #expect(try await target.dump("contacts").count == 1)
    #expect(!target.navia.keys("pending_connections").contains("nonce-closed"))
    #expect(!target.navia.keys("secret").contains("\(closed)#key-1"))
    #expect(target.navia.keys("whistle_accounts").isEmpty)
  }

  @Test("should stop the export when a whistle account record names no DID")
  func stopsOnRegistryEntryWithoutDid() async throws {
    try await Seed.populate(source, whistle: false)
    source.navia.insert("whistle_accounts", "digest", "{\"established\":true}")

    await #expect(throws: ExportScopeError.self) { _ = try await source.backup() }
  }

  @Test("should carry the prefs, reset biometrics, and keep the PIN and setup flag out")
  func carriesPrefs() async throws {
    try await Seed.populate(source, whistle: false)

    try await target.restore(try await source.backup())

    let written = try #require(target.prefs.written)
    #expect(written.strings["language_code"] == "sr")
    #expect(written.strings["my_did_for_mediator"] == Seed.me)
    #expect(written.strings["voice_playback_speed"] == "1.5")
    #expect(written.strings["link_previews_enabled"] == "false")
    #expect(written.strings["auto_download_rule_direct_image"] == "WIFI")
    #expect(written.longs["app_lock_timeout_ms"] == 60_000)
    #expect(written.bools["biometrics_enabled"] == false)
    let saved = try #require(target.users.saved)
    #expect(saved.displayName == "Alice")
    #expect(saved.avatar == "avatar-data")
    #expect(!saved.biometricsEnabled)
    #expect(target.users.setupComplete)
    // The success path clears the temporary onboarding data once
    #expect(target.onboarding.clearAllCalls == 1)
  }

  @Test("should not carry a key an archive names outside the allow list")
  func allowList() async throws {
    try await Seed.populate(source, whistle: false)
    source.prefs.current = BackupPrefs(
      strings: Self.carriedPrefs.strings.merging(["pin": "evil", "setup_completed": "true"]) { $1 },
      longs: Self.carriedPrefs.longs, bools: Self.carriedPrefs.bools)

    // The exporter filters; build the hostile record by hand to test the importer as well
    let hostile = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array(
          "{\"min_reader\":1,\"app_schema\":\(BackupDatabase.appSchema),\"device_epoch\":0}".utf8))
      try writer.writeRecord(
        type: RecordType.prefs,
        payload: Array(
          "{\"strings\":{\"pin\":\"evil\",\"display_name\":\"A\",\"setup_completed\":\"true\"},\"longs\":{},\"bools\":{}}"
            .utf8))
    }
    try await target.restore(hostile)

    let written = try #require(target.prefs.written)
    #expect(written.strings["pin"] == nil)
    #expect(written.strings["setup_completed"] == nil)
  }

  @Test("should set the device epoch to the larger of now and the archived epoch plus one")
  func deviceEpoch() async throws {
    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()

    target.now = 1_800_000_000_000
    try await target.restore(bytes)
    #expect(target.epoch.value == 1_800_000_000_000)

    let second = try BackupKit()
    defer { second.close() }
    second.now = 1_799_999_000_000 - 3_600_000  // a clock an hour behind the archive
    try await second.restore(bytes)
    #expect(second.epoch.value == 1_799_999_000_001)
  }

  @Test("should report progress in bytes and records")
  func reportsProgress() async throws {
    try await Seed.populate(source, whistle: false)
    let seen = OSAllocatedUnfairLock(initialState: [BackupProgress]())
    let bytes = try await source.backup(progress: { update in seen.withLock { $0.append(update) } })
    let exported = seen.withLock { $0 }
    #expect(!exported.isEmpty)
    #expect(
      zip(exported, exported.dropFirst()).allSatisfy {
        $1.bytes >= $0.bytes && $1.records >= $0.records
      })
    #expect(exported.last?.bytes == Int64(bytes.count))

    let restored = OSAllocatedUnfairLock(initialState: [BackupProgress]())
    try await target.restore(bytes, progress: { update in restored.withLock { $0.append(update) } })
    let last = try #require(restored.withLock { $0.last })
    #expect(last.records > 0 && last.bytes > 0)
  }

  @Test("should round trip through a session key")
  func sessionRoundTrip() async throws {
    try await Seed.populate(source, whistle: true)
    let key = BackupKeySource.session(.init((0..<32).map { UInt8($0 * 3) }))

    try await target.restore(try await source.backup(key: key), key: key)

    #expect(try await target.count("conversations") == 2)
  }

  // MARK: Media

  @Test(
    "should leave media out when it is not included, and settle the items whose file is missing")
  func withoutMedia() async throws {
    try await Seed.populate(source, whistle: false)

    try await target.restore(try await source.backup(includeMedia: false))

    #expect(target.attachmentFiles().isEmpty)
    #expect(try await target.count("attachments") == 1)
    let state = try await target.dump("attachments")[0]
    #expect(state["transfer_state"] == .text("REMOTE"))
    #expect(state["local_file"] == .null)
  }

  @Test("should end a note to self item whose file is missing as expired, not fetchable")
  func noteItemWithoutFileExpires() async throws {
    try await source.put(
      "conversations",
      [
        "id": "c-note", "display_name": "Note", "participants": BackupKit.participants("note-me"),
        "unread_count": 0, "is_pinned": false, "muted_until": nil, "timestamp": 1,
        "type": "NOTE_TO_SELF", "status": "ACTIVE",
      ])
    try await source.put(
      "messages",
      [
        "id": "n1", "wire_id": "n1", "conversation_id": "c-note", "sender_id": "note-me",
        "wire_sender_id": "note-me", "content": "photo", "timestamp": 2, "status": "SENT",
        "type": "ATTACHMENT",
      ])
    let item = Seed.attachment(
      "att-note", "n1", 0, "AVAILABLE", localFile: "66666666-6666.nyxb", hasBlob: false)
    try await source.put(item.table, item.values)

    try await target.restore(try await source.backup(includeMedia: false))

    let restored = try await target.dump("attachments")[0]
    #expect(restored["transfer_state"] == .text("EXPIRED"))
    #expect(restored["local_file"] == .null)
  }

  @Test("should carry the reminder of a note to self, and none on a chat that is not one")
  func carriesNoteReminders() async throws {
    try await source.put(
      "conversations",
      [
        "id": "c-note", "display_name": "Note", "participants": BackupKit.participants("note-me"),
        "unread_count": 0, "is_pinned": false, "muted_until": nil, "timestamp": 1,
        "type": "NOTE_TO_SELF", "status": "ACTIVE",
      ])
    try await source.put(
      "messages",
      [
        "id": "n1", "wire_id": "n1", "conversation_id": "c-note", "sender_id": "note-me",
        "wire_sender_id": "note-me", "content": "call the bank", "timestamp": 2, "status": "SENT",
        "type": "TEXT", "remind_at": 1_800_000_000_000, "repeat": "weekly",
      ])

    try await target.restore(try await source.backup())

    let restored = try await target.dump("messages").first {
      if case .text("n1")? = $0["id"] { true } else { false }
    }
    #expect(restored?["remind_at"] == .integer(1_800_000_000_000))
    #expect(restored?["repeat"] == .text("weekly"))
  }

  @Test("should carry when a copy left the device, and a missing one as NULL")
  func carriesSentAt() async throws {
    try await source.put(
      "conversations",
      [
        "id": "c-sent", "display_name": "Sent", "participants": BackupKit.participants("sent-me"),
        "unread_count": 0, "is_pinned": false, "muted_until": nil, "timestamp": 1,
        "type": "GROUP", "status": "ACTIVE",
      ])
    for (id, sentAt) in [("s1", RowValue.integer(1_700_000_000_123)), ("s2", .null)] {
      try await source.put(
        "messages",
        [
          "id": .text(id), "wire_id": .text(id), "conversation_id": "c-sent",
          "sender_id": "sent-me", "wire_sender_id": "sent-me", "content": "hi", "timestamp": 2,
          "status": "SENT", "type": "TEXT", "sent_at": sentAt,
        ])
    }
    try await source.put(
      "message_recipients",
      [
        "message_id": "s1", "recipient_did": "did:key:zBob", "status": "SENT", "updated_at": 3,
        "sent_at": 1_700_000_000_456,
      ])

    try await target.restore(try await source.backup())

    let messages = try await target.dump("messages")
    func sentAt(_ id: String) -> RowValue? {
      messages.first { $0["id"] == .text(id) }?["sent_at"]
    }
    #expect(sentAt("s1") == .integer(1_700_000_000_123))
    #expect(sentAt("s2") == .null)
    let recipient = try await target.dump("message_recipients").first
    #expect(recipient?["sent_at"] == .integer(1_700_000_000_456))
  }

  @Test("should never export a part file, and export only the files a carried row names")
  func partFilesAndOrphans() async throws {
    try await Seed.populate(source, whistle: true, inFlight: true)
    try source.file("44444444-4444.nyxb.part", [UInt8](repeating: 0, count: 10))
    try source.file("55555555-5555.nyxb")  // names no row

    try await target.restore(try await source.backup())

    #expect(Set(target.attachmentFiles().keys) == ["11111111-1111.nyxb", "22222222-2222.nyxb"])
  }

  // MARK: Fix-ups

  @Test("should settle what was in flight")
  func settlesInFlight() async throws {
    try await Seed.populate(source, whistle: false, inFlight: true)

    try await target.restore(try await source.backup())

    let messages = Dictionary(
      uniqueKeysWithValues: try await target.dump("messages").compactMap { row in
        if case .text(let id)? = row["id"] { (id, row) } else { nil }
      })
    #expect(messages["s1"]?["status"] == .text("FAILED"))  // was SENDING and has a dropped item
    #expect(messages["s2"]?["status"] == .text("SENT"))  // its file arrived, so the item is kept
    #expect(messages["m1"]?["status"] == .text("DELIVERED"))
    let recipients = try await target.dump("message_recipients")
    #expect(recipients.first { $0["message_id"] == .text("s1") }?["status"] == .text("FAILED"))

    let attachments = Dictionary(
      uniqueKeysWithValues: try await target.dump("attachments").compactMap { row in
        if case .text(let id)? = row["id"] { (id, row) } else { nil }
      })
    #expect(attachments["att-prep"] == nil)
    #expect(attachments["att-upl-nofile"] == nil)
    #expect(attachments["att-upl-file"]?["transfer_state"] == .text("ENCRYPTED"))
    #expect(attachments["att-upl-file"]?["upload_url"] == .null)
    #expect(attachments["att-upl-file"]?["transferred_bytes"] == .integer(0))
    #expect(attachments["att-dl"]?["transfer_state"] == .text("REMOTE"))
    #expect(attachments["att-dl"]?["transferred_bytes"] == .integer(0))
    #expect(attachments["att-1"]?["transfer_state"] == .text("AVAILABLE"))
    #expect(target.attachmentFiles()["33333333-3333.nyxb.part"] == nil)
  }

  @Test("should fill defaults for a column an older archive lacks and skip one it does not know")
  func olderArchiveColumns() async throws {
    let old = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array("{\"min_reader\":1,\"app_schema\":\(BackupDatabase.appSchema)}".utf8))
      let conversation = try RowCodec.encodeRow(
        ArchiveRow([
          .init("id", .text("c1")), .init("participants", .text("[]")),
          .init("timestamp", .integer(1)), .init("type", .text("DIRECT")),
          .init("future_column", .text("x")),
        ]))
      try writer.writeRecord(
        type: RecordType.rows,
        payload: RowCodec.encodeRecord(table: "conversations", rows: [conversation]))
      let message = try RowCodec.encodeRow(
        ArchiveRow([
          .init("id", .text("m1")), .init("wire_id", .text("m1")),
          .init("conversation_id", .text("c1")), .init("sender_id", .text("s")),
          .init("wire_sender_id", .text("s")), .init("content", .text("c")),
          .init("timestamp", .integer(1)), .init("status", .text("SENT")),
          .init("type", .text("TEXT")),
        ]))
      try writer.writeRecord(
        type: RecordType.rows, payload: RowCodec.encodeRecord(table: "messages", rows: [message]))
      try writer.writeRecord(
        type: RecordType.prefs, payload: Array("{\"strings\":{\"display_name\":\"A\"}}".utf8))
      try writer.writeRecord(type: 0x42, payload: [UInt8](repeating: 0, count: 5))
    }

    try await target.restore(old)

    let conversation = try await target.dump("conversations")[0]
    #expect(conversation["status"] == .text("ACTIVE"))
    #expect(conversation["unread_count"] == .integer(0))
    #expect(try await target.dump("messages")[0]["reply_quote"] == .null)
  }

  // MARK: Interrupted restores

  @Test(
    "should clean up after a restore that died after the commit, and let the next restore succeed")
  func diedAfterCommit() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    // The process dies in the settings step, after the rows and keys are in, and the store is
    // unreachable so the undo itself fails: the flag stays set
    target.navia.failRemove = true
    target.prefs.failWrite = true
    await #expect(throws: BackupException.self) { try await target.restore(bytes) }
    #expect(target.marker.pending)
    #expect(!target.users.setupComplete)
    #expect(!target.navia.keys("secret").isEmpty)

    // The next start: the store answers again, a restore runs recovery first and then succeeds
    target.navia.failRemove = false
    target.prefs.failWrite = false
    target.onboarding.pin = "pin-record"
    try await target.restore(bytes)

    #expect(target.users.setupComplete)
    #expect(!target.marker.pending)
    #expect(
      target.navia.keys("secret") == [
        "\(Seed.me)#key-1", "\(Seed.me)#key-2", "did:peer:me-g#key-1", "did:peer:invite#key-1",
      ])
    #expect(try await target.count("conversations") == 2)
  }

  @Test("should keep a completed restore when clearing the restore flag fails afterwards")
  func keepsCompletedRestoreWhenFlagClearFails() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    target.marker.failClear = true

    let summary = try await target.restore(bytes)

    #expect(summary.rows > 0)
    #expect(target.users.setupComplete)
    #expect(try await target.count("conversations") == 2)
    #expect(!target.navia.keys("secret").isEmpty)
    #expect(target.navia.removed.isEmpty)
    #expect(target.attachmentFiles().keys.contains("11111111-1111.nyxb"))
    #expect(target.marker.pending)

    // The next start only takes the flag away: setup completed, so nothing is wiped
    target.marker.failClear = false
    try await target.importer().recoverInterruptedRestore()

    #expect(!target.marker.pending)
    #expect(target.users.setupComplete)
    #expect(try await target.count("conversations") == 2)
    #expect(!target.navia.keys("secret").isEmpty)
  }

  @Test("should keep a completed restore when clearing the onboarding data fails afterwards")
  func keepsCompletedRestoreWhenOnboardingClearFails() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    target.onboarding.failClearAll = true

    try await target.restore(bytes)

    #expect(target.users.setupComplete)
    #expect(try await target.count("conversations") == 2)
    #expect(!target.navia.keys("secret").isEmpty)
    #expect(target.navia.removed.isEmpty)
    #expect(!target.marker.pending)
  }

  @Test("should wipe an interrupted restore on its own, without a new restore")
  func wipesInterruptedRestore() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    target.navia.failRemove = true
    target.prefs.failWrite = true
    await #expect(throws: BackupException.self) { try await target.restore(bytes) }
    target.navia.failRemove = false

    try await target.importer().recoverInterruptedRestore()

    #expect(!target.marker.pending)
    try await assertNothingKept()
  }

  @Test("should keep the flag set when the undo fails")
  func keepsFlagWhenUndoFails() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    target.navia.failRemove = true
    target.prefs.failWrite = true
    await #expect(throws: BackupException.self) { try await target.restore(bytes) }
    #expect(target.marker.pending)

    try await target.importer().recoverInterruptedRestore()  // still failing: the flag stays

    #expect(target.marker.pending)
  }

  @Test("should read an entry the store no longer holds, as Navia's error says it, as undone")
  func missingEntryIsUndone() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    target.navia.failRemove = true
    target.prefs.failWrite = true
    await #expect(throws: BackupException.self) { try await target.restore(bytes) }
    #expect(target.marker.pending)
    target.navia.failRemove = false
    for key in target.navia.keys("secret") {
      try await target.navia.remove(category: "secret", key: key)
    }
    // Every key the journal names is gone, and the store says so with Navia's own error
    target.navia.missingKeysAreErrors = true

    try await target.importer().recoverInterruptedRestore()

    #expect(!target.marker.pending)
  }

  @Test("a group closed by a refused invite comes across closed, its reason as it was")
  func carriesAGroupThatNeverTookUsIn() async throws {
    try await Seed.populate(source, whistle: false)
    try await source.put(
      "ended_group_memberships",
      [
        "our_group_did": "did:peer:me-refused", "group_id": "c-group", "reason": "NOT_TAKEN_IN",
        "ended_at": 3_000, "keys_deleted_at": nil,
      ])
    try await source.backupDatabase.write {
      try $0.execute("UPDATE conversations SET status = 'CLOSED' WHERE id = 'c-group'")
    }

    try await target.restore(try await source.backup())

    let rows = try await target.dump("ended_group_memberships")
    let row = rows.first { $0["our_group_did"] == .text("did:peer:me-refused") }
    #expect(row?["reason"] == .text("NOT_TAKEN_IN"))
    let store = EndedGroupMembershipStore(database: target.database)
    #expect(!(try await store.wereWeRemovedFrom(groupId: "c-group")))
    let group = try await target.dump("conversations").first { $0["id"] == .text("c-group") }
    #expect(group?["status"] == .text("CLOSED"))
  }

  @Test("should fall back to now for an absurd archived epoch")
  func absurdEpoch() async throws {
    let far = try await source.archive { writer in
      try writer.writeRecord(
        type: RecordType.manifest,
        payload: Array(
          "{\"min_reader\":1,\"app_schema\":\(BackupDatabase.appSchema),\"device_epoch\":\(Int64.max)}"
            .utf8))
      try writer.writeRecord(
        type: RecordType.prefs, payload: Array("{\"strings\":{\"display_name\":\"A\"}}".utf8))
    }
    try await target.restore(far)
    #expect(target.epoch.value == target.now)
  }
}

/// An `ArchiveInput` over bytes in memory.
final class MemoryInput: ArchiveInput {
  private var bytes: [UInt8]
  private var offset = 0

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let count = min(buffer.count, bytes.count - offset)
    if count > 0 {
      UnsafeMutableRawBufferPointer(rebasing: buffer[..<count]).copyBytes(
        from: bytes[offset..<(offset + count)])
    }
    offset += count
    return count
  }
}
