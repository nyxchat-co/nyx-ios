import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

private typealias Color = TestImages.Color

/// Step 2 of the send pipeline for a picked photo (`docs/protocols/attachments.md`, "On the
/// device"): the source is re-encoded in memory, checked by the guard, given a thumbnail and its
/// dimensions, and only the re-encoded bytes are encrypted into the item's file; no plaintext of it
/// is ever written, `tmp/` included. What the reencoder refuses, a pick that is not an image
/// included, fails and stays an image item: it is never sent as a file with its own bytes. This
/// device's own copy of a photo is encrypted as it is. The port of nyx-android's
/// `ItemPreparerImageTest`, case for case but its API 26 decoder seam (see `docs/parity.md`), over
/// the real SQLCipher database.
@Suite(.timeLimit(.minutes(1)))
final class ItemPreparerImageTests: Sendable {
  static let messageID = "message-1"
  static let itemID = "item-1"
  static let source =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000012345"
  static let copyName = "copy.nyxb"
  static let whistleID = "whistle-1"
  static let whistleMessageID = "whistle-message-1"

  let db: TransferTestDatabase
  let store: TransferStore
  let sources = FakeAttachmentSources()
  let transcoder = FakeVideoTranscoder()
  let cipher = BlobCipher()
  let noBackupDir: URL
  let session = FakeSessionUsable()

  /// A photo as a camera writes it: 64 x 48 stored, shown turned 90° clockwise, with EXIF, GPS,
  /// XMP and a comment.
  let cameraPhoto = TestImages.cameraJpeg(
    TestImages.cornered(64, 48, Color.blue, Color.red), TestImages.orientationRotate90)

