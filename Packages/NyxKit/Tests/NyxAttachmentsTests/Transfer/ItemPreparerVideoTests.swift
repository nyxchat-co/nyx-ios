import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFixtures
import NyxPersistence
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// Step 2 of the send pipeline for a picked video (`docs/protocols/attachments.md`, "On the
/// device"): probed first, and refused over 15 minutes before anything is transcoded; transcoded
/// into a file under `tmp/`; that output checked by the guard and given the thumbnail of its first
/// frame; then only the output is encrypted into the item's file, and the item stored `ENCRYPTED`
/// with the output's size and length and its preview in one compare-and-set. The plaintext in
/// `tmp/` is gone however it ends, and a failure fails the item and nothing else.
///
/// The transcoder is a fake (`FakeVideoTranscoder`) that writes a container built box by box. The
/// port of nyx-android's `ItemPreparerVideoTest`, case for case, over the real SQLCipher database;
/// a frame handed out is a `CGImage`, which has nothing to recycle (see `docs/parity.md`).
@Suite(.timeLimit(.minutes(1)))
final class ItemPreparerVideoTests: Sendable {
  static let messageID = "message-1"
  static let itemID = "item-1"
  static let source =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000054321"

  /// What the probe reads of the picked video: a phone held upright, 4K, a minute long.
  static let probed = VideoProbe(
    width: 3_840, height: 2_160, rotationDegrees: 90, durationMs: 61_500)

  let db: TransferTestDatabase
  let store: TransferStore
  let sources = FakeAttachmentSources()
  let cipher = BlobCipher()
  let noBackupDir: URL
  let session = FakeSessionUsable()

  /// What the transcoder writes and reads back: dimensions and length of its own, unlike the
  /// probe's.
  let transcoder = FakeVideoTranscoder(
    probeAnswer: .probed(ItemPreparerVideoTests.probed),
    output: TestMp4.streamableVideo(mdat: (0..<150_000).map { UInt8($0 % 251) }),
    transcoded: .transcoded(width: 718, height: 1_280, durationMs: 61_480),
    frame: {
      TestImages.cornered(320, 568, TestImages.Color.blue, TestImages.Color.red).cgImage()
    })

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

  private func preparer(
    _ transcoder: (any VideoTranscoder)? = nil,
    mediaQuality: FixedMediaQuality = FixedMediaQuality()
  ) -> ItemPreparer {
    ItemPreparer(
      store: store, sources: sources, files: testFileStore(noBackupDir), cipher: cipher,
      transcoder: transcoder ?? self.transcoder, session: session, mediaQuality: mediaQuality)
  }

  /// A `PREPARING` video row as the composer stores a picked video: the provider's type and size,
  /// no name.
  @discardableResult
  private func pickedVideo(
    mediaType: String = "video/quicktime", messageId: String = messageID
  ) async throws -> AttachmentRecord {
    // The bytes are never read: the transcoder reads the source itself
    sources.add(
      Self.source, [UInt8](repeating: 1, count: 4_096), mediaType: mediaType,
      name: "PXL_20261005_143012.mp4")
    var row = testItem(Self.itemID, messageId, .preparing, size: 4_096, sourceUri: Self.source)
    row.kind = "VIDEO"
    row.mediaType = mediaType
    row.filename = nil
    try await db.attachments.insertAttachments([row])
    return row
  }

  private var tmp: URL { noBackupDir.appending(path: "tmp", directoryHint: .isDirectory) }

