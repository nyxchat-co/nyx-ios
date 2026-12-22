import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFixtures
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The in-app camera's video through step 2 of the send pipeline (`docs/protocols/attachments.md`,
/// "On the device", "Camera video"): the raw recording under `tmp/` is probed and transcoded by its
/// `file://` URI like a picked video, only the transcoder's output is encrypted, and the raw file
/// is deleted once the item is `ENCRYPTED`; a recording the app lock deleted first fails as "Source
/// no longer available", with the transcoder never reached. The port of nyx-android's
/// `ItemPreparerCameraVideoTest`, case for case, over the real SQLCipher database; the picker's
/// sources behind `CapturedFrameSources` are an empty `FakeAttachmentSources`, where Android's are
/// its `ContentResolverAttachmentSources`.
@Suite(.timeLimit(.minutes(1)))
final class ItemPreparerCameraVideoTests: Sendable {
  static let messageID = "message-1"
  static let itemID = "item-1"

  let db: TransferTestDatabase
  let store: TransferStore
  let noBackupDir: URL
  let cipher = BlobCipher()
  let transcoder = FakeVideoTranscoder(
    probeAnswer: .probed(
      VideoProbe(width: 1_280, height: 720, rotationDegrees: 90, durationMs: 12_400)),
    output: TestMp4.streamableVideo(mdat: (0..<40_000).map { UInt8($0 % 251) }),
    transcoded: .transcoded(width: 720, height: 1_280, durationMs: 12_380))

  init() async throws {
    db = try TransferTestDatabase()
    store = db.transferStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: noBackupDir, withIntermediateDirectories: true)
    try await db.conversations.insertConversation(testConversation())
    var message = testMessage(Self.messageID)
    message.type = MessageType.video.rawValue
    try await db.messages.insertMessage(message)
  }

  private func sources(_ videos: CameraVideos) -> CapturedFrameSources {
    CapturedFrameSources(
      provider: FakeAttachmentSources(), frames: CapturedFrames(mediaQuality: FixedMediaQuality()),
      videos: videos)
  }

  private func preparer(_ files: AttachmentFileStore, _ sources: CapturedFrameSources)
    -> ItemPreparer
  {
    ItemPreparer(
      store: store, sources: sources, files: files, cipher: cipher, transcoder: transcoder,
      session: FakeSessionUsable(), mediaQuality: FixedMediaQuality())
  }

  /// A finished recording, as the camera leaves it: raw bytes in its file under tmp/.
  private func recorded(_ videos: CameraVideos) async throws -> CameraVideoTarget {
    let target = try #require(try await videos.newRecording())
    try Data(repeating: 3, count: 20_000).write(to: URL(filePath: target.filePath))
    _ = try await videos.finish(sourceUri: target.sourceUri)
    return target
  }

  /// The `PREPARING` video row as the composer stores a camera video: its type and size, no name.
  private func recordedRow(_ sources: CapturedFrameSources, _ uri: String) async throws
    -> AttachmentRecord
  {
    let description = sources.describe(uri)
    var row = testItem(
      Self.itemID, Self.messageID, .preparing, size: try #require(description.size),
      sourceUri: uri)
    row.kind = "VIDEO"
    row.mediaType = try #require(description.mediaType)
    row.filename = nil
    try await db.attachments.insertAttachments([row])
    return row
  }

  @Test(
    "should transcode a camera video by its file URI, encrypt only the output and delete the raw recording"
  )
  func transcodesARecording() async throws {
    // Given
    let files = testFileStore(noBackupDir)
    let videos = CameraVideos(files: files)
    let sources = sources(videos)
    let target = try await recorded(videos)
    let row = try await recordedRow(sources, target.sourceUri)

    // When
    let outcome = try await preparer(files, sources).prepare(row)

    // Then - probed and transcoded from the recording's URI, which the platform reads as a file
    #expect(transcoder.probes == [target.sourceUri])
    #expect(transcoder.transcodes.map(\.0) == [target.sourceUri])

    // ...ENCRYPTED with the output's size and length, its source cleared
    guard case .prepared(let stored) = outcome else {
      Issue.record("not prepared: \(outcome)")
      return
    }
    #expect(stored.transferState == TransferState.encrypted.rawValue)
    #expect(stored.kind == "VIDEO" && stored.mediaType == "video/mp4")
    #expect(stored.width == 720 && stored.height == 1_280)
    #expect(stored.durationMs == 12_380)
    #expect(stored.sourceUri == nil)
    #expect(try decryptedItem(stored, in: noBackupDir) == transcoder.output)

    // ...and the raw recording gone with the transcoder's output: only the ciphertext is left
    #expect(!FileManager.default.fileExists(atPath: target.filePath))
    #expect(!videos.isKept(target.sourceUri))
    #expect(filesOnDisk(noBackupDir) == ["attachments/\(try #require(stored.localFile))"])
  }

  @Test(
    "should fail as source gone when the app lock deleted the recording before it was prepared")
  func failsWhenTheLockDeletedIt() async throws {
    // Given - a recording whose row was written, then the lock
    let files = testFileStore(noBackupDir)
    let videos = CameraVideos(files: files)
    let sources = sources(videos)
    let target = try await recorded(videos)
    let row = try await recordedRow(sources, target.sourceUri)
    try await MainActor.run { try videos.onLocked() }
    await files.emptyTmp()

    // When
    let outcome = try await preparer(files, sources).prepare(row)

    // Then - the transcoder never reached, nothing encrypted, nothing on disk
    #expect(outcome == .failed(.sourceGone))
    #expect(transcoder.probes.isEmpty)
    let stored = try await db.stored(Self.itemID)
    #expect(stored.transferState == TransferState.preparing.rawValue)
    #expect(stored.blobKey == nil)
    #expect(filesOnDisk(noBackupDir).isEmpty)
  }
}
