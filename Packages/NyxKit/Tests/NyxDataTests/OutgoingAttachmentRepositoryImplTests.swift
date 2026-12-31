import Foundation
import GRDB
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `OutgoingAttachmentRepositoryImpl` (`docs/protocols/attachments.md`, "On the device" step 1):
/// the message row and one `PREPARING` row per item, with its source, written in one transaction
/// after the providers were asked about each source; for a voice note, the message row, its one
/// `ENCRYPTED` item with the draft's key and file, and the waveform, in one transaction.
///
/// nyx-android's `OutgoingAttachmentRepositoryImplTest`, case for case. Android mocks the DAOs and
/// records each call with the transaction's begin and commit; here the rows go to a real SQLCipher
/// database, whose triggers log each write (`TestDatabase.logWrites()` and the item and preview
/// triggers below), and the transaction runner logs its begin and its end into the same log, from
/// inside the transaction, so a write logged between the two is a write of that transaction, and a
/// rolled-back transaction leaves no line. A DAO that throws is a trigger that aborts the write.
@Suite(.timeLimit(.minutes(1)))
final class OutgoingAttachmentRepositoryImplTests: Sendable {
  static let conversationID = "conversation-1"
  static let first = "content://com.example.documents/document/1"
  static let second = "content://com.example.documents/document/2"
  static let photo = "content://media/picker/0/com.android.providers.media.photopicker/media/7"
  static let unsized = "content://com.example.documents/document/3"
  static let voiceFile = "3f0c6b1e-voice.nyxb"
  static let voiceKey = Data((0..<32).map { UInt8($0 + 1) })
  static let voiceDigest = Data((0..<32).map { UInt8($0 + 100) })

