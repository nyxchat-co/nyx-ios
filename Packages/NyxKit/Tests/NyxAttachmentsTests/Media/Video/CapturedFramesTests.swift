import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The port of nyx-android's `CapturedFramesTest`: the in-app camera's frames, kept in memory until
/// they are encrypted (`docs/protocols/attachments.md`, "On the device"): a frame is turned upright
/// and kept under a source URI the preparer reads like a picked source, released once encrypted,
/// dropped by the app lock, and zeroed whenever it goes. The turn is `CapturedPhotos.upright`, as
/// on Android.
struct CapturedFramesTests {
  private let folder = TemporaryFolder("NyxCapturedFramesTests")

  private func frames(_ mediaQuality: FixedMediaQuality = FixedMediaQuality()) -> CapturedFrames {
    CapturedFrames(mediaQuality: mediaQuality)
  }

  /// The camera's recordings, none of them made here: the sources port routes to them too.
  private func cameraVideos() -> CameraVideos {
    CameraVideos(files: TestMediaFiles(noBackup: folder.url.appending(path: "no_backup")))
  }

  private func kept(_ frames: CapturedFrames, _ uri: String) throws -> Data {
    Data(try readAll(frames.open(uri)))
  }

  @Test(
    "should sample a frame down to the long edge the media quality allows: more kept at HD than at standard"
  )
  func samplesToTheQualityEdge() async throws {
    // Given - a 5 120 x 3 840 sensor frame: the largest power-of-two sample that keeps 2 560 px is
    // 2, and the one that keeps 3 840 px is 1
    let cases: [(MediaQuality, Int)] = [(.standard, 2_560), (.hd, 5_120)]
    for (quality, longEdge) in cases {
      let levels = FixedMediaQuality(quality)
      let frames = frames(levels)
      var jpeg = try TestFrames.sensorFrame(width: 5_120, height: 3_840)

      // When
      let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 0))

