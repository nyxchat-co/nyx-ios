import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The in-app camera's path through step 2 of the send pipeline (`docs/protocols/attachments.md`,
/// "On the device", "Camera photos"): a frame kept in memory is read like a picked photo,
/// re-encoded, encrypted into the item's file with nothing of it written as plaintext, and dropped
/// from memory once the item is `ENCRYPTED`; a frame the app lock dropped first fails as "Source no
/// longer available". The port of nyx-android's `ItemPreparerCapturedFrameTest`, case for case,
/// over the real SQLCipher database; the picker's sources behind `CapturedFrameSources` are an
/// empty `FakeAttachmentSources`, where Android's are its `ContentResolverAttachmentSources`.
@Suite(.timeLimit(.minutes(1)))
final class ItemPreparerCapturedFrameTests: Sendable {
  static let messageID = "message-1"
  static let itemID = "item-1"

  let db: TransferTestDatabase
  let store: TransferStore
  let noBackupDir: URL
  let cipher = BlobCipher()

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

  /// The camera's recordings, none of them made here: the sources port routes to them too.
  private func sources(_ frames: CapturedFrames) -> CapturedFrameSources {
    CapturedFrameSources(
      provider: FakeAttachmentSources(), frames: frames,
      videos: CameraVideos(files: testFileStore(noBackupDir)))
  }

  private func preparer(_ sources: CapturedFrameSources) -> ItemPreparer {
    ItemPreparer(
      store: store, sources: sources, files: testFileStore(noBackupDir), cipher: cipher,
      transcoder: FakeVideoTranscoder(), session: FakeSessionUsable(),
      mediaQuality: FixedMediaQuality())
  }

  /// A 64 x 48 frame as the sensor wrote it, which the camera says needs a quarter turn.
  private func sensorFrame() -> Data {
    Data(
      TestImages.encode(
        TestImages.cornered(64, 48, TestImages.Color.blue, TestImages.Color.red), .jpeg,
        quality: 95))
  }

  /// The `PREPARING` image row as the composer stores a kept frame: the frame's type and size, no
  /// name.
  private func keptFrameRow(_ sources: CapturedFrameSources, _ uri: String) async throws
    -> AttachmentRecord
  {
    let description = sources.describe(uri)
    var row = testItem(
      Self.itemID, Self.messageID, .preparing, size: try #require(description.size),
      sourceUri: uri)
    row.kind = "IMAGE"
    row.mediaType = try #require(description.mediaType)
    row.filename = nil
    try await db.attachments.insertAttachments([row])
    return row
  }

  @Test("should encrypt a kept frame from memory, upright, and drop it once the item is encrypted")
  func encryptsAKeptFrame() async throws {
    // Given - a frame the camera handed over, kept upright
    let frames = CapturedFrames(mediaQuality: FixedMediaQuality())
    var jpeg = sensorFrame()
    let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 90))
    let sources = sources(frames)
    let row = try await keptFrameRow(sources, uri)

    // When
    let outcome = try await preparer(sources).prepare(row)

    // Then - ENCRYPTED as the picture is shown, 48 x 64, its source cleared and the frame gone
    // from memory
    guard case .prepared(let stored) = outcome else {
      Issue.record("not prepared: \(outcome)")
      return
    }
    #expect(stored.transferState == TransferState.encrypted.rawValue)
    #expect(stored.kind == "IMAGE" && stored.mediaType == "image/jpeg")
    #expect(stored.width == 48 && stored.height == 64)
    #expect(stored.sourceUri == nil)
    #expect(!frames.isKept(uri))
    #expect(frames.count == 0)

    // ...the blob decrypts to a clean JPEG of that size, with a thumbnail beside it
    let plaintext = try decryptedItem(stored, in: noBackupDir)
    #expect(ContainerMetadataGuard.checkImage(plaintext) == .clean)
    let decoded = try ImageChecks.decoded(plaintext)
    #expect(decoded.width == 48 && decoded.height == 64)
    #expect(try await db.attachments.getPreview(Self.itemID)?.thumb?.isEmpty == false)

    // ...and no plaintext on disk: attachments/ holds only the ciphertext, and tmp/ never existed
    #expect(filesOnDisk(noBackupDir) == ["attachments/\(try #require(stored.localFile))"])
    #expect(
      !FileManager.default.fileExists(
        atPath: noBackupDir.appending(path: "tmp").path(percentEncoded: false)))
  }

  @Test("should fail as source gone when the app lock dropped the frame before it was prepared")
  func failsWhenTheLockDroppedIt() async throws {
    // Given - a kept frame whose row was written, then the lock
    let frames = CapturedFrames(mediaQuality: FixedMediaQuality())
    var jpeg = sensorFrame()
    let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 0))
    let sources = sources(frames)
    let row = try await keptFrameRow(sources, uri)
    try await MainActor.run { try frames.onLocked() }

    // When
    let outcome = try await preparer(sources).prepare(row)

    // Then - nothing encrypted, nothing on disk, the row still PREPARING for the failure to move
    #expect(outcome == .failed(.sourceGone))
    let stored = try await db.stored(Self.itemID)
    #expect(stored.transferState == TransferState.preparing.rawValue)
    #expect(stored.blobKey == nil)
    #expect(stored.localFile == nil)
    #expect(filesOnDisk(noBackupDir).isEmpty)
  }
}
