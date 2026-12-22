import Foundation
import NyxBlobCrypto
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The port of nyx-android's `CameraVideosTest`: the in-app camera's recordings
/// (`docs/protocols/attachments.md`, "On the device"): each one raw in a fresh file under `tmp/`,
/// addressed by its `file://` URI through the shared sources port like a picked source, and deleted
/// when its chip is removed, once its item is encrypted, at the app lock and at every start. A
/// `file://` URI the camera did not hand out is a source that is gone. `tmp/` and its emptying are
/// `TestMediaFiles`'s, as the file store's are on Android.
struct CameraVideosTests {
  private let folder = TemporaryFolder("NyxCameraVideosTests")
  private let files: TestMediaFiles

  init() {
    files = TestMediaFiles(noBackup: folder.url.appending(path: "no_backup"))
  }

  private func videos(_ files: TestMediaFiles? = nil) -> CameraVideos {
    CameraVideos(files: files ?? self.files)
  }

  private func sources(_ videos: CameraVideos) -> CapturedFrameSources {
    CapturedFrameSources(
      provider: EmptyProviderSources(), frames: CapturedFrames(mediaQuality: FixedMediaQuality()),
      videos: videos)
  }

  private var tmpFiles: [String] { TestMediaFiles.names(files.tmp) }

  /// What the camera's recorder writes into the target: here, bytes of the given length.
  private func record(_ path: String, length: Int = 4_096) throws {
    let bytes = (0..<length).map { (index: Int) -> UInt8 in UInt8(index % 251) }
    try Data(bytes).write(to: URL(filePath: path))
  }

  private static func exists(_ path: String) -> Bool {
    FileManager.default.fileExists(atPath: path)
  }