      // Then
      let image = try #require(TestFrames.decode(try kept(frames, uri)))
      #expect(max(image.width, image.height) == longEdge, "\(quality)")
      #expect(levels.reads == 1)
    }
  }

  @Test("should read the level for each frame, so a change in Settings reaches the next one")
  func readsTheLevelPerFrame() async throws {
    let levels = FixedMediaQuality(.standard)
    let frames = frames(levels)
    var first = try TestFrames.sensorFrame()
    var second = try TestFrames.sensorFrame()

    _ = try await frames.keep(jpeg: &first, rotationDegrees: 0)
    levels.current = .hd
    _ = try await frames.keep(jpeg: &second, rotationDegrees: 0)

    #expect(levels.reads == 2)
  }

  @Test("should keep nothing and wipe the frame when the level cannot be read")
  func unreadableLevelKeepsNothing() async throws {
    let levels = FixedMediaQuality(.hd)
    levels.unreadable = true
    let frames = frames(levels)
    var jpeg = try TestFrames.sensorFrame()

    await #expect(throws: FixedMediaQuality.Unreadable.self) {
      _ = try await frames.keep(jpeg: &jpeg, rotationDegrees: 0)
    }

    #expect(frames.count == 0)
    #expect(jpeg.isEmpty || jpeg.allSatisfy { $0 == 0 })
  }

  @Test("should keep a frame upright under a capture URI, as a JPEG with no metadata")
  func keepsUpright() async throws {
    // Given - the camera says the frame needs a quarter turn clockwise
    let frames = frames()
    var jpeg = try TestFrames.sensorFrame()
    let size = jpeg.count

    // When
    let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 90))

    // Then - the kept frame is 48 x 64, with the red corner at the top right now
    #expect(CapturedFrames.isCaptureUri(uri))
    #expect(frames.isKept(uri))
    let kept = try kept(frames, uri)
    #expect(frames.sizeOf(uri) == Int64(kept.count))
    #expect(MediaSniffer.sniff([UInt8](kept)) == .jpeg)
    #expect(ContainerMetadataGuard.checkImage(kept) == .clean)
    let decoded = try #require(TestFrames.decode(kept))
    #expect((decoded.width, decoded.height) == (48, 64))
    #expect(try TestFrames.isRed(decoded, decoded.width - 4, 4))
    #expect(try !TestFrames.isRed(decoded, 4, 4))

    // ...and the frame handed in is zeroed: it belongs to the repository from the call on
    #expect(jpeg == Data(count: size))
  }

  @Test("should keep a frame that needs no turn as it is sized")
  func keepsUnturned() async throws {
    let frames = frames()
    var jpeg = try TestFrames.sensorFrame()

    let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 0))

    let decoded = try #require(TestFrames.decode(try kept(frames, uri)))
    #expect((decoded.width, decoded.height) == (64, 48))
    #expect(try TestFrames.isRed(decoded, 4, 4))
  }

  @Test("should turn a frame by 270 degrees the other way round")
  func turns270() async throws {
    let frames = frames()
    var jpeg = try TestFrames.sensorFrame()

    let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 270))

    let decoded = try #require(TestFrames.decode(try kept(frames, uri)))
    #expect((decoded.width, decoded.height) == (48, 64))
    #expect(try TestFrames.isRed(decoded, 4, decoded.height - 4))
  }

  @Test("should keep nothing of a frame that is not a picture")
  func nothingOfGarbage() async throws {
    let frames = frames()
    var garbage = Data(repeating: 7, count: 2_000)

    #expect(try await frames.keep(jpeg: &garbage, rotationDegrees: 0) == nil)

    #expect(frames.count == 0)
    #expect(garbage == Data(count: 2_000))
  }

  @Test("should give a frame back once released, and refuse to open it")
  func releases() async throws {
    let frames = frames()
    var jpeg = try TestFrames.sensorFrame()
    let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 0))

    frames.release(uri)

    #expect(!frames.isKept(uri))
    #expect(frames.sizeOf(uri) == nil)
    #expect(throws: SourceGoneError.self) { try frames.open(uri) }
  }

  @Test("should zero a frame's bytes when it goes, also for a reader that still holds it")
  func zeroesWhenItGoes() async throws {
    let frames = frames()
    var jpeg = try TestFrames.sensorFrame()
    let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 0))
    let size = try #require(frames.sizeOf(uri))
    let reader = try frames.open(uri)

    frames.discard(sourceUri: uri)

    #expect(try readAll(reader) == [UInt8](repeating: 0, count: Int(size)))
  }

  @Test("should drop every frame at the app lock")
  @MainActor
  func dropsAtTheLock() async throws {
    let frames = frames()
    var first = try TestFrames.sensorFrame()
    var second = try TestFrames.sensorFrame()
    let firstUri = try #require(try await frames.keep(jpeg: &first, rotationDegrees: 0))
    let secondUri = try #require(try await frames.keep(jpeg: &second, rotationDegrees: 90))

    try frames.onLocked()

    #expect(frames.count == 0)
    #expect(!frames.isKept(firstUri))
    #expect(!frames.isKept(secondUri))
  }

  @Test("should serve a kept frame through the shared sources port like a picked source")
  func servesThroughTheSourcesPort() async throws {
    // Given - a kept frame behind the port the item's row and the preparer read
    let frames = frames()
    var jpeg = try TestFrames.sensorFrame()
    let uri = try #require(try await frames.keep(jpeg: &jpeg, rotationDegrees: 0))
    let sources = CapturedFrameSources(
      provider: EmptyProviderSources(), frames: frames, videos: cameraVideos())

    // Then - no lasting grant, kept while it is there, described as a JPEG of its size and no
    // name, read from memory, and released by the grant release once the item is encrypted
    #expect(!sources.keepGrant(uri))
    #expect(sources.isGranted(uri))
    let description = sources.describe(uri)
    #expect(description.mediaType == CapturedFrames.mediaType)
    #expect(description.size == frames.sizeOf(uri))
    #expect(description.displayName == nil)
    #expect(Int64(try readAll(sources.open(uri)).count) == frames.sizeOf(uri))
    sources.releaseGrant(uri)
    #expect(!frames.isKept(uri))
    #expect(!sources.isGranted(uri))
    #expect(throws: SourceGoneError.self) { try sources.open(uri) }
  }

  @Test("should tell a capture URI from a provider's")
  func tellsACaptureUri() {
    #expect(
      CapturedFrames.isCaptureUri("\(CapturedFrames.scheme)0f8fad5b-d9cb-469f-a165-70867728950e"))
    #expect(
      !CapturedFrames.isCaptureUri(
        "content://media/picker/0/com.android.providers.media.photopicker/media/1000012345"))
    #expect(!CapturedFrames.isCaptureUri("content://com.example.documents/document/42"))
    #expect(!CapturedFrames.isCaptureUri("file:///var/mobile/tmp/a.mp4"))
  }
}