  init() async throws {
    db = try TransferTestDatabase()
    store = db.transferStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: noBackupDir, withIntermediateDirectories: true)
    try await db.conversations.insertConversation(testConversation())
    var message = testMessage(Self.messageID)
    message.type = MessageType.image.rawValue
    try await db.messages.insertMessage(message)
  }

  private func preparer(
    _ reencoder: ImageReencoder = ImageReencoder(),
    mediaQuality: FixedMediaQuality = FixedMediaQuality()
  ) -> ItemPreparer {
    ItemPreparer(
      store: store, sources: sources, files: testFileStore(noBackupDir), cipher: cipher,
      reencoder: reencoder, transcoder: transcoder, session: session, mediaQuality: mediaQuality)
  }

  private static func reencoder(_ encoder: BitmapEncoder) -> ImageReencoder {
    ImageReencoder(
      encoder: encoder, maxSourceBytes: ImageReencoder.maxSourceBytes,
      maxOutputBytes: ImageReencoder.maxOutputBytes)
  }

  /// A `PREPARING` image row as the composer stores a picked photo: the provider's type and size,
  /// no name.
  private func pickedPhoto(
    _ bytes: [UInt8], mediaType: String = "image/jpeg", name: String = "1000012345.jpg",
    messageId: String = messageID
  ) async throws -> AttachmentRecord {
    sources.add(Self.source, bytes, mediaType: mediaType, name: name)
    var row = testItem(
      Self.itemID, messageId, .preparing, size: Int64(bytes.count), sourceUri: Self.source)
    row.kind = "IMAGE"
    row.mediaType = mediaType
    row.filename = nil
    try await db.attachments.insertAttachments([row])
    return row
  }

  private func stored() async throws -> AttachmentRecord { try await db.stored(Self.itemID) }

  private func preview() async throws -> AttachmentPreviewRecord? {
    try await db.attachments.getPreview(Self.itemID)
  }

  private func thumb() async throws -> [UInt8] {
    [UInt8](try #require(try await preview()?.thumb))
  }

  private func expectNoTmp(sourceLocation: SourceLocation = #_sourceLocation) {
    let tmp = noBackupDir.appending(path: "tmp").path(percentEncoded: false)
    #expect(
      !FileManager.default.fileExists(atPath: tmp), "tmp/ was created",
      sourceLocation: sourceLocation)
  }

  private func prepared(_ outcome: PrepareOutcome) throws -> AttachmentRecord {
    guard case .prepared(let item) = outcome else {
      Issue.record("not prepared: \(outcome)")
      throw TestFailure("not prepared")
    }
    return item
  }

  /// What `reencoder` makes of `source` on its own: the bytes the item's blob must hold.
  private func reencoded(_ reencoder: ImageReencoder, _ source: [UInt8]) throws -> [UInt8] {
    let (outcome, bytes) = try ImageChecks.reencode(source, with: reencoder)
    try ImageChecks.reencoded(outcome).close()
    return bytes
  }

  /// A picked photo the preparer refused: still an image item as the composer stored it, nothing
  /// encrypted, kept or released.
  private func expectRefusedAsPhoto(_ outcome: PrepareOutcome) async throws {
    #expect(outcome == .failed(.prepareFailed))
    let stored = try await stored()
    #expect(stored.kind == "IMAGE")
    #expect(stored.filename == nil)
    #expect(stored.transferState == TransferState.preparing.rawValue)
    #expect(stored.localFile == nil)
    #expect(stored.blobKey == nil)
    #expect(stored.sourceUri == Self.source)
    #expect(sources.released.isEmpty)
    #expect(try await preview() == nil)
    #expect(
      try await db.messages.getMessageById(Self.messageID)?.type == MessageType.image.rawValue)
    #expect(filesOnDisk(noBackupDir).isEmpty)
    expectNoTmp()
  }

  // MARK: - A picked photo

  @Test("should encrypt only the re-encoded photo and store its dimensions and thumbnail")
  func preparesAPhoto() async throws {
    try await expectPhotoPrepared(ImageReencoder())
  }

  // MARK: - The media quality

  /// A photo of 3 000 x 2 000: more than a standard photo's long edge, less than an HD one's.
  private var largePhoto: [UInt8] { TestImages.encode(TestImages.gradient(3_000, 2_000), .jpeg) }

  @Test(
    "should prepare a photo at the level Settings holds: 2 560 px at standard, as it is at HD",
    arguments: [(MediaQuality.standard, 2_560, 1_707), (MediaQuality.hd, 3_000, 2_000)])
  func preparesAtTheChosenLevel(quality: MediaQuality, width: Int, height: Int) async throws {
    let row = try await pickedPhoto(largePhoto)
    let levels = FixedMediaQuality(quality)

    let outcome = try await preparer(mediaQuality: levels).prepare(row)

    let stored = try prepared(outcome)
    #expect(stored.width == width && stored.height == height)
    let decoded = try ImageChecks.decoded(try decryptedItem(stored, in: noBackupDir))
    #expect(decoded.width == width && decoded.height == height)
    #expect(levels.reads == 1)
  }

  @Test("should write the HD photo the reencoder makes at HD, not the standard one")
  func hdBytesAreTheHdEncoding() async throws {
    let row = try await pickedPhoto(largePhoto)

    let outcome = try await preparer(mediaQuality: FixedMediaQuality(.hd)).prepare(row)

    let plaintext = try decryptedItem(try prepared(outcome), in: noBackupDir)
    let (hdOutcome, hd) = try ImageChecks.reencode(largePhoto, quality: .hd)
    try ImageChecks.reencoded(hdOutcome).close()
    #expect(plaintext == hd)
  }

  @Test("should read the level when the preparation starts, so a change afterwards is not seen")
  func readsTheLevelOnce() async throws {
    let row = try await pickedPhoto(largePhoto)
    let levels = FixedMediaQuality(.hd)

    _ = try await preparer(mediaQuality: levels).prepare(row)

    #expect(levels.reads == 1)
  }

  @Test("should send a whistle thread's photo at standard whatever Settings holds, reading nothing")
  func whistleIsAlwaysStandard() async throws {
    try await db.conversations.insertConversation(testConversation(Self.whistleID, type: .whistle))
    var message = testMessage(Self.whistleMessageID, conversationId: Self.whistleID)
    message.type = MessageType.image.rawValue
    try await db.messages.insertMessage(message)
    let row = try await pickedPhoto(largePhoto, messageId: Self.whistleMessageID)
    let levels = FixedMediaQuality(.hd)

    let outcome = try await preparer(mediaQuality: levels).prepare(row)

    let stored = try prepared(outcome)
    #expect((stored.width, stored.height) == (2_048, 1_344))
    #expect(levels.reads == 0)
  }

  @Test("should prepare an HD photo that comes to too many bytes again at standard")
  func hdOverTheCapFallsBackToStandard() async throws {
    // Given - a cap between what the photo comes to at standard and at HD
    let (standardOutcome, standard) = try ImageChecks.reencode(largePhoto, quality: .standard)
    let (hdOutcome, hd) = try ImageChecks.reencode(largePhoto, quality: .hd)
    try ImageChecks.reencoded(standardOutcome).close()
    try ImageChecks.reencoded(hdOutcome).close()
    #expect(hd.count > standard.count)
    let capped = ImageReencoder(
      encoder: .platform, maxSourceBytes: ImageReencoder.maxSourceBytes,
      maxOutputBytes: (standard.count + hd.count) / 2)
    let row = try await pickedPhoto(largePhoto)

    // When
    let outcome = try await preparer(capped, mediaQuality: FixedMediaQuality(.hd)).prepare(row)

    // Then - sent, at standard
    let stored = try prepared(outcome)
    #expect((stored.width, stored.height) == (2_560, 1_707))
    #expect(try decryptedItem(stored, in: noBackupDir) == standard)
  }

  @Test("should fail a photo that is too large at standard too, as before")
  func standardOverTheCapFails() async throws {
    let capped = ImageReencoder(
      encoder: .platform, maxSourceBytes: ImageReencoder.maxSourceBytes, maxOutputBytes: 1_000)
    let row = try await pickedPhoto(largePhoto)

    let outcome = try await preparer(capped, mediaQuality: FixedMediaQuality(.hd)).prepare(row)

    try await expectRefusedAsPhoto(outcome)
  }

  @Test("should retry later, and fail nothing, while the level cannot be read")
  func unreadableLevelRetries() async throws {
    let row = try await pickedPhoto(largePhoto)
    let levels = FixedMediaQuality(.hd)
    levels.unreadable = true

    let outcome = try await preparer(mediaQuality: levels).prepare(row)

    guard case .retry = outcome else {
      Issue.record("not retried: \(outcome)")
      return
    }
    let stored = try await stored()
    #expect(stored.transferState == TransferState.preparing.rawValue)
    #expect(stored.sourceUri == Self.source)
    #expect(sources.released.isEmpty)
    #expect(filesOnDisk(noBackupDir).isEmpty)
    expectNoTmp()
  }

  @Test("should not read the level once the session has ended")
  func endedSessionReadsNoLevel() async throws {
    let row = try await pickedPhoto(largePhoto)
    let levels = FixedMediaQuality(.hd)
    session.usable = false

    await #expect(throws: CancellationError.self) {
      _ = try await preparer(mediaQuality: levels).prepare(row)
    }

    #expect(levels.reads == 0)
  }

  @Test(
    "should prepare a whistle thread's photo to the whistle geometry, with its thumbnail and guard as for any photo"
  )
  func preparesAWhistlePhoto() async throws {
    // Given - the same camera photo, sent in a whistle thread
    try await db.conversations.insertConversation(testConversation(Self.whistleID, type: .whistle))
    var message = testMessage(Self.whistleMessageID, conversationId: Self.whistleID)
    message.type = MessageType.image.rawValue
    try await db.messages.insertMessage(message)
    let row = try await pickedPhoto(
      cameraPhoto, name: "IMG_0042.jpg", messageId: Self.whistleMessageID)

    // When
    let outcome = try await preparer().prepare(row)

    // Then - 1 536 x 2 048 as shown, in the row and in the blob
    let stored = try prepared(outcome)
    #expect(stored.width == 1_536 && stored.height == 2_048)
    let plaintext = try decryptedItem(stored, in: noBackupDir)
    let decoded = try ImageChecks.decoded(plaintext)
    #expect(decoded.width == 1_536 && decoded.height == 2_048)
    #expect(ContainerMetadataGuard.checkImage(plaintext) == .clean)
    // ...and its thumbnail made from it, within 128 px and 2 048 bytes
    let thumb = try await thumb()
    let frame = try #require(MediaSniffer.jpegFrame(thumb))
    #expect(thumb.count <= 2_048 && frame.isBaseline && frame.width == 96 && frame.height == 128)
  }

  private func expectPhotoPrepared(_ reencoder: ImageReencoder) async throws {
    // Given
    let row = try await pickedPhoto(cameraPhoto)

    // When
    let outcome = try await preparer(reencoder).prepare(row)

    // Then - the row: ENCRYPTED as the picture is shown, 48 x 64, its source cleared and its grant
    // given back
    let stored = try await stored()
    #expect(try prepared(outcome) == stored)
    #expect(stored.transferState == TransferState.encrypted.rawValue)
    #expect(stored.kind == "IMAGE")
    #expect(stored.mediaType == "image/jpeg")
    #expect(stored.sniffedType == "image/jpeg")
    #expect(stored.width == 48 && stored.height == 64)
    #expect(stored.sourceUri == nil)
    #expect(sources.released == [Self.source])

    // ...the blob: exactly the re-encoded bytes, none of the camera's metadata
    let plaintext = try decryptedItem(stored, in: noBackupDir)
    #expect(try reencoded(reencoder, cameraPhoto) == plaintext)
    #expect(Int64(plaintext.count) == stored.size)
    #expect(try BlobBuckets.pad(stored.size) == stored.paddedSize)
    let name = try #require(stored.localFile)
    #expect(try sha256(of: noBackupDir.appending(path: "attachments/\(name)")) == stored.digest)
    #expect(ContainerMetadataGuard.checkImage(plaintext) == .clean)
    let decoded = try ImageChecks.decoded(plaintext)
    #expect(decoded.width == 48 && decoded.height == 64)

    // ...the thumbnail, in its own table
    let thumb = try await thumb()
    #expect(thumb.count <= 2_048)
    let frame = try #require(MediaSniffer.jpegFrame(thumb))
    #expect(frame.isBaseline && frame.width == 48 && frame.height == 64)

    // ...and no plaintext on disk: attachments/ holds only the ciphertext, and tmp/ never existed
    #expect(filesOnDisk(noBackupDir) == ["attachments/\(name)"])
    expectNoTmp()
  }

  @Test("should re-encode a still WebP picked as a photo into a JPEG, leaving its EXIF behind")
  func reencodesAWebp() async throws {
    // Given - a WebP whose EXIF chunk carries GPS and a comment, as an editor exports one; a
    // lossless one (`TestWebp`), where Android's is lossy: ImageIO cannot write WebP
    let exifSegment = TestImages.exifSegment(
      1, TestImages.encode(TestImages.gradient(16, 12), .jpeg, quality: 50))
    let webp = TestImages.webpWithExif(
      TestImages.encode(TestImages.cornered(64, 48, Color.blue, Color.red), .webp, quality: 95),
      64, 48, Array(exifSegment[10...]))
    let row = try await pickedPhoto(webp, mediaType: "image/webp", name: "edited.webp")

    // When
    let stored = try prepared(try await preparer().prepare(row))

    // Then - an image item of the re-encoded JPEG, with its thumbnail, and none of the EXIF
    #expect(stored.kind == "IMAGE" && stored.mediaType == "image/jpeg")
    #expect(stored.sniffedType == "image/jpeg")
    #expect(stored.filename == nil)
    #expect(stored.width == 64 && stored.height == 48)
    let plaintext = try decryptedItem(stored, in: noBackupDir)
    #expect(try reencoded(ImageReencoder(), webp) == plaintext)
    #expect(ContainerMetadataGuard.checkImage(plaintext) == .clean)
    #expect(!ImageChecks.contains(plaintext, TestImages.userComment))
    #expect(try await !thumb().isEmpty)
    #expect(sources.released == [Self.source])
    expectNoTmp()
  }

  @Test(
    "should refuse a picked HEIC it cannot decode, never sending it as a file with its own bytes")
  func refusesAnUndecodableHeic() async throws {
    // Given - an HEIC from the picker that no decoder reads
    let heic = [0, 0, 0, 0x18] + Array("ftypheic".utf8) + seededBytes(5_000, seed: 1)
    let row = try await pickedPhoto(heic, mediaType: "image/heic", name: "20261005_143012.heic")

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    try await expectRefusedAsPhoto(outcome)
  }

  @Test("should send an animated GIF picked as a photo as a sanitized image under its own type")
  func sanitizesAnAnimatedGif() async throws {
    // Given - two frames
    let gif = TestImages.gif(16, 16, frames: 2)
    let row = try await pickedPhoto(gif, mediaType: "image/gif", name: "dance.gif")

    // When
    let outcome = try await preparer().prepare(row)

    // Then - the blob is the sanitizer's rewrite, which a second rewrite leaves alone
    let stored = try prepared(outcome)
    #expect(stored.kind == "IMAGE")
    #expect(stored.mediaType == "image/gif")
    #expect(stored.transferState == TransferState.encrypted.rawValue)
    #expect(stored.width == 16 && stored.height == 16)
    let plaintext = try decryptedItem(stored, in: noBackupDir)
    let sanitized = try #require(AnimatedImageSanitizer.sanitize(gif))
    #expect(plaintext == sanitized.bytes)
    #expect(AnimatedImageSanitizer.sanitize(plaintext)?.bytes == plaintext)
    #expect(try await !thumb().isEmpty)
    #expect(sources.released == [Self.source])
    expectNoTmp()
  }

  @Test("should never take the animated path for a GIF picked in a whistle thread")
  func reencodesAnAnimationInAWhistle() async throws {
    try await db.conversations.insertConversation(testConversation(Self.whistleID, type: .whistle))
    var message = testMessage(Self.whistleMessageID, conversationId: Self.whistleID)
    message.type = MessageType.image.rawValue
    try await db.messages.insertMessage(message)
    let row = try await pickedPhoto(
      TestImages.gif(16, 12, frames: 2), mediaType: "image/gif", name: "dance.gif",
      messageId: Self.whistleMessageID)

    #expect(try await preparer().prepare(row) == .failed(.prepareFailed))
  }

  @Test("should send a still PNG over the animated cap as a still, not fail it as too large")
  func sendsAnOversizeStillPng() async throws {
    let png = TestImages.encode(TestImages.cornered(32, 24, Color.blue, Color.red), .png)
    let oversize = TestImages.withChunkAfterIhdr(
      png, "tEXt", [UInt8](repeating: 0x20, count: AnimatedImageTypes.maxBytes + 1_024))
    let row = try await pickedPhoto(oversize, mediaType: "image/png", name: "shot.png")

    let stored = try prepared(try await preparer().prepare(row))

    #expect(["image/jpeg", "image/png"].contains(stored.mediaType))
  }

  @Test("should fail an animated GIF over the cap as too large rather than send it as a still")
  func failsAnOversizeAnimation() async throws {
    let gif = TestImages.gif(16, 16, frames: 2)
    let padding: [UInt8] = [0x21, 0xFE, 1, 0, 0]
    let oversize =
      Array(gif.dropLast())
      + (0..<AnimatedImageTypes.maxBytes).map { padding[$0 % padding.count] } + [0x3B]
    let row = try await pickedPhoto(oversize, mediaType: "image/gif", name: "dance.gif")

    #expect(try await preparer().prepare(row) == .failed(.tooLarge))
  }

  @Test("should refuse a non-image picked as a photo rather than send it as a file")
  func refusesANonImage() async throws {
    // Given
    let row = try await pickedPhoto(
      Array("%PDF-1.7\n".utf8) + seededBytes(2_000, seed: 3), mediaType: "image/jpeg",
      name: "scan.jpg")

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    try await expectRefusedAsPhoto(outcome)
  }

  // MARK: - No plaintext on disk

  @Test(
    "should write nothing of a photo while it is encoded, and stop without a file when the lock comes after the last read"
  )
  func writesNothingWhileEncoding() async throws {
    // Given - an encoder that lists the files on disk as it runs, and a lock right after the
    // source's last read
    let noBackupDir = noBackupDir
    let onDiskWhileEncoding = OSAllocatedUnfairLock<[[String]]>(initialState: [])
    let watching = BitmapEncoder { image, format, quality, output in
      let onDisk = filesOnDisk(noBackupDir)
      onDiskWhileEncoding.withLock { $0.append(onDisk) }
      return BitmapEncoder.platform.encode(image, format, quality, output)
    }
    let session = session
    sources.onOpen { _, source in LockingAtEnd(source) { session.usable = false } }
    // Past the sniffer's head, so the end comes on the reencoder's last read, not inside the head
    let photo = TestImages.cameraJpeg(TestImages.noise(200, 150), TestImages.orientationRotate90)
    #expect(photo.count > 4 * MediaSniffer.headSize)
    let row = try await pickedPhoto(photo)

    // When
    let preparer = preparer(Self.reencoder(watching))
    await #expect(throws: CancellationError.self) { try await preparer.prepare(row) }

    // Then - the photo was decoded and encoded after the lock, with nothing written while it was
    #expect(onDiskWhileEncoding.withLock { $0 } == [[]])
    // ...and nothing written since: no tmp/, no ciphertext, no key, no preview, the grant kept
    #expect(filesOnDisk(noBackupDir).isEmpty)
    expectNoTmp()
    let stored = try await stored()
    #expect(stored.blobKey == nil)
    #expect(stored.transferState == TransferState.preparing.rawValue)
    #expect(try await preview() == nil)
    #expect(sources.released.isEmpty)
  }

  @Test(
    "should fail for good, leaving nothing on disk, when the photo's header names more than 100 MP")
  func refusesOver100MP() async throws {
    // Given - a header written byte by byte; no pixel data of that size exists
    let row = try await pickedPhoto(TestJpeg.header(width: 10_001, height: 10_000))

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    #expect(outcome == .failed(.prepareFailed))
    let stored = try await stored()
    #expect(stored.transferState == TransferState.preparing.rawValue)
    #expect(stored.localFile == nil)
    #expect(stored.sourceUri == Self.source)
    #expect(sources.released.isEmpty)
    #expect(try await preview() == nil)
    #expect(filesOnDisk(noBackupDir).isEmpty)
    expectNoTmp()
  }

  @Test("should fail for good when the re-encoded photo carries metadata, sending nothing of it")
  func refusesMetadataInTheOutput() async throws {
    // Given - an encoder that regressed into writing an APP1 segment: an XMP one, where Android's
    // is an empty Exif one, which the encoder's sink drops on iOS (see `docs/parity.md`)
    let xmp = TestImages.segment(0xE1, Array("http://ns.adobe.com/xap/1.0/\0<x:xmpmeta/>".utf8))
    let tagging = writingEncoder { image, format, quality in
      TestImages.withSegmentAfterSoi(platformBytes(image, format, quality), xmp)
    }
    let row = try await pickedPhoto(cameraPhoto)

    // When
    let outcome = try await preparer(Self.reencoder(tagging)).prepare(row)

    // Then
    #expect(outcome == .failed(.prepareFailed))
    #expect(try await stored().blobKey == nil)
    #expect(try await preview() == nil)
    #expect(filesOnDisk(noBackupDir).isEmpty)
    expectNoTmp()
  }

  @Test(
    "should stop reading the photo once the session is no longer usable, leaving no plaintext behind"
  )
  func stopsReadingWithoutSession() async throws {
    // Given - a photo of several reads, and a logout on the second
    let large = TestImages.encode(TestImages.noise(512, 512), .jpeg, quality: 95)
    #expect(large.count > 200_000)
    let counted = LastCounted()
    let session = session
    sources.onOpen { _, source in
      counted.wrap(source) { reads in if reads == 2 { session.usable = false } }
    }
    let row = try await pickedPhoto(large)

    // When
    let preparer = preparer()
    await #expect(throws: CancellationError.self) { try await preparer.prepare(row) }

    // Then
    #expect(counted.reads == 2)
    #expect(filesOnDisk(noBackupDir).isEmpty)
    expectNoTmp()
    #expect(try await stored().blobKey == nil)
  }

  @Test("should write no preview for an item a permanent failure moved while it was prepared")
  func writesNoPreviewAfterAPermanentFailure() async throws {
    // Given - another item of the message fails for good while this photo is read
    let store = store
    sources.onOpen { _, source in
      CountingReads(source) { reads in
        if reads == 1 { _ = try runBlocking { try await store.failMessage(Self.messageID) } }
      }
    }
    let row = try await pickedPhoto(cameraPhoto)

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    #expect(outcome == .failed(.prepareFailed))
    #expect(try await stored().transferState == TransferState.failed.rawValue)
    #expect(try await preview() == nil)
    #expect(filesOnDisk(noBackupDir).isEmpty)
    expectNoTmp()
  }

  // MARK: - This device's own copy

  @Test("should encrypt this device's own copy of a photo as it is, without re-encoding it")
  func encryptsTheOwnCopyAsItIs() async throws {
    // Given - the copy of a photo sent before, past its replay window; its bytes are output
    // already
    let copy = try sealObject(cameraPhoto, key: Data(repeating: 4, count: 32))
    try FileManager.default.createDirectory(
      at: noBackupDir.appending(path: "attachments"), withIntermediateDirectories: true)
    try Data(copy.bytes).write(to: noBackupDir.appending(path: "attachments/\(Self.copyName)"))
    var row = testItem(
      Self.itemID, Self.messageID, .preparing, size: copy.size, paddedSize: copy.paddedSize,
      sourceUri: Self.copyName, blobKey: copy.key)
    row.kind = "IMAGE"
    row.mediaType = "image/jpeg"
    row.filename = nil
    row.width = 48
    row.height = 64
    try await db.attachments.insertAttachments([row])

    // When
    let outcome = try await preparer().prepare(row)

    // Then - the same bytes under a new key, the kind and dimensions kept
    let stored = try prepared(outcome)
    #expect(try decryptedItem(stored, in: noBackupDir) == cameraPhoto)
    #expect(stored.blobKey != copy.key)
    #expect(stored.kind == "IMAGE" && stored.mediaType == "image/jpeg")
    #expect(stored.width == 48 && stored.height == 64)
    expectNoTmp()
  }
}

/// Passes `source` through, and runs `onEnd` when a read reports its end: Android's
/// `LockingAtEnd`.
private final class LockingAtEnd: BlobByteSource {
  private let source: any BlobByteSource
  private let onEnd: () -> Void

  init(_ source: any BlobByteSource, onEnd: @escaping () -> Void) {
    self.source = source
    self.onEnd = onEnd
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let read = try source.read(into: buffer)
    if read == 0 { onEnd() }
    return read
  }
}