  private func tmpFiles() -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: tmp.path(percentEncoded: false))) ?? []
  }

  private func stored() async throws -> AttachmentRecord { try await db.stored(Self.itemID) }

  private func preview() async throws -> AttachmentPreviewRecord? {
    try await db.attachments.getPreview(Self.itemID)
  }

  private func prepared(_ outcome: PrepareOutcome) throws -> AttachmentRecord {
    guard case .prepared(let item) = outcome else {
      Issue.record("not prepared: \(outcome)")
      throw TestFailure("not prepared")
    }
    return item
  }

  /// The same file, whatever the spelling of its path.
  private static func path(_ url: URL) -> String {
    var path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    return path
  }

  /// A picked video the preparer did not send: still the row the composer stored, nothing
  /// encrypted, kept or released, `tmp/` empty.
  private func expectNothingSent(
    keepsFileName: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let stored = try await stored()
    #expect(stored.kind == "VIDEO", sourceLocation: sourceLocation)
    #expect(
      stored.transferState == TransferState.preparing.rawValue, sourceLocation: sourceLocation)
    if !keepsFileName { #expect(stored.localFile == nil, sourceLocation: sourceLocation) }
    #expect(stored.blobKey == nil, sourceLocation: sourceLocation)
    #expect(stored.durationMs == nil, sourceLocation: sourceLocation)
    #expect(stored.sourceUri == Self.source, sourceLocation: sourceLocation)
    #expect(sources.released.isEmpty, sourceLocation: sourceLocation)
    #expect(try await preview() == nil, sourceLocation: sourceLocation)
    #expect(filesOnDisk(noBackupDir).isEmpty, sourceLocation: sourceLocation)
    #expect(tmpFiles().isEmpty, sourceLocation: sourceLocation)
  }

  // MARK: - A picked video

  @Test(
    "should transcode a picked video into tmp, encrypt only the output and store its size, length and thumbnail"
  )
  func transcodesAndEncrypts() async throws {
    // Given
    let row = try await pickedVideo()

    // When
    let outcome = try await preparer().prepare(row)

    // Then - probed, then transcoded from the source into a file under tmp/, as probed
    #expect(transcoder.probes == [Self.source])
    #expect(transcoder.transcodes.count == 1)
    let (source, output, probe) = try #require(transcoder.transcodes.first)
    #expect(source == Self.source)
    #expect(Self.path(output.deletingLastPathComponent()) == Self.path(tmp))
    #expect(probe == Self.probed)

    // ...the row: ENCRYPTED, an MP4 of the output's size and length, its source cleared and its
    // grant given back
    let stored = try await stored()
    #expect(try prepared(outcome) == stored)
    #expect(stored.transferState == TransferState.encrypted.rawValue)
    #expect(stored.kind == "VIDEO")
    #expect(stored.mediaType == "video/mp4" && stored.sniffedType == "video/mp4")
    #expect(stored.width == 718 && stored.height == 1_280)
    #expect(stored.durationMs == 61_480)
    #expect(stored.filename == nil)
    #expect(stored.sourceUri == nil)
    #expect(sources.released == [Self.source])

    // ...the blob: exactly the transcoder's output
    let plaintext = try decryptedItem(stored, in: noBackupDir)
    #expect(plaintext == transcoder.output)
    #expect(Int64(plaintext.count) == stored.size)
    #expect(try BlobBuckets.pad(stored.size) == stored.paddedSize)
    let name = try #require(stored.localFile)
    #expect(try sha256(of: noBackupDir.appending(path: "attachments/\(name)")) == stored.digest)

    // ...the thumbnail of the output's first frame, in its own table
    #expect(transcoder.frames.map(Self.path) == [Self.path(output)])
    let thumb = [UInt8](try #require(try await preview()?.thumb))
    #expect(thumb.count <= 2_048)
    let frame = try #require(MediaSniffer.jpegFrame(thumb))
    #expect(
      frame.isBaseline && frame.width == 72 && frame.height == 128,
      "\(frame.width) x \(frame.height)")

    // ...and no plaintext left: attachments/ holds only the ciphertext, tmp/ nothing
    #expect(filesOnDisk(noBackupDir) == ["attachments/\(name)"])
    #expect(tmpFiles().isEmpty)
  }

  @Test("should send a video without a thumbnail when no frame of it decodes")
  func sendsWithoutAThumbnail() async throws {
    // Given
    transcoder.frame = { nil }
    let row = try await pickedVideo()

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    #expect(try prepared(outcome).transferState == TransferState.encrypted.rawValue)
    #expect(try await preview() == nil)
    #expect(tmpFiles().isEmpty)
  }

  // MARK: - The media quality

  @Test(
    "should transcode at the level Settings holds, reading it once",
    arguments: [MediaQuality.standard, MediaQuality.hd])
  func transcodesAtTheChosenLevel(quality: MediaQuality) async throws {
    let row = try await pickedVideo()
    let levels = FixedMediaQuality(quality)

    let outcome = try await preparer(mediaQuality: levels).prepare(row)

    #expect(try prepared(outcome).transferState == TransferState.encrypted.rawValue)
    #expect(transcoder.qualities == [quality])
    #expect(levels.reads == 1)
  }

  @Test("should transcode a whistle thread's video at standard whatever Settings holds")
  func whistleVideoIsStandard() async throws {
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    var message = testMessage("whistle-message-1", conversationId: "whistle-1")
    message.type = MessageType.video.rawValue
    try await db.messages.insertMessage(message)
    let row = try await pickedVideo(messageId: "whistle-message-1")
    let levels = FixedMediaQuality(.hd)

    let outcome = try await preparer(mediaQuality: levels).prepare(row)

    #expect(try prepared(outcome).transferState == TransferState.encrypted.rawValue)
    #expect(transcoder.qualities == [.standard])
    #expect(levels.reads == 0)
  }

  @Test("should retry later, probing and transcoding nothing, while the level cannot be read")
  func unreadableLevelRetries() async throws {
    let row = try await pickedVideo()
    let levels = FixedMediaQuality(.hd)
    levels.unreadable = true

    let outcome = try await preparer(mediaQuality: levels).prepare(row)

    guard case .retry = outcome else {
      Issue.record("not retried: \(outcome)")
      return
    }
    #expect(transcoder.transcodes.isEmpty)
    let stored = try await stored()
    #expect(stored.transferState == TransferState.preparing.rawValue)
    #expect(sources.released.isEmpty)
    #expect(tmpFiles().isEmpty)
  }

  // MARK: - Refusals

  @Test("should refuse a video over 15 minutes before transcoding anything")
  func refusesOver15Minutes() async throws {
    // Given
    transcoder.probeAnswer = .refused(.tooLong)
    let row = try await pickedVideo()

    // When
    let outcome = try await preparer().prepare(row)

    // Then - a reason of its own, no transcode, not even a tmp/ file
    #expect(outcome == .failed(.tooLong))
    #expect(transcoder.transcodes.isEmpty)
    #expect(
      !FileManager.default.fileExists(atPath: tmp.path(percentEncoded: false)), "tmp/ was created")
    try await expectNothingSent()
  }

  @Test("should fail for good when the probe reads no video")
  func failsWhenTheProbeReadsNothing() async throws {
    transcoder.probeAnswer = .refused(.failed)
    let row = try await pickedVideo()

    let outcome = try await preparer().prepare(row)

    #expect(outcome == .failed(.prepareFailed))
    #expect(transcoder.transcodes.isEmpty)
    try await expectNothingSent()
  }

  @Test("should fail as source gone, probing nothing, when the grant is gone")
  func failsWithoutGrant() async throws {
    let row = try await pickedVideo()
    sources.revokeGrants()

    let outcome = try await preparer().prepare(row)

    #expect(outcome == .failed(.sourceGone))
    #expect(transcoder.probes.isEmpty)
    try await expectNothingSent()
  }

  @Test("should fail for good, deleting what the transcode wrote, when the transcode fails")
  func failsWhenTheTranscodeFails() async throws {
    // Given - a transcode that writes half a file and then fails, and one that loses its source
    let outcomes: [(VideoRefusal, SendFailure)] = [
      (.failed, .prepareFailed), (.sourceGone, .sourceGone),
    ]
    for (refusal, failure) in outcomes {
      transcoder.onTranscode = { output, _ in
        try Data(TestMp4.streamableVideo().prefix(200)).write(to: output)
        return .failed(refusal)
      }
      _ = try await db.attachments.deleteForMessage(Self.messageID)
      let row = try await pickedVideo()

      // When
      let outcome = try await preparer().prepare(row)

      // Then
      #expect(outcome == .failed(failure), "\(refusal)")
      try await expectNothingSent()
    }
  }

  @Test(
    "should fail for good, sending nothing of it, when the transcoded video carries a container time"
  )
  func refusesAContainerTime() async throws {
    // Given - a muxer that regressed into stamping the clock
    transcoder.output = TestMp4.streamableVideo(mvhd: TestMp4.mvhd(creation: 3_900_000_000))
    let row = try await pickedVideo()

    // When
    let outcome = try await preparer().prepare(row)

    // Then - refused before the thumbnail or the encryption
    #expect(outcome == .failed(.prepareFailed))
    #expect(transcoder.frames.isEmpty)
    try await expectNothingSent()
  }

  @Test("should fail for good when the transcoded video is not the MP4 a receiver plays")
  func refusesAQuickTimeBrand() async throws {
    // Given - a container the guard passes but whose brand sniffs as QuickTime
    var mp4 = TestMp4.streamableVideo()
    mp4.replaceSubrange(8..<12, with: Array("qt  ".utf8))
    transcoder.output = mp4
    let row = try await pickedVideo()

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    #expect(outcome == .failed(.prepareFailed))
    try await expectNothingSent()
  }

  /// What a codec throws that nobody expected.
  private struct CodecReleasedTwice: Error {}

  @Test("should fail the item and nothing else when the transcoder throws what nobody expected")
  func failsOnAnUnexpectedError() async throws {
    transcoder.onTranscode = { output, _ in
      try Data(count: 100).write(to: output)
      throw CodecReleasedTwice()
    }
    let row = try await pickedVideo()

    let outcome = try await preparer().prepare(row)

    #expect(outcome == .failed(.prepareFailed))
    try await expectNothingSent()
  }

  @Test("should write no preview for an item a permanent failure moved while it was transcoded")
  func writesNoPreviewAfterAPermanentFailure() async throws {
    // Given - another item of the message fails for good during the transcode
    let store = store
    let transcoder = transcoder
    transcoder.onTranscode = { output, _ in
      _ = try await store.failMessage(Self.messageID)
      try Data(transcoder.output).write(to: output)
      return transcoder.transcodedAnswer
    }
    let row = try await pickedVideo()

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    #expect(outcome == .failed(.prepareFailed))
    #expect(try await stored().transferState == TransferState.failed.rawValue)
    #expect(try await preview() == nil)
    #expect(filesOnDisk(noBackupDir).isEmpty)
    #expect(tmpFiles().isEmpty)
  }

  // MARK: - Stopping

  @Test("should stop the transcode when the pass is cancelled, deleting its output")
  func stopsTheTranscodeWhenCancelled() async throws {
    // Given - a transcode that has written part of its output and runs until it is stopped
    let started = TestGate()
    transcoder.onTranscode = { output, _ in
      try Data(count: 50_000).write(to: output)
      started.open()
      try await awaitCancellation()
    }
    let row = try await pickedVideo()
    let preparer = preparer()
    let preparing = Task { try await preparer.prepare(row) }
    try await started.wait()
    #expect(tmpFiles().count == 1)

    // When - the app lock, or a cancel of the message, stops the pass
    preparing.cancel()
    let stopped = await preparing.result

    // Then - the transcode was stopped, and nothing of the video is left
    #expect(throws: CancellationError.self) { try stopped.get() }
    #expect(transcoder.stoppedBy.count == 1)
    #expect(transcoder.stoppedBy.first is CancellationError)
    try await expectNothingSent(keepsFileName: true)
  }

  @Test("should stop the transcode once the session is no longer usable")
  func stopsTheTranscodeWithoutSession() async throws {
    // Given - a transcode that checks in as it works, and a logout on the third check
    let checks = OSAllocatedUnfairLock(initialState: 0)
    let session = session
    let transcoder = transcoder
    transcoder.onTranscode = { output, checkpoint in
      try Data(count: 10_000).write(to: output)
      while checks.withLock({ $0 }) < 10 {
        if checks.withLock({ count in
          count += 1
          return count
        }) == 3 {
          session.usable = false
        }
        try checkpoint()
        await Task.yield()
      }
      return transcoder.transcodedAnswer
    }
    let row = try await pickedVideo()

    // When
    let preparer = preparer()
    await #expect(throws: CancellationError.self) { try await preparer.prepare(row) }

    // Then
    #expect(checks.withLock { $0 } == 3)
    #expect(transcoder.stoppedBy.count == 1)
    try await expectNothingSent(keepsFileName: true)
  }

  @Test("should not start the transcode once the session ended during the probe")
  func noTranscodeAfterTheSessionEnded() async throws {
    // Given - the lock deadline passes while the probe reads
    let ending = EndingProbe(transcoder, session: session)
    let preparer = preparer(ending)
    let row = try await pickedVideo()

    // When
    await #expect(throws: CancellationError.self) { try await preparer.prepare(row) }

    // Then
    #expect(transcoder.probes == [Self.source])
    #expect(transcoder.transcodes.isEmpty)
    try await expectNothingSent(keepsFileName: true)
  }

  @Test("should stop, not fail, when the pass is cancelled during the probe")
  func stopsWhenCancelledDuringTheProbe() async throws {
    // Given - a probe that reads until the pass is cancelled and then answers refused, as
    // AVFoundation's does for a load the cancellation broke off
    let started = TestGate()
    let preparer = preparer(BrokenOffProbe(transcoder, started: started))
    let row = try await pickedVideo()
    let preparing = Task { try await preparer.prepare(row) }
    try await started.wait()

    // When - the app lock, or a cancel of the message, stops the pass
    preparing.cancel()
    let stopped = await preparing.result

    // Then - stopped, not failed: the row keeps its file name for the resume after the PIN,
    // nothing is transcoded, and nothing is left in attachments/ or tmp/
    #expect(throws: CancellationError.self) { try stopped.get() }
    #expect(transcoder.probes == [Self.source])
    #expect(transcoder.transcodes.isEmpty)
    #expect(try await stored().localFile != nil)
    try await expectNothingSent(keepsFileName: true)
  }

  // MARK: - This device's own copy

  @Test(
    "should encrypt this device's own copy of a video as it is, without transcoding it again")
  func encryptsTheOwnCopyAsItIs() async throws {
    // Given - the copy of a video sent before, past its replay window
    let video = TestMp4.streamableVideo()
    let copy = try sealObject(video, key: Data(repeating: 6, count: 32))
    try FileManager.default.createDirectory(
      at: noBackupDir.appending(path: "attachments"), withIntermediateDirectories: true)
    try Data(copy.bytes).write(to: noBackupDir.appending(path: "attachments/copy.nyxb"))
    var row = testItem(
      Self.itemID, Self.messageID, .preparing, size: copy.size, paddedSize: copy.paddedSize,
      sourceUri: "copy.nyxb", blobKey: copy.key)
    row.kind = "VIDEO"
    row.mediaType = "video/mp4"
    row.filename = nil
    row.width = 720
    row.height = 1_280
    row.durationMs = 7_400
    try await db.attachments.insertAttachments([row])

    // When
    let stored = try prepared(try await preparer().prepare(row))

    // Then - the same bytes under a new key, its size and length kept, nothing probed or
    // transcoded
    #expect(try decryptedItem(stored, in: noBackupDir) == video)
    #expect(stored.width == 720 && stored.height == 1_280 && stored.durationMs == 7_400)
    #expect(transcoder.probes.isEmpty)
    #expect(transcoder.transcodes.isEmpty)
  }
}

