import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `ImageReencoder` (`docs/protocols/attachments.md`, "On the device", image row): a picked photo
/// is decoded, turned by its orientation, brought to at most 2 560 px on the long edge (in a
/// whistle thread: to exactly 2 048, its short edge centre-cropped to a multiple of 64) and written
/// again, in memory, by the platform encoder, so none of the source's metadata survives, whatever
/// still format it came in; the header caps refuse before any pixel exists; what is not a still
/// image format, and an animated picture, go back to the caller refused. The port of nyx-android's
/// `ImageReencoderTest`, case for case.
///
/// Android runs every case on two decode paths, `ImageDecoder` and the `BitmapFactory` path of
/// API 26 and 27; iOS has one, ImageIO, so each case runs once (`docs/parity.md`). Then the cases
/// of Android's instrumented `ImageReencoderDeviceTest` are ported, which need the platform's
/// codecs (an HEIC with EXIF, an HDR photo's gain map), and run here on the simulator's ImageIO. The cases after those are iOS's
/// own: the metadata ImageIO writes, HEIF sequences and collections, and the failures of the
/// source and the encoder.
@Suite("ImageReencoder")
struct ImageReencoderTests {
  typealias Color = TestImages.Color

  // MARK: - Metadata and orientation

  @Test("should drop what a camera adds to a JPEG and apply its orientation")
  func dropsCameraMetadataAndAppliesOrientation() throws {
    // Given - 64 x 48 stored, shown turned 90° clockwise, with EXIF (GPS, a comment, a thumbnail), XMP and a comment
    let source = TestImages.cameraJpeg(
      TestImages.cornered(64, 48, Color.blue, Color.red), TestImages.orientationRotate90)
    let read = ImageChecks.properties(source)
    #expect(read[kCGImagePropertyOrientation] as? Int == TestImages.orientationRotate90)
    #expect(read[kCGImagePropertyGPSDictionary] != nil && Self.hasEmbeddedThumbnail(source))

    // When
    let (outcome, output) = try ImageChecks.reencode(source)

    // Then - a JPEG of the picture as shown, 48 x 64
    let reencoded = try ImageChecks.reencoded(outcome)
    #expect(reencoded.mediaType == "image/jpeg")
    #expect((reencoded.width, reencoded.height) == (48, 64))
    // ...with no APP segment but the JFIF header, and no comment
    let markers = TestImages.jpegMarkersBeforeScan(output)
    #expect(markers.allSatisfy { !(0xE1...0xEF).contains($0) && $0 != 0xFE }, "markers \(markers)")
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    let written = ImageChecks.properties(output)
    #expect(written[kCGImagePropertyOrientation] == nil)
    #expect(written[kCGImagePropertyGPSDictionary] == nil)
    #expect(!Self.hasEmbeddedThumbnail(output))
    #expect(
      (written[kCGImagePropertyExifDictionary] as? [CFString: Any])?[
        kCGImagePropertyExifUserComment] == nil)
    #expect(!ImageChecks.contains(output, TestImages.userComment))
    // ...the red corner now at the top right
    let decoded = try ImageChecks.decoded(output)
    #expect((decoded.width, decoded.height) == (48, 64))
    #expect(ImageChecks.isRed(decoded.pixel(43, 4)))
    #expect(ImageChecks.isBlue(decoded.pixel(4, 4)))
    #expect(ImageChecks.isBlue(decoded.pixel(4, 59)))
    reencoded.close()
  }

  @Test("should apply each of the eight EXIF orientations")
  func appliesEachOrientation() throws {
    // The stored top-left corner, where each orientation shows it, and whether it swaps the sides
    let expected: [(Int, Corner)] = [
      (1, .topLeft), (2, .topRight), (3, .bottomRight), (4, .bottomLeft),
      (5, .topLeft), (6, .topRight), (7, .bottomRight), (8, .bottomLeft),
    ]
    for (orientation, corner) in expected {
      let source = TestImages.cameraJpeg(
        TestImages.cornered(64, 48, Color.blue, Color.red), orientation)

      let (outcome, output) = try ImageChecks.reencode(source)

      let decoded = try ImageChecks.decoded(output)
      let size = orientation >= 5 ? (48, 64) : (64, 48)
      #expect((decoded.width, decoded.height) == size, "orientation \(orientation)")
      for each in Corner.allCases {
        let pixel = decoded.pixel(each.x(decoded.width), each.y(decoded.height))
        if each == corner {
          #expect(ImageChecks.isRed(pixel), "orientation \(orientation), \(each)")
        } else {
          #expect(ImageChecks.isBlue(pixel), "orientation \(orientation), \(each)")
        }
      }
      try ImageChecks.reencoded(outcome).close()
    }
  }

  /// ImageIO writes an ICC profile only for a picture outside sRGB, so the source is a Display P3
  /// one: Android's platform encoder writes one for every picture.
  @Test("should drop the ICC profile the platform's JPEG encoder writes")
  func dropsPlatformIccProfile() throws {
    // Given - the platform encoder's own output carries an APP2 ICC_PROFILE segment
    let source = TestImages.encode(
      TestImages.cornered(64, 48, Color.blue, Color.red), .jpeg,
      colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
    #expect(TestImages.jpegMarkersBeforeScan(source).contains(0xE2))

    // When
    let (outcome, output) = try ImageChecks.reencode(source)

    // Then - only the JFIF header is left
    #expect(Array(TestImages.jpegMarkersBeforeScan(output).prefix(2)) == [0xD8, 0xE0])
    #expect(!TestImages.jpegMarkersBeforeScan(output).contains(0xE2))
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    try ImageChecks.reencoded(outcome).close()
  }

  @Test("should keep a PNG with alpha as a PNG and drop its text and time chunks")
  func keepsAlphaPngAndDropsTextChunks() throws {
    // Given - transparent on the left, blue on the right, with a text, an international text, a compressed text and a time chunk
    var bitmap = TestBitmap(width: 40, height: 20, color: Color.transparent)
    bitmap.fill(Color.blue, x: 20, y: 0, width: 20, height: 20)
    let source = ["tEXt", "iTXt", "zTXt", "tIME"].reduce(TestImages.encode(bitmap, .png)) {
      png, type in TestImages.withChunkAfterIhdr(png, type, Array("Author\0Me".utf8))
    }

    // When
    let (outcome, output) = try ImageChecks.reencode(source)

    // Then
    let reencoded = try ImageChecks.reencoded(outcome)
    #expect(reencoded.mediaType == "image/png")
    #expect((reencoded.width, reencoded.height) == (40, 20))
    let chunks = TestImages.pngChunkTypes(output)
    #expect(
      chunks.allSatisfy { !["tEXt", "iTXt", "zTXt", "tIME", "eXIf"].contains($0) },
      "chunks \(chunks)")
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    let decoded = try ImageChecks.decoded(output)
    #expect(decoded.pixel(5, 10) == Color.transparent)
    #expect(decoded.pixel(30, 10) == Color.blue)
    reencoded.close()
  }

  @Test("should write an opaque PNG as a JPEG")
  func writesOpaquePngAsJpeg() throws {
    // Given - an RGB PNG, no alpha channel
    let source = Self.rgbPng(32, 16)

    // When
    let (outcome, output) = try ImageChecks.reencode(source)

    // Then
    let reencoded = try ImageChecks.reencoded(outcome)
    #expect(reencoded.mediaType == "image/jpeg")
    #expect(Array(output.prefix(3)) == [0xFF, 0xD8, 0xFF])
    reencoded.close()
  }

  // MARK: - Size

  @Test("should bring the long edge of a 4 000 px image down to 2 560")
  func bringsLongEdgeDown() throws {
    // Given - one landscape and one portrait photo
    let landscape = TestImages.encode(
      TestImages.cornered(4_000, 300, Color.blue, Color.red, cornerSize: 64), .jpeg)
    let portrait = TestImages.encode(
      TestImages.cornered(300, 4_000, Color.blue, Color.red, cornerSize: 64), .jpeg)

    for (source, size) in [(landscape, (2_560, 192)), (portrait, (192, 2_560))] {
      // When
      let (outcome, output) = try ImageChecks.reencode(source)

      // Then
      let reencoded = try ImageChecks.reencoded(outcome)
      #expect((reencoded.width, reencoded.height) == size)
      let decoded = try ImageChecks.decoded(output)
      #expect((decoded.width, decoded.height) == size)
      #expect(ImageChecks.isRed(decoded.pixel(8, 8)))
      reencoded.close()
    }
  }

  @Test("should keep the chat geometry as it was, explicit or by default")
  func keepsChatGeometry() throws {
    // Given - a photo larger than 2 560, and one smaller
    let large = TestImages.encode(TestImages.gradient(3_000, 2_000), .jpeg)
    let small = TestImages.encode(TestImages.gradient(400, 300), .jpeg)

    for (source, size) in [(large, (2_560, 1_707)), (small, (400, 300))] {
      // When
      let explicit = try ImageChecks.reencoded(
        ImageReencoder().reencode(
          DataByteSource(Data(source)), sizeHint: Int64(source.count), geometry: .chat))
      let byDefault = try ImageChecks.reencoded(
        ImageReencoder().reencode(DataByteSource(Data(source)), sizeHint: Int64(source.count)))

      // Then - brought down, never up, never cropped
      #expect((explicit.width, explicit.height) == size)
      #expect((byDefault.width, byDefault.height) == size)
      explicit.close()
      byDefault.close()
    }
  }

  // MARK: - The media quality

  /// A reencoder whose encoder records the quality of each JPEG it is asked for, and writes what
  /// the platform's would.
  private static func recording(_ qualities: QualityLog) -> ImageReencoder {
    reencoder(
      encoder: BitmapEncoder { image, format, quality, output in
        if format == .jpeg { qualities.append(quality) }
        return BitmapEncoder.platform.encode(image, format, quality, output)
      })
  }

  @Test("should write a standard photo at JPEG quality 82, by default and when asked")
  func standardQuality() throws {
    let source = TestImages.encode(TestImages.cornered(400, 300, Color.blue, Color.red), .jpeg)
    let qualities = QualityLog()
    let reencoder = Self.recording(qualities)

    try ImageChecks.reencoded(
      reencoder.reencode(DataByteSource(Data(source)), sizeHint: Int64(source.count))
    ).close()
    try ImageChecks.reencoded(
      reencoder.reencode(
        DataByteSource(Data(source)), sizeHint: Int64(source.count), geometry: .chat,
        quality: .standard)
    ).close()

    #expect(qualities.values == [82, 82])
  }

  @Test("should write an HD photo at JPEG quality 92")
  func hdQuality() throws {
    let source = TestImages.encode(TestImages.cornered(400, 300, Color.blue, Color.red), .jpeg)
    let qualities = QualityLog()

    let (outcome, _) = try ImageChecks.reencode(
      source, with: Self.recording(qualities), quality: .hd)

    try ImageChecks.reencoded(outcome).close()
    #expect(qualities.values == [92])
  }

  @Test("should bring an HD photo's long edge to 3 840 px and a standard one's to 2 560, never up")
  func qualityEdges() throws {
    let large = TestImages.encode(TestImages.gradient(4_000, 3_000), .jpeg)
    let medium = TestImages.encode(TestImages.gradient(3_000, 2_000), .jpeg)
    let cases: [([UInt8], MediaQuality, (Int, Int))] = [
      (large, .hd, (3_840, 2_880)),
      (large, .standard, (2_560, 1_920)),
      // A picture within the HD edge keeps its size, one within the standard edge too
      (medium, .hd, (3_000, 2_000)),
      (medium, .standard, (2_560, 1_707)),
    ]
    for (source, quality, size) in cases {
      let (outcome, output) = try ImageChecks.reencode(source, quality: quality)

      let reencoded = try ImageChecks.reencoded(outcome)
      #expect((reencoded.width, reencoded.height) == size, "\(quality)")
      let decoded = try ImageChecks.decoded(output)
      #expect((decoded.width, decoded.height) == size, "\(quality)")
      reencoded.close()
    }
  }

  @Test("should drop what a camera adds to a JPEG at HD as at standard")
  func hdDropsCameraMetadata() throws {
    let source = TestImages.cameraJpeg(
      TestImages.cornered(64, 48, Color.blue, Color.red), TestImages.orientationRotate90)

    let (outcome, output) = try ImageChecks.reencode(source, quality: .hd)

    let reencoded = try ImageChecks.reencoded(outcome)
    #expect((reencoded.width, reencoded.height) == (48, 64))
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    #expect(ImageChecks.properties(output)[kCGImagePropertyGPSDictionary] == nil)
    #expect(output != source)
    reencoded.close()
  }

  @Test("should give a whistle photo the whistle geometry and quality 82 whatever the level asked")
  func whistleIgnoresTheLevel() throws {
    let source = TestImages.encode(TestImages.gradient(4_000, 3_000), .jpeg)
    let qualities = QualityLog()

    let (outcome, _) = try ImageChecks.reencode(
      source, with: Self.recording(qualities), geometry: .whistle, quality: .hd)

    let reencoded = try ImageChecks.reencoded(outcome)
    #expect((reencoded.width, reencoded.height) == (2_048, 1_536))
    #expect(qualities.values == [82])
    reencoded.close()
  }

  @Test("should refuse an HD photo that comes to more than the cap, as a standard one does")
  func hdRefusedOverTheCap() throws {
    let source = TestImages.encode(TestImages.gradient(4_000, 3_000), .jpeg)

    let (outcome, _) = try ImageChecks.reencode(
      source, with: Self.reencoder(maxOutputBytes: 1_000), quality: .hd)

    #expect(outcome == .refused(.outputTooLarge))
  }

  @Test("should make an HD photo larger than the same photo at standard")
  func hdIsLarger() throws {
    let source = TestImages.encode(TestImages.gradient(4_000, 3_000), .jpeg)

    let (standardOutcome, standard) = try ImageChecks.reencode(source, quality: .standard)
    let (hdOutcome, hd) = try ImageChecks.reencode(source, quality: .hd)

    #expect(hd.count > standard.count, "\(hd.count) over \(standard.count)")
    try ImageChecks.reencoded(standardOutcome).close()
    try ImageChecks.reencoded(hdOutcome).close()
  }

  // MARK: - The whistle geometry

  @Test(
    "should bring every whistle photo to a long edge of exactly 2 048, up or down, and its short edge to a multiple of 64"
  )
  func bringsWhistlePhotoToItsGeometry() throws {
    // The source as shown, and the output: a camera photo, a phone screenshot in portrait, a small
    // landscape picture, a square, and the same screenshot in landscape
    let cases: [((Int, Int), (Int, Int))] = [
      ((4_000, 3_000), (2_048, 1_536)),
      ((1_170, 2_532), (896, 2_048)),
      ((300, 200), (2_048, 1_344)),
      ((100, 100), (2_048, 2_048)),
      ((2_532, 1_170), (2_048, 896)),
    ]
    for (source, expected) in cases {
      let bytes = TestImages.encode(TestImages.gradient(source.0, source.1), .jpeg)

      // When
      let (outcome, output) = try ImageChecks.reencode(bytes, geometry: .whistle)

      // Then - the outcome and the bytes agree, and the bytes are clean
      let reencoded = try ImageChecks.reencoded(outcome)
      #expect((reencoded.width, reencoded.height) == expected, "\(source)")
      let decoded = try ImageChecks.decoded(output)
      #expect((decoded.width, decoded.height) == expected, "\(source)")
      #expect(min(decoded.width, decoded.height) % 64 == 0)
      #expect(ContainerMetadataGuard.checkImage(output) == .clean)
      reencoded.close()
    }
  }

  @Test("should centre-crop a whistle photo's short edge and keep its aspect")
  func centreCropsWhistlePhoto() throws {
    // Given - 300 x 206 with a red square of 40 in its middle: scaled to 2 048 x 1 406, the crop takes 31 rows off the top and the bottom
    var bitmap = TestBitmap(width: 300, height: 206, color: Color.blue)
    bitmap.fill(Color.red, x: 130, y: 83, width: 40, height: 40)
    let source = TestImages.encode(bitmap, .png)

    // When
    let (outcome, output) = try ImageChecks.reencode(source, geometry: .whistle)

    // Then - 2 048 x 1 344
    let decoded = try ImageChecks.decoded(output)
    #expect((decoded.width, decoded.height) == (2_048, 1_344))
    // ...the square still square, about 273 px, so the picture was cropped and not squeezed
    let across = (0..<decoded.width).count {
      ImageChecks.isRed(decoded.pixel($0, decoded.height / 2))
    }
    let down = (0..<decoded.height).count {
      ImageChecks.isRed(decoded.pixel(decoded.width / 2, $0))
    }
    #expect(
      (266...280).contains(across) && (266...280).contains(down) && abs(across - down) <= 4,
      "\(across) x \(down)")
    // ...and still in the middle
    let column = (0..<decoded.height).filter {
      ImageChecks.isRed(decoded.pixel(decoded.width / 2, $0))
    }
    let top = try #require(column.first)
    let bottom = try #require(column.last)
    #expect(abs((top + bottom) / 2 - decoded.height / 2) <= 3, "\(top)..\(bottom)")
    try ImageChecks.reencoded(outcome).close()
  }

  @Test("should apply a camera photo's orientation before the whistle geometry")
  func appliesOrientationBeforeWhistleGeometry() throws {
    // Given - 64 x 48 stored, shown turned 90° clockwise: 48 x 64 as shown
    let source = TestImages.cameraJpeg(
      TestImages.cornered(64, 48, Color.blue, Color.red), TestImages.orientationRotate90)

    // When
    let (outcome, output) = try ImageChecks.reencode(source, geometry: .whistle)

    // Then - portrait, 1 536 x 2 048, the red corner at the top right
    let decoded = try ImageChecks.decoded(output)
    #expect((decoded.width, decoded.height) == (1_536, 2_048))
    #expect(ImageChecks.isRed(decoded.pixel(decoded.width - 40, 40)))
    #expect(ImageChecks.isBlue(decoded.pixel(40, 40)))
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    try ImageChecks.reencoded(outcome).close()
  }

  @Test("should refuse a whistle photo too narrow for a short edge of 64")
  func refusesTooNarrowWhistlePhoto() throws {
    // Given - 4 000 x 100: at a long edge of 2 048 the short one comes to 51
    let source = TestImages.encode(TestImages.gradient(4_000, 100), .jpeg)

    // When
    let (outcome, _) = try ImageChecks.reencode(source, geometry: .whistle)

    // Then
    #expect(outcome == .refused(.tooNarrow))
  }

  @Test("should give the whistle box its exact scale and centred crop")
  func givesWhistleBoxItsScaleAndCrop() {
    #expect(
      ImageReencoder.boxOf(300, 206, .whistle)
        == OutputBox(scaledWidth: 2_048, scaledHeight: 1_406, width: 2_048, height: 1_344))
    #expect(
      OutputBox(scaledWidth: 2_048, scaledHeight: 1_406, width: 2_048, height: 1_344).cropTop == 31)
    #expect(
      OutputBox(scaledWidth: 2_048, scaledHeight: 1_406, width: 2_048, height: 1_344).cropLeft == 0)
    #expect(
      ImageReencoder.boxOf(1_170, 2_532, .whistle)
        == OutputBox(scaledWidth: 946, scaledHeight: 2_048, width: 896, height: 2_048))
    #expect(
      OutputBox(scaledWidth: 946, scaledHeight: 2_048, width: 896, height: 2_048).cropLeft == 25)
    // Exactly one step of 64, and just under it
    #expect(
      ImageReencoder.boxOf(3_200, 100, .whistle)
        == OutputBox(scaledWidth: 2_048, scaledHeight: 64, width: 2_048, height: 64))
    #expect(ImageReencoder.boxOf(4_000, 100, .whistle) == nil)
    // The chat box: down to 2 560, never up, never cropped
    #expect(
      ImageReencoder.boxOf(3_000, 2_000, .chat)
        == OutputBox(scaledWidth: 2_560, scaledHeight: 1_707, width: 2_560, height: 1_707))
    #expect(
      ImageReencoder.boxOf(400, 300, .chat)
        == OutputBox(scaledWidth: 400, scaledHeight: 300, width: 400, height: 300))
  }

  @Test("should choose the geometry from the conversation, the whistle one when it is not known")
  func choosesGeometryFromConversation() {
    #expect(ImageGeometry.forConversation(ConversationType.direct) == .chat)
    #expect(ImageGeometry.forConversation(ConversationType.group) == .chat)
    #expect(ImageGeometry.forConversation(ConversationType.whistle) == .whistle)
    #expect(ImageGeometry.forConversation(nil) == .whistle)
  }

  @Test("should read a source longer than its provider said")
  func readsSourceLongerThanSaid() throws {
    // Given - a provider that under-reports the size
    let source = TestImages.encode(TestImages.gradient(400, 300), .jpeg)

    // When
    let (outcome, _) = try ImageChecks.reencode(source, sizeHint: 10)

    // Then
    let reencoded = try ImageChecks.reencoded(outcome)
    #expect((reencoded.width, reencoded.height) == (400, 300))
    reencoded.close()
  }

  @Test("should refuse a header over 100 MP before allocating its pixels")
  func refusesHeaderOverPixelCap() throws {
    // Given - headers written byte by byte; no pixel data of that size exists
    let headers = [
      TestJpeg.header(width: 10_001, height: 10_000), TestPng.header(width: 10_000, height: 10_001),
      TestJpeg.header(width: 65_000, height: 1_539),
    ]

    for header in headers {
      // When
      let (outcome, output) = try ImageChecks.reencode(header)

      // Then - refused for its pixels, not as undecodable
      #expect(outcome == .refused(.tooManyPixels))
      #expect(output.isEmpty)
    }
  }

  /// ImageIO answers no size for these, past its own limits; the cap reads the bytes' own.
  @Test("should refuse a GIF or WebP header over 100 MP for its pixels, and one past Int64 too")
  func refusesOtherHeadersOverPixelCap() throws {
    // Given - a GIF logical screen, a VP8X canvas, a VP8L frame, and a PNG of 2^32 − 1 a side
    let gif =
      Array("GIF89a".utf8) + [0xFF, 0xFF, 0xD0, 0x07, 0x91, 0, 0] + [UInt8](repeating: 0, count: 12)
      + [0x3B]
    let vp8x = TestImages.riffWebp(
      TestImages.riffChunk("VP8X", [0, 0, 0, 0, 0xFF, 0x3F, 0, 0xFF, 0x3F, 0])
        + TestImages.riffChunk("VP8L", [0x2F, 0, 0, 0, 0]))
    // 16 384 x 7 000: 14 bits of 16 383, then 14 of 6 999
    let bits = 16_383 | 6_999 << 14
    let vp8l = TestImages.riffWebp(
      TestImages.riffChunk("VP8L", [0x2F] + TestImages.littleEndian32(bits) + [0, 0, 0, 0]))
    let png =
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
      + TestImages.chunk("IHDR", [UInt8](repeating: 0xFF, count: 8) + [8, 6, 0, 0, 0])
      + TestImages.chunk("IEND", [])

    for header in [gif, vp8x, vp8l, png] {
      // When
      let (outcome, output) = try ImageChecks.reencode(header)

      // Then
      #expect(outcome == .refused(.tooManyPixels))
      #expect(output.isEmpty)
    }
    #expect(ImageReencoder.storedSize(UnsafeRawBufferPointer(start: nil, count: 0), .heif) == nil)
  }

  @Test("should not refuse a header of exactly 100 MP for its pixels")
  func doesNotRefuseHeaderAtPixelCap() throws {
    let (outcome, _) = try ImageChecks.reencode(TestJpeg.header(width: 10_000, height: 10_000))

    #expect(outcome != .refused(.tooManyPixels))
  }

  @Test("should refuse a source over its byte cap")
  func refusesSourceOverByteCap() throws {
    // Given - a cap of 1 000 bytes, a JPEG over it, and a provider that says so or says nothing
    let source = TestImages.encode(TestImages.gradient(200, 150), .jpeg)
    #expect(source.count > 1_000)
    let capped = Self.reencoder(maxSourceBytes: 1_000)

    for hint in [Int64(source.count), nil] {
      // When
      let outcome = try capped.reencode(DataByteSource(Data(source)), sizeHint: hint)

      // Then
      #expect(outcome == .refused(.sourceTooLarge))
    }
  }

  @Test("should refuse an output over its cap")
  func refusesOutputOverCap() throws {
    let source = TestImages.encode(TestImages.gradient(200, 150), .jpeg)
    let capped = Self.reencoder(maxOutputBytes: 500)

    let outcome = try capped.reencode(DataByteSource(Data(source)), sizeHint: Int64(source.count))

    #expect(outcome == .refused(.outputTooLarge))
  }

  // MARK: - Memory only

  @Test("should hold the output in memory, and zero it and recycle the bitmap once closed")
  func holdsOutputInMemoryAndZeroesItOnClose() throws {
    // Given
    let source = TestImages.encode(TestImages.gradient(400, 300), .jpeg)

    // When
    let reencoded = try ImageChecks.reencoded(
      ImageReencoder().reencode(DataByteSource(Data(source)), sizeHint: Int64(source.count)))
    let encoded = reencoded.encoded
    let written = encoded.withUnsafeBytes { [UInt8]($0) }

    // Then - the whole JPEG
    #expect(written.count == encoded.count)
    #expect(Array(written.prefix(3)) == [0xFF, 0xD8, 0xFF])
    #expect(ContainerMetadataGuard.checkImage(written) == .clean)
    #expect(reencoded.bitmap != nil)
    // ...and once closed, nothing left of it
    reencoded.close()
    #expect(reencoded.bitmap == nil)
    #expect(encoded.withUnsafeBytes { $0.allSatisfy { $0 == 0 } })
    #expect(encoded.count == written.count)
    // ...and the outcome equals only itself
    let other = try ImageReencoder().reencode(
      DataByteSource(Data(source)), sizeHint: Int64(source.count))
    #expect(ReencodeOutcome.reencoded(reencoded) == .reencoded(reencoded))
    #expect(ReencodeOutcome.reencoded(reencoded) != other)
    try ImageChecks.reencoded(other).close()
  }

  // MARK: - Other still formats

  @Test("should re-encode a still GIF as a JPEG without its comment")
  func reencodesStillGif() throws {
    // Given - 32 x 24, blue with a red corner, and a comment extension
    let source = TestImages.gif(32, 24, cornerSize: 8)
    #expect(ImageChecks.contains(source, TestImages.userComment))

    // When
    let (outcome, output) = try ImageChecks.reencode(source)

    // Then
    let reencoded = try ImageChecks.reencoded(outcome)
    #expect((reencoded.width, reencoded.height) == (32, 24))
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    #expect(!ImageChecks.contains(output, TestImages.userComment))
    let decoded = try ImageChecks.decoded(output)
    #expect((decoded.width, decoded.height) == (32, 24))
    #expect(ImageChecks.isRed(decoded.pixel(2, 2)))
    #expect(ImageChecks.isBlue(decoded.pixel(28, 20)))
    reencoded.close()
  }

  /// The source is a lossless WebP (`TestWebp`), where Android's is lossy: ImageIO cannot write
  /// WebP.
  @Test("should re-encode a still WebP as a JPEG without its EXIF")
  func reencodesStillWebp() throws {
    // Given - an extended WebP whose EXIF chunk carries GPS, a comment and a thumbnail
    let bitmap = TestImages.cornered(64, 48, Color.blue, Color.red)
    let exifSegment = TestImages.exifSegment(
      1, TestImages.encode(TestImages.gradient(16, 12), .jpeg, quality: 50))
    // The segment's marker, length and "Exif\0\0" left out: a WebP holds the TIFF structure
    let source = TestImages.webpWithExif(
      TestImages.encode(bitmap, .webp, quality: 95), 64, 48, Array(exifSegment[10...]))
    #expect(ImageChecks.contains(source, TestImages.userComment))

    // When
    let (outcome, output) = try ImageChecks.reencode(source)

    // Then
    let reencoded = try ImageChecks.reencoded(outcome)
    #expect(reencoded.mediaType == "image/jpeg")
    #expect((reencoded.width, reencoded.height) == (64, 48))
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    #expect(!ImageChecks.contains(output, TestImages.userComment))
    #expect(ImageChecks.properties(output)[kCGImagePropertyGPSDictionary] == nil)
    let decoded = try ImageChecks.decoded(output)
    #expect(ImageChecks.isRed(decoded.pixel(4, 4)))
    #expect(ImageChecks.isBlue(decoded.pixel(59, 43)))
    reencoded.close()
  }

  @Test(
    "should take an HEIF or an AVIF to the decoder, refusing one it cannot read as undecodable")
  func takesBrokenHeifToDecoder() throws {
    // Given - an HEIC and an AVIF whose brand is right and whose boxes are not
    let tail = (0..<10_000).map { UInt8(truncatingIfNeeded: $0 * 31) }
    let sources: [[UInt8]] = [
      [0, 0, 0, 0x18] + Array("ftypheic".utf8) + tail,
      [0, 0, 0, 0x18] + Array("ftypavif".utf8) + tail,
    ]

    for source in sources {
      // When
      let counted = CountingSource(source)
      let outcome = try ImageReencoder().reencode(counted, sizeHint: Int64(source.count))

      // Then - read in full for the decoder, not turned away by its format
      #expect(outcome == .refused(.undecodable))
      #expect(counted.bytesRead == source.count)
    }
  }
}

/// The formats and qualities an encoder was asked for, in order.
final class EncoderLog: @unchecked Sendable {
  private let lock = NSLock()
  private var logged: [(format: BitmapEncoder.Format, quality: Int)] = []

  var values: [(format: BitmapEncoder.Format, quality: Int)] { lock.withLock { logged } }

  func append(_ format: BitmapEncoder.Format, _ quality: Int) {
    lock.withLock { logged.append((format, quality)) }
  }
}
