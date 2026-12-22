import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `Thumbnailer` (`docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`",
/// `thumb`): a baseline JPEG of at most 2 048 bytes and 128 px on its long edge, made from the
/// re-encoded picture, checked by the same guard, or no thumbnail at all. The port of nyx-android's
/// `ThumbnailerTest`, case for case; the cases after Android's are iOS's own.
@Suite("Thumbnailer")
struct ThumbnailerTests {
  private typealias Color = TestImages.Color

  private let thumbnailer = Thumbnailer()

  @Test("should make a baseline JPEG within 2 048 bytes and 128 px that the descriptor takes")
  func makesBaselineJpegTheDescriptorTakes() throws {
    // Given - a re-encoded photo of 1 280 x 960
    let image = TestImages.gradient(1_280, 960).cgImage()

    // When
    let outcome = thumbnailer.thumbnail(image)

    // Then
    let jpeg = try Self.made(outcome)
    #expect(jpeg.count <= 2_048, "\(jpeg.count) bytes")
    #expect(Array(jpeg.prefix(3)) == [0xFF, 0xD8, 0xFF])
    let frame = try #require(MediaSniffer.jpegFrame([UInt8](jpeg)))
    #expect(frame.isBaseline)
    #expect((frame.width, frame.height) == (128, 96))
    // ...with no segment but the JFIF header, the platform's own blocks included
    #expect(ContainerMetadataGuard.checkImage(jpeg) == .clean)
    #expect(
      TestImages.jpegMarkersBeforeScan([UInt8](jpeg)).filter { (0xE0...0xEF).contains($0) } == [
        0xE0
      ])
    // ...and a descriptor carries it
    let built = try AttachmentDescriptorCodec.build(
      text: nil, items: [Self.imageItem(jpeg)], captionLimit: .chat)
    guard case .built(let body) = built else {
      Issue.record("Not built")
      return
    }
    #expect(body.optJSONArray("items")?.optJSONObject(0)?.has("thumb") == true)
    // ...and the source is left as it was
    #expect(image.width == 1_280 && image.height == 960)
  }

  @Test("a link preview thumbnail is a baseline JPEG within 256 px and 32 KiB")
  func linkPreviewThumbnail() throws {
    let outcome = Thumbnailer.forLinkPreview().thumbnail(TestImages.gradient(1_280, 960).cgImage())

    let jpeg = try Self.made(outcome)
    #expect(jpeg.count <= Thumbnailer.linkPreviewMaxBytes, "\(jpeg.count) bytes")
    let frame = try #require(MediaSniffer.jpegFrame([UInt8](jpeg)))
    #expect(frame.isBaseline)
    #expect((frame.width, frame.height) == (256, 192))
    #expect(ContainerMetadataGuard.checkImage(jpeg) == .clean)
    #expect(Thumbnailer.linkPreviewMaxSide == 256)
    #expect(Thumbnailer.linkPreviewMaxBytes == 32_768)
  }

  @Test("should keep a small image at its own size")
  func keepsSmallImageAtItsSize() throws {
    let outcome = thumbnailer.thumbnail(
      TestImages.cornered(64, 48, Color.blue, Color.red).cgImage())

    let frame = try #require(MediaSniffer.jpegFrame([UInt8](Self.made(outcome))))
    #expect((frame.width, frame.height) == (64, 48))
  }

  @Test("should keep at least one pixel on the short side")
  func keepsOnePixelOnShortSide() throws {
    let outcome = thumbnailer.thumbnail(TestImages.gradient(2_560, 10).cgImage())

    let frame = try #require(MediaSniffer.jpegFrame([UInt8](Self.made(outcome))))
    #expect((frame.width, frame.height) == (128, 1))
  }

  @Test("should make no thumbnail when a noisy image cannot fit at any quality")
  func makesNoThumbnailOfNoise() {
    let outcome = thumbnailer.thumbnail(TestImages.noise(128, 128).cgImage())

    #expect(outcome == .none)
  }

  /// Android's regressed encoder writes an Exif APP1, which iOS leaves out as ImageIO's own
  /// (`EncoderMetadataDroppingSink`); an XMP APP1 is what reaches the guard here.
  @Test("should refuse a thumbnail the guard rejects")
  func refusesThumbnailTheGuardRejects() {
    // Given - an encoder that regressed into writing an APP1 segment
    let xmp = TestImages.segment(0xE1, Array("http://ns.adobe.com/xap/1.0/\0".utf8))
    let tagging = writingEncoder { image, format, quality in
      TestImages.withSegmentAfterSoi(platformBytes(image, format, quality), xmp)
    }

    // When
    let outcome = Thumbnailer(encoder: tagging).thumbnail(TestImages.gradient(256, 192).cgImage())

    // Then
    #expect(outcome == .rejected(found: "APP1"))
  }

  // MARK: - iOS

  @Test("should leave out an Exif APP1 the encoder writes, as ImageIO's own")
  func leavesOutEncoderExif() throws {
    // Given - Android's regressed encoder, which writes an empty Exif APP1
    let exif = TestImages.segment(0xE1, Array("Exif\0\0".utf8))
    let tagging = writingEncoder { image, format, quality in
      TestImages.withSegmentAfterSoi(platformBytes(image, format, quality), exif)
    }

    // When
    let outcome = Thumbnailer(encoder: tagging).thumbnail(TestImages.gradient(256, 192).cgImage())

    // Then
    #expect(ContainerMetadataGuard.checkImage(try Self.made(outcome)) == .clean)
  }

  @Test("should make no thumbnail when the encoder fails or writes no JPEG")
  func makesNoThumbnailWhenEncoderFails() {
    let failing = BitmapEncoder { _, _, _, _ in false }
    let garbage = writingEncoder { _, _, _ in [UInt8](repeating: 0x42, count: 64) }

    for encoder in [failing, garbage] {
      #expect(
        Thumbnailer(encoder: encoder).thumbnail(TestImages.gradient(64, 48).cgImage()) == .none)
    }
  }

  @Test("should make no thumbnail of a JPEG that is not baseline, or larger than 128 px")
  func makesNoThumbnailOutsideTheRule() {
    // Given - encoders that write a clean header of a progressive frame, and of a 200 px one
    let progressive = writingEncoder { _, _, _ in
      TestJpeg.header(width: 64, height: 48, sofMarker: 0xC2)
    }
    let large = writingEncoder { _, _, _ in TestJpeg.header(width: 200, height: 100) }
    #expect(ContainerMetadataGuard.checkImage(TestJpeg.header(width: 200, height: 100)) == .clean)

    for encoder in [progressive, large] {
      #expect(
        Thumbnailer(encoder: encoder).thumbnail(TestImages.gradient(64, 48).cgImage()) == .none)
    }
  }

  @Test("should step the quality down until the thumbnail fits")
  func stepsQualityDown() throws {
    // Given - an encoder that writes too much at every quality above 30: noise in place of the
    // picture, which fits at no quality
    let qualities = QualityLog()
    let encoder = writingEncoder { image, format, quality in
      qualities.append(quality)
      return platformBytes(
        quality > 30 ? TestImages.noise(128, 128).cgImage() : image, format, quality)
    }

    // When
    let outcome = Thumbnailer(encoder: encoder).thumbnail(TestImages.gradient(64, 48).cgImage())

    // Then
    _ = try Self.made(outcome)
    #expect(qualities.values == [75, 60, 45, 30])
  }

  // MARK: - Helpers

  /// The thumbnail an outcome holds, or a test failure.
  private static func made(
    _ outcome: ThumbnailOutcome,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> Data {
    guard case .made(let jpeg) = outcome else {
      Issue.record("No thumbnail: \(outcome)", sourceLocation: sourceLocation)
      throw ImageCheckFailure()
    }
    return jpeg
  }

  private static func imageItem(_ thumbnail: Data) -> AttachmentDescriptorItem {
    AttachmentDescriptorItem(
      kind: .image,
      mediaType: "image/jpeg",
      blobId: "0m2JeFP9JgrI1NtrYYWwSg",
      key: Data(repeating: 1, count: 32),
      digest: Data(repeating: 2, count: 32),
      size: 1_000,
      paddedSize: 1_024,
      width: 1_280,
      height: 960,
      thumbnail: thumbnail
    )
  }
}

/// The qualities an encoder was asked for, in order.
private final class QualityLog: @unchecked Sendable {
  private let lock = NSLock()
  private var logged: [Int] = []

  var values: [Int] { lock.withLock { logged } }

  func append(_ quality: Int) {
    lock.withLock { logged.append(quality) }
  }
}
