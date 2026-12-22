import Foundation
import NyxBlobCrypto
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `CapturedPhotos` (`docs/protocols/attachments.md`, "On the device"): a frame the camera
/// delivered is turned upright and written as a JPEG with no metadata, in memory, and the frame
/// handed in is zeroed. The port of the cases of nyx-android's `CapturedFramesTest` that turn a
/// frame upright; keeping, opening, releasing and dropping kept frames are `CapturedFrames`', not
/// ported here (`docs/parity.md`).
@Suite("CapturedPhotos")
struct CapturedPhotosTests {
  private typealias Color = TestImages.Color

  /// A 64 x 48 frame as the sensor wrote it, the red corner at its top left.
  private static func sensorFrame() -> SecretBytes {
    SecretBytes(
      copying: TestImages.encode(
        TestImages.cornered(64, 48, Color.blue, Color.red), .jpeg, quality: 95))
  }

  @Test("should keep a frame upright under a capture URI, as a JPEG with no metadata")
  func keepsFrameUpright() throws {
    // Given - the camera says the frame needs a quarter turn clockwise
    let jpeg = Self.sensorFrame()

    // When
    let kept = try #require(
      CapturedPhotos.upright(jpeg, rotationDegrees: 90, maxLongEdge: ImageReencoder.maxLongEdge))

    // Then - the kept frame is 48 x 64, with the red corner at the top right now
    let bytes = kept.withUnsafeBytes { [UInt8]($0) }
    #expect(MediaSniffer.sniff(bytes, length: bytes.count) == .jpeg)
    #expect(ContainerMetadataGuard.checkImage(bytes) == .clean)
    let decoded = try ImageChecks.decoded(bytes)
    #expect((decoded.width, decoded.height) == (48, 64))
    #expect(ImageChecks.isRed(decoded.pixel(decoded.width - 4, 4)))
    #expect(!ImageChecks.isRed(decoded.pixel(4, 4)))

    // ...and the frame handed in is zeroed: it belongs to the repository from the call on
    #expect(jpeg.withUnsafeBytes { $0.allSatisfy { $0 == 0 } })
  }

  @Test("should keep a frame that needs no turn as it is sized")
  func keepsUnturnedFrame() throws {
    let kept = try #require(
      CapturedPhotos.upright(
        Self.sensorFrame(), rotationDegrees: 0, maxLongEdge: ImageReencoder.maxLongEdge))

    let decoded = try ImageChecks.decoded(kept.withUnsafeBytes { [UInt8]($0) })
    #expect((decoded.width, decoded.height) == (64, 48))
    #expect(ImageChecks.isRed(decoded.pixel(4, 4)))
  }

  @Test("should turn a frame by 270 degrees the other way round")
  func turnsFrameBy270() throws {
    let kept = try #require(
      CapturedPhotos.upright(
        Self.sensorFrame(), rotationDegrees: 270, maxLongEdge: ImageReencoder.maxLongEdge))

    let decoded = try ImageChecks.decoded(kept.withUnsafeBytes { [UInt8]($0) })
    #expect((decoded.width, decoded.height) == (48, 64))
    #expect(ImageChecks.isRed(decoded.pixel(4, decoded.height - 4)))
  }

  @Test("should keep nothing of a frame that is not a picture")
  func keepsNothingOfGarbage() {
    let garbage = SecretBytes(copying: [UInt8](repeating: 7, count: 2_000))

    #expect(
      CapturedPhotos.upright(garbage, rotationDegrees: 0, maxLongEdge: ImageReencoder.maxLongEdge)
        == nil)

    #expect(garbage.withUnsafeBytes { $0.allSatisfy { $0 == 0 } })
  }

  // MARK: - iOS

  @Test("should turn a frame half round, and take a turn past a whole one or below zero")
  func normalisesTurns() throws {
    for (degrees, x, y) in [(180, 59, 43), (-90, 4, 59), (450, 43, 4)] {
      let kept = try #require(
        CapturedPhotos.upright(
          Self.sensorFrame(), rotationDegrees: degrees, maxLongEdge: ImageReencoder.maxLongEdge))

      let decoded = try ImageChecks.decoded(kept.withUnsafeBytes { [UInt8]($0) })
      let size = degrees == 180 ? (64, 48) : (48, 64)
      #expect((decoded.width, decoded.height) == size, "\(degrees)")
      #expect(ImageChecks.isRed(decoded.pixel(x, y)), "\(degrees)")
    }
  }

  @Test("should decode a frame without its EXIF orientation, so the turn applies once")
  func ignoresExifOrientation() throws {
    // Given - a frame whose EXIF says it is shown turned 90° clockwise
    let frame = SecretBytes(
      copying: TestImages.cameraJpeg(
        TestImages.cornered(64, 48, Color.blue, Color.red), TestImages.orientationRotate90))

    // When - the camera says it needs no turn
    let kept = try #require(
      CapturedPhotos.upright(frame, rotationDegrees: 0, maxLongEdge: ImageReencoder.maxLongEdge))

    // Then - as stored, the red corner at the top left, and no metadata left
    let bytes = kept.withUnsafeBytes { [UInt8]($0) }
    let decoded = try ImageChecks.decoded(bytes)
    #expect((decoded.width, decoded.height) == (64, 48))
    #expect(ImageChecks.isRed(decoded.pixel(4, 4)))
    #expect(ContainerMetadataGuard.checkImage(bytes) == .clean)
  }

  @Test("should sample a large frame down by a power of two, never below 2 560 on its long edge")
  func samplesLargeFrameDown() throws {
    // Given - 5 200 x 100: half of it is 2 600 x 50, still at least 2 560 x 49
    let frame = SecretBytes(
      copying: TestImages.encode(
        TestImages.cornered(5_200, 100, Color.blue, Color.red, cornerSize: 32), .jpeg))

    // When
    let kept = try #require(
      CapturedPhotos.upright(frame, rotationDegrees: 0, maxLongEdge: ImageReencoder.maxLongEdge))

    // Then
    let decoded = try ImageChecks.decoded(kept.withUnsafeBytes { [UInt8]($0) })
    #expect((decoded.width, decoded.height) == (2_600, 50))
    #expect(ImageChecks.isRed(decoded.pixel(4, 4)))
  }

  @Test("should sample a large frame down no further than the HD edge allows")
  func samplesToTheHdEdge() throws {
    // Given - 5 200 x 100: half of it is 2 600 x 50, which is under 3 840, so HD keeps the frame
    let frame = SecretBytes(
      copying: TestImages.encode(
        TestImages.cornered(5_200, 100, Color.blue, Color.red, cornerSize: 32), .jpeg))

    // When
    let kept = try #require(
      CapturedPhotos.upright(
        frame, rotationDegrees: 0, maxLongEdge: MediaEncodings.photo(.hd).maxLongEdge))

    // Then
    let decoded = try ImageChecks.decoded(kept.withUnsafeBytes { [UInt8]($0) })
    #expect((decoded.width, decoded.height) == (5_200, 100))
  }
}