  let db: TestDatabase
  let folder = TemporaryFolder()
  let sources = FakeAttachmentSources()
  let taken = TakenRecorder()
  let repository: OutgoingAttachmentRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let taken = taken
    repository = OutgoingAttachmentRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      attachmentStore: AttachmentStore(database: db.database),
      transaction: LoggingTransactionRunner(db: db), sources: sources,
      take: { draft in
        let result = draft.take()
        taken.record(result)
        return result
      })
    try await db.insert(testConversation(Self.conversationID))
    try await db.logWrites()
    try await db.execute(
      """
      CREATE TRIGGER test_log_item_insert AFTER INSERT ON attachments BEGIN
        INSERT INTO test_writes(entry) VALUES ('item ' || NEW.item_index);
      END;
      CREATE TRIGGER test_log_preview_insert AFTER INSERT ON attachment_previews BEGIN
        INSERT INTO test_writes(entry) VALUES ('preview');
      END;
      """)
    sources.add(
      Self.first, [UInt8](repeating: 0, count: 30_000), mediaType: "application/pdf",
      name: "Q3 report.pdf")
    sources.add(
      Self.second, [UInt8](repeating: 0, count: 10), mediaType: "Text/Plain; charset=utf-8",
      name: nil)
  }

  private var attachments: AttachmentStore { AttachmentStore(database: db.database) }

  /// The items of the message, in order.
  private func storedItems() async throws -> [AttachmentRecord] {
    try await attachments.getAttachmentsForMessage("m-1")
  }

  // MARK: - files

  @Test("should write the message SENDING and its items PREPARING in one transaction")
  func writesInOneTransaction() async throws {
    // When
    let stored = try await repository.createMessage(
      Self.message(),
      items: [
        OutgoingAttachment(sourceUri: Self.first, kind: .file),
        OutgoingAttachment(sourceUri: Self.second, kind: .file),
      ],
      names: .picked)

    // Then - every write inside one transaction
    #expect(
      try await db.writes() == [
        "begin", "insert message m-1", "timestamp conversation-1 5000", "item 0", "item 1",
        "commit",
      ])
    #expect(stored.status == .sending)
    let message = try #require(try await db.messages.getMessageById("m-1"))
    #expect(message.status == MessageStatus.sending.rawValue)
    #expect(message.content == "caption")
    #expect(message.type == MessageType.file.rawValue)

    // ...and the items, in order, each with its source and what the provider said
    let items = try await storedItems()
    #expect(items.map(\.itemIndex) == [0, 1])
    #expect(Set(items.map(\.messageId)) == ["m-1"])
    // ...each filed under its message's conversation and time, as the media screen reads them
    #expect(Set(items.map(\.conversationId)) == [Self.conversationID])
    #expect(items.map(\.messageTimestamp) == [5_000, 5_000])
    #expect(
      items.map(\.transferState) == [
        TransferState.preparing.rawValue, TransferState.preparing.rawValue,
      ])
    #expect(items.map(\.sourceUri) == [Self.first, Self.second])
    #expect(items[0].filename == "Q3 report.pdf")
    #expect(items[1].filename == nil)
    #expect(items[0].mediaType == "application/pdf")
    #expect(items[1].mediaType == "text/plain", "a parameter is dropped and the type lowercased")
    #expect(items[0].size == 30_000)
    #expect(sources.kept == [Self.first, Self.second])
  }

  @Test("should write the messages of every chat of a share, each with rows of its own, at once")
  func writesEveryChatInOneTransaction() async throws {
    try await db.insert(testConversation("conversation-2"))
    var other = Self.message(id: "m-2")
    other.conversationId = "conversation-2"

    let stored = try await repository.createMessages(
      [Self.message(), other], items: [OutgoingAttachment(sourceUri: Self.first, kind: .file)],
      names: .picked)

    let writes = try await db.writes()
    #expect(writes.first == "begin" && writes.last == "commit")
    #expect(writes.filter { $0 == "begin" }.count == 1)
    #expect(stored.map(\.status) == [.sending, .sending])
    let rows = try await attachments.getAttachmentsForMessage("m-1")
    let copies = try await attachments.getAttachmentsForMessage("m-2")
    #expect(copies.map(\.conversationId) == ["conversation-2"])
    #expect(copies.map(\.sourceUri) == [Self.first])
    #expect(copies.map(\.filename) == rows.map(\.filename))
    #expect(copies.map(\.id) != rows.map(\.id))
  }

  @Test(
    "should store a scheduled message as it comes, with its time and no lifetime, and leave the conversation's time where it was"
  )
  func storesAScheduledMessageAsItComes() async throws {
    var scheduled = Self.message()
    scheduled.status = .scheduled
    scheduled.scheduledAt = 9_000
    scheduled.timestamp = 9_000

    let stored = try await repository.createMessage(
      scheduled, items: [OutgoingAttachment(sourceUri: Self.first, kind: .file)], names: .picked)

    #expect(stored.status == .scheduled)
    #expect(stored.ttlSecs == nil)
    let row = try #require(try await db.messages.getMessageById("m-1"))
    #expect(row.status == MessageStatus.scheduled.rawValue)
    #expect(row.scheduledAt == 9_000)
    #expect(try await storedItems().map(\.messageTimestamp) == [9_000])
    #expect(try await db.writes().filter { $0.hasPrefix("timestamp") }.isEmpty)
  }

  @Test("should size a picture from its source at once, and leave a file and an unsized one bare")
  func sizesPicturesFromTheSource() async throws {
    // Given a picture whose header says 3000 by 4000, as shown
    let size = try #require(ShownSize(width: 3_000, height: 4_000))
    sources.add(Self.photo, [UInt8](repeating: 0, count: 100), mediaType: "image/jpeg", name: nil)
    sources.show(Self.photo, as: size)

    // When the message is written
    _ = try await repository.createMessage(
      Self.message(type: .image),
      items: [
        OutgoingAttachment(sourceUri: Self.photo, kind: .image),
        OutgoingAttachment(sourceUri: Self.first, kind: .file),
      ],
      names: .picked)

    // Then the picture has its shape before it is prepared, and the file none
    let items = try await storedItems()
    #expect(Set(items.map(\.conversationId)) == [Self.conversationID])
    #expect(items.map(\.messageTimestamp) == [5_000, 5_000])
    #expect(items.map(\.width) == [3_000, nil])
    #expect(items.map(\.height) == [4_000, nil])
  }

  @Test("should claim octet-stream when the provider names no type a file may claim")
  func claimsOctetStream() async throws {
    // Given
    sources.describe(Self.first, as: SourceDescription(displayName: "x", mediaType: nil, size: 1))
    sources.describe(
      Self.second, as: SourceDescription(displayName: "y", mediaType: "not a type", size: 1))

    // When
    _ = try await repository.createMessage(
      Self.message(),
      items: [
        OutgoingAttachment(sourceUri: Self.first, kind: .file),
        OutgoingAttachment(sourceUri: Self.second, kind: .file),
      ],
      names: .picked)

    // Then
    #expect(
      try await storedItems().map(\.mediaType) == [
        "application/octet-stream", "application/octet-stream",
      ])
  }

  @Test("should keep the rows when the provider offers no lasting grant")
  func keepsRowsWithoutLastingGrant() async throws {
    // Given - a GET_CONTENT pick
    sources.persistable = false

    // When
    _ = try await repository.createMessage(
      Self.message(), items: [OutgoingAttachment(sourceUri: Self.first, kind: .file)],
      names: .picked)

    // Then - the item is prepared in this process, or fails as gone
    #expect(try await storedItems().map(\.sourceUri) == [Self.first])
  }

  // MARK: - names

  @Test(
    "should store no picked name in a whistle thread unless the user kept a file's, and none for a photo anywhere"
  )
  func storesNamesByConversation() async throws {
    // Given - a photo the provider names too
    sources.add(
      Self.photo, [UInt8](repeating: 0, count: 500), mediaType: "image/jpeg",
      name: "IMG_20261006_093012.jpg")
    let items = [
      OutgoingAttachment(sourceUri: Self.first, kind: .file),
      OutgoingAttachment(sourceUri: Self.second, kind: .file, keepOriginalName: true),
      OutgoingAttachment(sourceUri: Self.photo, kind: .image, keepOriginalName: true),
    ]
    sources.describe(
      Self.second,
      as: SourceDescription(displayName: "Kept name.txt", mediaType: "text/plain", size: 10))

    // When - in a whistle thread
    _ = try await repository.createMessage(Self.message(), items: items, names: .generic)

    // Then - only the file the user kept the name of has one; the descriptor names the rest
    #expect(try await storedItems().map(\.filename) == [nil, "Kept name.txt", nil])

    // When - in a direct conversation
    _ = try await repository.createMessage(Self.message(id: "m-2"), items: items, names: .picked)

    // Then - every file keeps its picked name, the photo none
    #expect(
      try await attachments.getAttachmentsForMessage("m-2").map(\.filename) == [
        "Q3 report.pdf", "Kept name.txt", nil,
      ])
  }

  @Test(
    "should give a file's padded size from its provider's size, and none for a photo or an unsized file"
  )
  func givesPaddedSize() async throws {
    // Given
    sources.add(Self.photo, [UInt8](repeating: 0, count: 500_000), mediaType: "image/jpeg")
    sources.add(Self.unsized, [UInt8](repeating: 0, count: 10), reportSize: false)

    // Then - 30 000 is under the 64 KiB floor
    #expect(
      try await repository.paddedSizeOf(OutgoingAttachment(sourceUri: Self.first, kind: .file))
        == 65_536)
    #expect(
      try await repository.paddedSizeOf(OutgoingAttachment(sourceUri: Self.photo, kind: .image))
        == nil)
    #expect(
      try await repository.paddedSizeOf(OutgoingAttachment(sourceUri: Self.unsized, kind: .file))
        == nil)
  }

  // MARK: - voice notes

  @Test(
    "should write the message SENDING, its ENCRYPTED voice item and the waveform in one transaction"
  )
  func writesVoiceInOneTransaction() async throws {
    // Given - a draft the recorder finalised
    let draft = try voiceDraft()

    // When
    let stored = try await repository.createVoiceMessage(Self.message(type: .audio), draft: draft)

    // Then - every write inside one transaction
    #expect(
      try await db.writes() == [
        "begin", "insert message m-1", "timestamp conversation-1 5000", "item 0", "preview",
        "commit",
      ])
    #expect(stored.status == .sending)
    let message = try #require(try await db.messages.getMessageById("m-1"))
    #expect(message.type == MessageType.audio.rawValue)
    #expect(message.content == "caption")

    // ...one item, encrypted already: what the draft holds, and no source to prepare from
    let items = try await storedItems()
    #expect(items.count == 1)
    let item = try #require(items.first)
    #expect(item.messageId == "m-1")
    #expect(item.conversationId == Self.conversationID)
    #expect(item.messageTimestamp == 5_000)
    #expect(item.itemIndex == 0)
    #expect(item.kind == AttachmentKind.voice.rawValue)
    #expect(item.mediaType == "audio/mp4")
    #expect(item.transferState == TransferState.encrypted.rawValue)
    #expect(item.localFile == Self.voiceFile)
    #expect(item.size == 20_000)
    #expect(item.paddedSize == 20_480)
    #expect(item.durationMs == 7_400)
    #expect(item.blobKey == Self.voiceKey)
    #expect(item.digest == Self.voiceDigest)
    #expect(item.sourceUri == nil)
    #expect(item.filename == nil)
    #expect(item.blobId == nil)

    // ...and the waveform in its preview
    let preview = try #require(try await attachments.getPreview(item.id))
    #expect(preview.attachmentId == item.id)
    #expect(preview.waveform == Data([4, 80, 160]))
    #expect(preview.thumb == nil)
  }

  @Test("should leave the file to the row and no key in the draft once stored")
  func leavesFileToRow() async throws {
    // Given
    let key = SecretBytes(copying: Self.voiceKey)
    let draft = try voiceDraft(key)

    // When
    _ = try await repository.createVoiceMessage(Self.message(type: .audio), draft: draft)

    // Then - the draft can neither be sent again nor delete the row's file
    #expect(draft.take() == nil)
    draft.discard()
    #expect(FileManager.default.fileExists(atPath: voiceFileURL.path(percentEncoded: false)))
    #expect(key.withUnsafeBytes { $0.allSatisfy { $0 == 0 } }, "the draft's key is zeroed")
    let copy = try #require(taken.last)
    #expect(
      copy.key.withUnsafeBytes { $0.allSatisfy { $0 == 0 } }, "so is the copy taken for the row")
  }

  @Test(
    "should store nothing for a draft that was sent or discarded, whose file is gone, or that is not this device's"
  )
  func storesNothingForUnusableDrafts() async throws {
    let sent = try voiceDraft()
    _ = sent.take()
    try sent.sent()
    let discarded = try voiceDraft()
    discarded.discard()
    let fileGone = try voiceDraft()
    try FileManager.default.removeItem(at: voiceFileURL)
    let foreign = FakeVoiceNoteDraft(durationMs: 1, waveform: [1], paddedSize: 1)

    let drafts: [any VoiceNoteDraft] = [sent, discarded, fileGone, foreign]
    for draft in drafts {
      let error = await #expect(throws: AppError.self) {
        try await self.repository.createVoiceMessage(Self.message(type: .audio), draft: draft)
      }
      #expect(error?.kind == .validationError)
    }
    #expect(try await db.writes().isEmpty)
  }

  @Test("should give the draft back when the rows are not stored")
  func givesDraftBack() async throws {
    // Given - the insert fails
    try await db.failWrites("items", on: "attachments", event: "INSERT", message: "disk full")
    let draft = try voiceDraft()

    // When
    await #expect(throws: DatabaseError.self) {
      try await self.repository.createVoiceMessage(Self.message(type: .audio), draft: draft)
    }

    // Then - it is the composer's again, file and key
    #expect(draft.take() != nil)
    #expect(FileManager.default.fileExists(atPath: voiceFileURL.path(percentEncoded: false)))
  }

  // MARK: - iOS

  @Test("should wipe the key taken for the row when the rows are not stored")
  func wipesTakenKeyOnFailure() async throws {
    // Given
    try await db.failWrites("items", on: "attachments", event: "INSERT", message: "disk full")
    let key = SecretBytes(copying: Self.voiceKey)
    let draft = try voiceDraft(key)

    // When
    await #expect(throws: DatabaseError.self) {
      try await self.repository.createVoiceMessage(Self.message(type: .audio), draft: draft)
    }

    // Then - the copy taken is zeroed, the draft's own key kept for the next send
    let copy = try #require(taken.last)
    #expect(copy.key.withUnsafeBytes { $0.allSatisfy { $0 == 0 } })
    #expect(key.withUnsafeBytes { Data($0) } == Self.voiceKey)
  }

  @Test("should drop a type's parameters at the first semicolon, by code point")
  func dropsParametersByCodePoint() {
    #expect(
      OutgoingAttachmentRepositoryImpl.fileMediaType(" Text/Plain ;charset=utf-8") == "text/plain")
    #expect(OutgoingAttachmentRepositoryImpl.fileMediaType("text/plain;\u{301}x") == "text/plain")
    #expect(OutgoingAttachmentRepositoryImpl.fileMediaType("text/plain\u{301};") == nil)
    #expect(OutgoingAttachmentRepositoryImpl.fileMediaType("ΑΣ/Β") == nil)
  }

  // MARK: - fixtures

  private var voiceFileURL: URL { folder.url.appending(path: Self.voiceFile) }

  private func voiceDraft(_ key: SecretBytes = SecretBytes(copying: voiceKey)) throws -> VoiceDraft
  {
    try Data(repeating: 0, count: 64).write(to: voiceFileURL)
    return VoiceDraft(
      localFile: Self.voiceFile, file: voiceFileURL, key: key, size: 20_000, paddedSize: 20_480,
      digest: Self.voiceDigest, durationMs: 7_400, waveform: [4, 80, 160])
  }

  private static func message(id: String = "m-1", type: MessageType = .file) -> Message {
    Message(
      id: id, conversationId: conversationID, senderId: "did:peer:2.Ez6LSour", content: "caption",
      timestamp: 5_000, status: .sending, type: type)
  }
}

/// What each voice draft handed the repository when it was taken, for the check that the copy of
/// the key is wiped.
final class TakenRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var taken: [VoiceDraft.Taken] = []

  func record(_ result: VoiceDraft.Taken?) {
    guard let result else { return }
    lock.withLock { taken.append(result) }
  }

  /// The last draft taken.
  var last: VoiceDraft.Taken? { lock.withLock { taken.last } }
}

/// `GRDBTransactionRunner` that logs `begin` as the transaction's first write and `commit` as its
/// last into the write log of `TestDatabase.logWrites()`: Android's recording runner, whose events
/// a rolled-back transaction takes back with it.
private struct LoggingTransactionRunner: DatabaseTransactionRunner {
  let db: TestDatabase

  func run<R>(isolation: isolated (any Actor)?, _ block: () async throws -> R) async throws -> R {
    try await GRDBTransactionRunner(database: db.database).run(isolation: isolation) {
      try await db.execute("INSERT INTO test_writes(entry) VALUES ('begin')")
      let result = try await block()
      try await db.execute("INSERT INTO test_writes(entry) VALUES ('commit')")
      return result
    }
  }
}
