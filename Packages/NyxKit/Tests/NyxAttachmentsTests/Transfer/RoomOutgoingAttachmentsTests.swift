import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `RoomOutgoingAttachments` (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"): the descriptor built from the uploaded items, under the whistle
/// names in a whistle thread, the members of a group that take it and the fallback text of the
/// rest, what the stale sweep does with a message, and the rows and files a deletion takes.
///
/// nyx-android checks these through `MessageRepositoryImplAttachmentTest`, a test of
/// `MessageRepositoryImpl`'s send, resend and delete paths, which S10.6 ports with that repository;
/// these cases check the same expectations on `RoomOutgoingAttachments` alone, over the real
/// SQLCipher database (`docs/parity.md`).
@Suite(.timeLimit(.minutes(1)))
final class RoomOutgoingAttachmentsTests: Sendable {
  static let messageID = "message-1"
  static let itemID = "item-1"
  static let bobDID = "did:peer:2.Ez6LSbobPairwise"
  static let carolDID = "did:peer:2.Ez6LScarolGroup"
  static let daveDID = "did:peer:2.Ez6LSdaveGroup"
  static let fallbackLine =
    "Sent a file that couldn't be delivered to this device. Updating Nyx may help."
  static let padded: Int64 = 30_720
  static let thumb = Data(TestJpeg.header(width: 128, height: 96))

  let db: TransferTestDatabase
  let noBackupDir: URL
  let sources = FakeAttachmentSources()

  init() async throws {
    db = try TransferTestDatabase()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: noBackupDir, withIntermediateDirectories: true)
    try await db.conversations.insertConversation(testConversation())
  }

  private var attachmentsDir: URL { noBackupDir.appending(path: "attachments") }

  private func outgoing() -> RoomOutgoingAttachments {
    RoomOutgoingAttachments(
      attachmentStore: db.attachments, sources: sources,
      files: AttachmentFileStore(referencedFileNames: { [] }, directory: noBackupDir),
      transfers: { throw TestFailure("no transfer layer") },
      fallbackLine: { $0 == .file ? Self.fallbackLine : "other" })
  }

  /// The item every case starts from: a file of 30 000 bytes, uploaded.
  private static func uploadedItem(
    _ id: String = itemID, index: Int = 0, filename: String? = "report.pdf"
  ) -> AttachmentRecord {
    var item = testItem(
      id, messageID, .uploaded, index: index, size: 30_000, paddedSize: padded,
      localFile: "a.nyxb", blobId: testBlobID, blobKey: Data(repeating: 1, count: 32),
      digest: Data(repeating: 2, count: 32), uploadedAt: 1)
    item.filename = filename
    return item
  }

  private func message(_ items: [AttachmentRecord]) async throws {
    try await db.messages.insertMessage(testMessage(Self.messageID))
    try await db.attachments.insertAttachments(items)
  }

  private func payload(
    caption: String = "The second page", recipients: [String] = [bobDID],
    type: ConversationType = .direct
  ) async throws -> AttachmentPayload {
    try #require(
      try await outgoing().payloadOf(
        Self.messageID, caption: caption, recipientDids: recipients, conversationType: type))
  }

  private static func items(_ payload: AttachmentPayload) throws -> [JSONObject] {
    try #require(payload.descriptor["items"]?.arrayValue).map { try #require($0?.objectValue) }
  }

  // MARK: - the descriptor

  @Test("should build the descriptor of the uploaded items, with the caption, for the peer")
  func buildsDescriptor() async throws {
    // Given
    try await message([Self.uploadedItem()])

    // When
    let payload = try await payload()

    // Then - the caption and the item, to Bob
    #expect(payload.descriptor["v"]?.integerValue == 1)
    #expect(payload.descriptor["text"]?.stringValue == "The second page")
    let item = try #require(try Self.items(payload).first)
    #expect(item["kind"]?.stringValue == "file")
    #expect(item["blob"]?.stringValue == testBlobID)
    #expect(item["alg"]?.stringValue == "nyx-blob-1")
    #expect(item["key"]?.stringValue == Base64Url.encode(Data(repeating: 1, count: 32)))
    #expect(item["digest"]?.stringValue == Base64Url.encode(Data(repeating: 2, count: 32)))
    #expect(item["size"]?.integerValue == 30_000)
    #expect(item["padded_size"]?.integerValue == Self.padded)
    #expect(payload.descriptorRecipients == [Self.bobDID])
    // ...the caption stays in the message row
    #expect(try await db.messages.getMessageById(Self.messageID)?.content == "")
  }

  @Test("should build a voice note's descriptor with its duration and waveform, and no text")
  func buildsVoiceDescriptor() async throws {
    // Given - the item and preview the voice path stores, uploaded
    var voice = Self.uploadedItem(filename: nil)
    voice.kind = AttachmentKind.voice.rawValue
    voice.mediaType = "audio/mp4"
    voice.durationMs = 7_400
    try await message([voice])
    try await db.attachments.insertPreview(
      AttachmentPreviewRecord(attachmentId: Self.itemID, waveform: Data([4, 80, 160])))

    // When
    let payload = try await payload(caption: "")

    // Then
    #expect(payload.descriptor["text"] == nil)
    let item = try #require(try Self.items(payload).first)
    #expect(item["kind"]?.stringValue == "voice")
    #expect(item["media_type"]?.stringValue == "audio/mp4")
    #expect(item["duration_ms"]?.integerValue == 7_400)
    #expect(item["waveform"]?.stringValue == Base64Url.encode(Data([4, 80, 160])))
    #expect(item["filename"] == nil)
  }

  @Test("should build nothing while an item is not uploaded, or for a message with no items")
  func buildsNothingUntilUploaded() async throws {
    // Given - a text, then one item uploaded and one still uploading
    try await db.messages.insertMessage(testMessage(Self.messageID))
    let outgoing = outgoing()

    // When / Then
    #expect(
      try await outgoing.payloadOf(
        Self.messageID, caption: "", recipientDids: [Self.bobDID], conversationType: .direct)
        == nil)
    #expect(try await !outgoing.hasItems(Self.messageID))

    // When
    var uploading = Self.uploadedItem("item-2", index: 1)
    uploading.transferState = TransferState.uploading.rawValue
    uploading.uploadedAt = nil
    try await db.attachments.insertAttachments([Self.uploadedItem(), uploading])

    // Then
    #expect(try await outgoing.hasItems(Self.messageID))
    #expect(
      try await outgoing.payloadOf(
        Self.messageID, caption: "", recipientDids: [Self.bobDID], conversationType: .direct)
        == nil)
  }

  @Test("should keep a direct file's picked name and leave a direct file with none unnamed")
  func keepsDirectNames() async throws {
    // Given
    var unnamed = Self.uploadedItem("item-2", index: 1, filename: nil)
    unnamed.sniffedType = "application/pdf"
    try await message([Self.uploadedItem(), unnamed])

    // When
    let items = try Self.items(try await payload(caption: ""))

    // Then
    #expect(items[0]["filename"]?.stringValue == "report.pdf")
    #expect(items[1]["filename"] == nil)
  }

  @Test("should name a whistle file it holds no name for generically, and a photo under none")
  func namesWhistleItemsGenerically() async throws {
    // Given - a file the source did not keep the name of, sniffed as a PDF, and a photo
    var file = Self.uploadedItem(filename: nil)
    file.mediaType = "application/octet-stream"
    file.sniffedType = "application/pdf"
    var photo = Self.uploadedItem("item-2", index: 1, filename: "IMG_0042.jpg")
    photo.kind = AttachmentKind.image.rawValue
    photo.mediaType = "image/jpeg"
    photo.width = 2_048
    photo.height = 1_536
    try await message([file, photo])

    // When
    let payload = try await payload(caption: "", type: .whistle)

    // Then - to the thread DID
    #expect(payload.descriptorRecipients == [Self.bobDID])
    let items = try Self.items(payload)
    #expect(items[0]["filename"]?.stringValue == "document.pdf")
    #expect(items[1]["filename"] == nil)
  }

  @Test(
    "should name a whistle file by the name the source kept, and generically by its claim when its bytes said nothing"
  )
  func namesWhistleFilesByClaim() async throws {
    // Given
    var claimed = Self.uploadedItem("item-2", index: 1, filename: nil)
    claimed.mediaType = "text/plain"
    claimed.sniffedType = "application/octet-stream"
    var unknown = Self.uploadedItem("item-3", index: 2, filename: nil)
    unknown.mediaType = "application/octet-stream"
    unknown.sniffedType = nil
    try await message([Self.uploadedItem(filename: "Kept name.pdf"), claimed, unknown])

    // When
    let items = try Self.items(try await payload(caption: "", type: .whistle))

    // Then
    #expect(
      items.map { $0["filename"]?.stringValue } == [
        "Kept name.pdf", "document.txt", "document.bin",
      ])
  }

  // MARK: - groups

  @Test("should send the descriptor to every member, whatever features they have announced")
  func sendsToEveryMember() async throws {
    try await message([Self.uploadedItem()])

    let payload = try await payload(recipients: [Self.carolDID, Self.daveDID], type: .group)

    #expect(payload.descriptorRecipients == [Self.carolDID, Self.daveDID])
    #expect(payload.fallbackText == "The second page\n\n\(Self.fallbackLine)")
  }

  @Test("should name each recipient once, as it comes first")
  func namesRecipientsOnce() async throws {
    // Given
    try await message([Self.uploadedItem()])

    // When / Then
    #expect(
      try await payload(
        recipients: [Self.daveDID, Self.carolDID, Self.daveDID], type: .group
      ).descriptorRecipients == [Self.daveDID, Self.carolDID])
    #expect(
      try await payload(recipients: [Self.bobDID, Self.bobDID]).descriptorRecipients == [
        Self.bobDID
      ])
  }

  @Test("should leave out the thumbnails in a group of more than 32 members, us included")
  func dropsThumbnailsInLargeGroups() async throws {
    // Given - a photo with its thumbnail
    var photo = Self.uploadedItem(filename: nil)
    photo.kind = AttachmentKind.image.rawValue
    photo.mediaType = "image/jpeg"
    photo.width = 2_048
    photo.height = 1_536
    try await message([photo])
    try await db.attachments.insertPreview(
      AttachmentPreviewRecord(attachmentId: Self.itemID, thumb: Self.thumb))
    let members = (0..<32).map { "did:peer:2.Ez6LSmember\($0)" }

    // When / Then - 31 others and us: kept
    let kept = try Self.items(
      try await payload(recipients: Array(members.prefix(31)), type: .group))
    #expect(kept[0]["thumb"]?.stringValue == Base64Url.encode(Self.thumb))

    // When / Then - 32 others and us: left out
    let dropped = try Self.items(try await payload(recipients: members, type: .group))
    #expect(dropped[0]["thumb"] == nil)
    #expect(dropped[0]["width"]?.integerValue == 2_048)

    // ...and kept in a direct conversation, whatever it is sent to
    let direct = try Self.items(try await payload(recipients: members))
    #expect(direct[0]["thumb"] != nil)
  }

  // MARK: - the stale sweep

  @Test("should leave a stale message with an item in transfer to the transfer layer")
  func leavesItemInTransfer() async throws {
    // Given - its item still uploading
    var uploading = Self.uploadedItem()
    uploading.transferState = TransferState.uploading.rawValue
    uploading.uploadedAt = nil
    try await message([uploading])

    // When / Then
    #expect(try await outgoing().staleState(Self.messageID) == .inTransfer)
  }

  @Test("should fail a stale message whose preparing item lost its source grant")
  func failsLostGrant() async throws {
    // Given - a grant that went with the process that picked the file
    try await message([
      testItem(Self.itemID, Self.messageID, .preparing, sourceUri: "content://x/1")
    ])

    // When / Then
    #expect(try await outgoing().staleState(Self.messageID) == .sourceLost)
  }

  @Test("should keep a stale message whose preparing item still holds its grant")
  func keepsHeldGrant() async throws {
    // Given
    sources.add("content://x/1", [1, 2, 3])
    try await message([
      testItem(Self.itemID, Self.messageID, .preparing, sourceUri: "content://x/1")
    ])

    // When / Then
    #expect(try await outgoing().staleState(Self.messageID) == .inTransfer)
  }

  @Test(
    "should keep a stale message whose item is encrypted again from this device's copy only while the copy is there"
  )
  func keepsOwnCopyWhileThere() async throws {
    // Given - a message sent again past its window, its item still to encrypt from the copy
    try await message([
      testItem(
        Self.itemID, Self.messageID, .preparing, size: 30_000, paddedSize: Self.padded,
        sourceUri: "a.nyxb", blobKey: Data(repeating: 1, count: 32))
    ])
    let copy = try ciphertextFile(attachmentsDir, "a.nyxb", 10)
    let outgoing = outgoing()

    // When / Then - the copy there is the transfer layer's own
    #expect(try await outgoing.staleState(Self.messageID) == .inTransfer)

    // When / Then - the copy gone: lost, as a source is
    try FileManager.default.removeItem(at: copy)
    #expect(try await outgoing.staleState(Self.messageID) == .sourceLost)
  }

  @Test("should settle a stale message whose items are all uploaded as a text, for the outbox")
  func settlesUploadedAsText() async throws {
    // Given - a process death between the last upload and the dispatch
    try await message([Self.uploadedItem()])

    // When / Then
    #expect(try await outgoing().staleState(Self.messageID) == StaleAttachments.none)
  }

  // MARK: - deletion

  @Test("should delete a message's items and previews, and name the files they held")
  func deletesItemsOf() async throws {
    // Given - an uploaded item, and one still to encrypt again from this device's copy
    try await message([
      Self.uploadedItem(),
      testItem(
        "item-2", Self.messageID, .preparing, index: 1, sourceUri: "b.nyxb",
        blobKey: Data(repeating: 1, count: 32)),
      testItem("item-3", Self.messageID, .preparing, index: 2, sourceUri: "content://x/1"),
    ])
    try await db.attachments.insertPreview(
      AttachmentPreviewRecord(attachmentId: Self.itemID, thumb: Self.thumb))

    // When
    let files = try await outgoing().deleteItemsOf(Self.messageID)

    // Then - the files to delete, never the picked source
    #expect(files == ["a.nyxb", "b.nyxb"])
    #expect(try await db.attachments.getAttachmentsForMessage(Self.messageID).isEmpty)
    #expect(try await db.attachments.getPreview(Self.itemID) == nil)
  }

  @Test("should delete only the files named, and let go of the sources named")
  func deletesNamedFilesAndReleasesSources() async throws {
    // Given
    let file = try ciphertextFile(attachmentsDir, "a.nyxb", 100)
    let part = try ciphertextFile(attachmentsDir, "a.nyxb.part", 100)
    let other = try ciphertextFile(attachmentsDir, "other.nyxb", 100)
    sources.add("content://x/1", [1])
    let outgoing = outgoing()

    // When
    try await outgoing.deleteLocalFiles(["a.nyxb"])
    outgoing.releaseSources(["content://x/1"])

    // Then
    let manager = FileManager.default
    #expect(!manager.fileExists(atPath: file.path(percentEncoded: false)))
    #expect(!manager.fileExists(atPath: part.path(percentEncoded: false)))
    #expect(manager.fileExists(atPath: other.path(percentEncoded: false)))
    #expect(sources.released == ["content://x/1"])
  }

  @Test("should line each kind up with its own fallback key")
  func fallbackLines() {
    #expect(
      AttachmentKind.allCases.map(RoomOutgoingAttachments.fallbackLineOf) == [
        .attachmentFallbackPhoto, .attachmentFallbackVideo, .attachmentFallbackVoice,
        .attachmentFallbackFile,
      ])
  }
}