  @Test("should make a fresh file under tmp for each recording, addressed by its file URI")
  func freshFileUnderTmp() async throws {
    let videos = videos()

    let first = try #require(try await videos.newRecording())
    let second = try #require(try await videos.newRecording())

    // Then - two files under tmp/, neither created yet (the camera creates them), each named by
    // its URI
    #expect(
      URL(filePath: first.filePath).deletingLastPathComponent().standardizedFileURL
        == files.tmp.standardizedFileURL)
    #expect(first.filePath.hasSuffix(".mp4"))
    #expect(first.sourceUri == "file://" + first.filePath)
    #expect(first.filePath.hasPrefix("/"))
    #expect(CameraVideos.isCameraVideoUri(first.sourceUri))
    #expect(first.filePath != second.filePath)
    #expect(!Self.exists(first.filePath))
    #expect(!videos.isKept(first.sourceUri))
    #expect(videos.count == 2)
  }

  @Test(
    "should keep a finished recording with its length, and serve it through the sources port like a picked source"
  )
  func keepsAFinishedRecording() async throws {
    // Given
    let videos = videos()
    let target = try #require(try await videos.newRecording())
    try record(target.filePath, length: 9_000)

    // When
    let size = try await videos.finish(sourceUri: target.sourceUri)

    // Then - kept, with no lasting grant, an MP4 of its length with no name, read from tmp/
    #expect(size == 9_000)
    let sources = sources(videos)
    #expect(!sources.keepGrant(target.sourceUri))
    #expect(sources.isGranted(target.sourceUri))
    let description = sources.describe(target.sourceUri)
    #expect(description.mediaType == CameraVideos.mediaType)
    #expect(description.size == 9_000)
    #expect(description.displayName == nil)
    #expect(try readAll(sources.open(target.sourceUri)).count == 9_000)

    // ...and the grant's release, once the item is encrypted, deletes the raw file
    sources.releaseGrant(target.sourceUri)
    #expect(!Self.exists(target.filePath))
    #expect(!sources.isGranted(target.sourceUri))
    #expect(throws: SourceGoneError.self) { try sources.open(target.sourceUri) }
    #expect(videos.count == 0)
  }

  @Test("should keep nothing of a recording that wrote nothing or is gone")
  func nothingOfAnEmptyRecording() async throws {
    let videos = videos()
    let empty = try #require(try await videos.newRecording())
    try record(empty.filePath, length: 0)
    let missing = try #require(try await videos.newRecording())

    #expect(try await videos.finish(sourceUri: empty.sourceUri) == nil)
    #expect(try await videos.finish(sourceUri: missing.sourceUri) == nil)
    #expect(!Self.exists(empty.filePath))
    #expect(videos.count == 0)
  }

  @Test("should delete a recording when its chip is removed or the camera drops it")
  func deletesWhenRemoved() async throws {
    let videos = videos()
    let target = try #require(try await videos.newRecording())
    try record(target.filePath)
    #expect(try await videos.finish(sourceUri: target.sourceUri) != nil)

    videos.discard(sourceUri: target.sourceUri)

    #expect(!Self.exists(target.filePath))
    #expect(!videos.isKept(target.sourceUri))
    #expect(try await videos.finish(sourceUri: target.sourceUri) == nil)
  }

  @Test("should delete every recording at the app lock")
  @MainActor
  func deletesAtTheLock() async throws {
    // Given - one kept, one still recording
    let videos = videos()
    let kept = try #require(try await videos.newRecording())
    try record(kept.filePath)
    _ = try await videos.finish(sourceUri: kept.sourceUri)
    let recording = try #require(try await videos.newRecording())
    try record(recording.filePath)

    // When
    try videos.onLocked()

    // Then
    #expect(tmpFiles.isEmpty)
    #expect(videos.count == 0)
    #expect(!sources(videos).isGranted(kept.sourceUri))
  }

  @Test("should leave a recording to the lock's emptying of tmp as well")
  func lockEmptiesTmp() async throws {
    // The transfer layer's part of the lock empties tmp/ beside this class's own
    let videos = videos()
    let target = try #require(try await videos.newRecording())
    try record(target.filePath)
    _ = try await videos.finish(sourceUri: target.sourceUri)

    files.emptyTmp()

    #expect(!Self.exists(target.filePath))
    #expect(!videos.isKept(target.sourceUri))
  }

  @Test("should find the raw file of an earlier process gone once this one records")
  func earlierProcessGone() async throws {
    // Given - a recording a killed process left in tmp/
    try FileManager.default.createDirectory(at: files.tmp, withIntermediateDirectories: true)
    let leftover = files.tmp.appending(path: "4b1d.mp4")
    try Data(count: 64).write(to: leftover)

    // When - this process's first recording
    let target = try #require(try await videos().newRecording())
    try record(target.filePath)

    // Then - tmp/ was emptied first, so only this process's file is there
    #expect(!Self.exists(leftover.path(percentEncoded: false)))
    #expect(tmpFiles == [URL(filePath: target.filePath).lastPathComponent])
  }

  @Test(
    "should treat a file URI it never handed out as a source that is gone, even for a file that exists"
  )
  func foreignFileUri() async throws {
    // Given - a file somewhere this app can read, named by a file URI the camera did not make
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let elsewhere = folder.url.appending(path: "secrets.db")
    try Data(repeating: 1, count: 128).write(to: elsewhere)
    let uri = "file://" + elsewhere.path(percentEncoded: false)
    let videos = videos()
    let sources = sources(videos)

    // Then
    #expect(!sources.isGranted(uri))
    #expect(sources.describe(uri).size == nil)
    #expect(throws: SourceGoneError.self) { try sources.open(uri) }
    #expect(try await videos.finish(sourceUri: uri) == nil)

    // ...and releasing it deletes nothing
    sources.releaseGrant(uri)
    #expect(Self.exists(elsewhere.path(percentEncoded: false)))
  }

  @Test("should keep the path out of a target's string form")
  func pathOutOfTheStringForm() async throws {
    let target = try #require(try await videos().newRecording())

    #expect(!String(describing: target).contains("tmp"))
    #expect(!String(describing: target).contains(".mp4"))
    #expect(!String(reflecting: target).contains(".mp4"))
  }
}