/// `transcoder`, whose probe ends the session as it returns: Android's
/// `object : VideoTranscoder by transcoder` with its own `probe`.
private struct EndingProbe: VideoTranscoder {
  let transcoder: FakeVideoTranscoder
  let session: FakeSessionUsable

  init(_ transcoder: FakeVideoTranscoder, session: FakeSessionUsable) {
    self.transcoder = transcoder
    self.session = session
  }

  func probe(_ source: String) async -> VideoProbeOutcome {
    let outcome = await transcoder.probe(source)
    session.usable = false
    return outcome
  }

  func transcode(
    _ source: String, into output: URL, video: VideoProbe, quality: MediaQuality,
    checkpoint: @escaping @Sendable () throws -> Void
  ) async throws -> TranscodeOutcome {
    try await transcoder.transcode(
      source, into: output, video: video, quality: quality, checkpoint: checkpoint)
  }

  func firstFrame(_ video: URL) async -> CGImage? {
    await transcoder.firstFrame(video)
  }
}

/// `transcoder`, whose probe opens `started` and reads until its task is cancelled, then answers
/// refused: `AVFoundationVideoTranscoder.probe`, which reads a load the cancellation broke off as
/// a video it cannot read.
private struct BrokenOffProbe: VideoTranscoder {
  let transcoder: FakeVideoTranscoder
  let started: TestGate

  init(_ transcoder: FakeVideoTranscoder, started: TestGate) {
    self.transcoder = transcoder
    self.started = started
  }

  func probe(_ source: String) async -> VideoProbeOutcome {
    _ = await transcoder.probe(source)
    started.open()
    do {
      try await awaitCancellation()
    } catch {
      // Cancelled: the probe reads nothing
    }
    return .refused(.failed)
  }

  func transcode(
    _ source: String, into output: URL, video: VideoProbe, quality: MediaQuality,
    checkpoint: @escaping @Sendable () throws -> Void
  ) async throws -> TranscodeOutcome {
    try await transcoder.transcode(
      source, into: output, video: video, quality: quality, checkpoint: checkpoint)
  }

  func firstFrame(_ video: URL) async -> CGImage? {
    await transcoder.firstFrame(video)
  }
}
