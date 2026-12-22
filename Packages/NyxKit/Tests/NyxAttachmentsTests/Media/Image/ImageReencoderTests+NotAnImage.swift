import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The tests of `ImageReencoderTests` on not an image; on the platform's codecs (ImageReencoderDeviceTest); iOS: the metadata ImageIO writes; iOS: HEIF; iOS: colour and the encoder's settings; iOS: failures; helpers.
extension ImageReencoderTests {
  // MARK: - Not an image

  @Test("should refuse what is not a still image format as not an image, reading only its head")
  func refusesNonImageReadingOnlyItsHead() throws {
    // Given - a PDF, an MP4, a ZIP, an SVG and plain text, each far longer than the sniffer's head
    let tail = [UInt8](repeating: 0, count: 100_000)
    let sources: [[UInt8]] = [
      Array("%PDF-1.7\n".utf8) + tail,
      [0, 0, 0, 0x18] + Array("ftypisom".utf8) + tail,
      [0x50, 0x4B, 0x03, 0x04] + tail,
      Array("<svg xmlns=\"http://www.w3.org/2000/svg\">".utf8) + tail,
      Array("Taken at home, 44 49 N".utf8) + [UInt8](repeating: 0x20, count: 100_000),
    ]

    for source in sources {
      // When
      let counted = CountingSource(source)
      let outcome = try ImageReencoder().reencode(counted, sizeHint: Int64(source.count))

      // Then
      #expect(outcome == .refused(.notAnImage))
      #expect(counted.bytesRead <= 4_096, "read \(counted.bytesRead)")
    }
  }

  @Test("should refuse an animated GIF, WebP or PNG as animated")
  func refusesAnimatedImages() throws {
    // Given - a GIF of two frames, a WebP with ANIM and two ANMF frames, and a PNG with an acTL chunk before its image data
    let png = TestImages.encode(
      TestImages.cornered(16, 16, Color.blue, Color.red, cornerSize: 4), .png)
    let stillWebp = TestImages.encode(
      TestImages.cornered(16, 16, Color.blue, Color.red, cornerSize: 4), .webp)
    let animated = [
      TestImages.gif(16, 16, frames: 2),
      TestImages.animatedWebp(stillWebp, 16, 16),
      TestImages.withChunkAfterIhdr(
        png, "acTL", TestImages.bigEndian32(2) + TestImages.bigEndian32(0)),
    ]

    for source in animated {
      let (outcome, _) = try ImageChecks.reencode(source)

      #expect(outcome == .refused(.animated))
    }
  }

  @Test("should refuse bytes that start like a JPEG but are not one as undecodable")
  func refusesBrokenJpegAsUndecodable() throws {
    let broken: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9] + [UInt8](repeating: 0, count: 16)

    let (outcome, output) = try ImageChecks.reencode(broken)

    #expect(outcome == .refused(.undecodable))
    #expect(output.isEmpty)
  }

  // MARK: - On the platform's codecs (ImageReencoderDeviceTest)

  @Test(
    "should re-encode a still HEIC as a JPEG without its EXIF",
    .enabled(if: ImageReencoderTests.canWrite("public.heic")))
  func reencodesStillHeicWithoutItsExif() throws {
    // Given - 64 x 48, blue with a red corner, with an EXIF Make, Model and GPS position
    let source = try Self.heif("public.heic", frames: 1, properties: Self.cameraProperties)
    #expect(ImageChecks.contains(source, Self.cameraMake))
    #expect(ImageChecks.properties(source)[kCGImagePropertyGPSDictionary] != nil)

    // When
    let (outcome, output) = try ImageChecks.reencode(source)

    // Then - a JPEG with none of them, which the guard passes
    let reencoded = try ImageChecks.reencoded(outcome)
    #expect(reencoded.mediaType == "image/jpeg")
    #expect((reencoded.width, reencoded.height) == (64, 48))
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    #expect(!ImageChecks.contains(output, Self.cameraMake))
    let written = ImageChecks.properties(output)
    #expect(written[kCGImagePropertyGPSDictionary] == nil)
    let tiff = written[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
    #expect(tiff?[kCGImagePropertyTIFFMake] == nil && tiff?[kCGImagePropertyTIFFModel] == nil)
    // ...and the picture
    let decoded = try ImageChecks.decoded(output)
    #expect(ImageChecks.isRed(decoded.pixel(4, 4)))
    #expect(ImageChecks.isBlue(decoded.pixel(59, 43)))
    reencoded.close()
  }

  /// Android's case writes an Ultra HDR JPEG, whose gain map is ISO 21496-1's. The simulator's
  /// ImageIO writes no such gain map, so the photos here carry Apple's own, as an iPhone's camera
  /// writes it: in a JPEG, a second image the MPF segment points to; in an HEIC, an auxiliary image
  /// (`docs/parity.md`, Image decoder).
  @Test(
    "should drop the gain map of an HDR photo from the photo and its thumbnail",
    .enabled(if: ImageReencoderTests.gainMapped("public.jpeg") != nil))
  func dropsGainMapFromPhotoAndThumbnail() throws {
    // Given - 640 x 480 with a gain map, as JPEG and, where ImageIO writes it, HEIC
    let types = ["public.jpeg"] + (Self.canWrite("public.heic") ? ["public.heic"] : [])
    for type in types {
      let source = try #require(Self.gainMapped(type), "\(type)")
      if type == "public.jpeg" { #expect(ImageChecks.contains(source, "MPF\0")) }

      // When
      let (outcome, output) = try ImageChecks.reencode(source)

      // Then - re-encoded, not refused: ImageIO reads one image, the gain map aside
      let photo = try ImageChecks.reencoded(outcome)
      #expect(photo.mediaType == "image/jpeg", "\(type)")
      #expect((photo.width, photo.height) == (640, 480), "\(type)")
      // ...a plain JPEG, which neither ImageIO nor the guard finds a gain map in
      #expect(!Self.hasGainMap(output), "\(type)")
      #expect(ContainerMetadataGuard.checkImage(output) == .clean, "\(type)")
      // ...from a bitmap of standard dynamic range, and so is its thumbnail
      let bitmap = try #require(photo.bitmap)
      if #available(iOS 18, macOS 15, *) {
        #expect(bitmap.contentHeadroom <= 1, "\(type)")
      }
      guard case .made(let thumbnail) = Thumbnailer().thumbnail(bitmap) else {
        Issue.record("No thumbnail: \(type)")
        photo.close()
        continue
      }
      #expect(ContainerMetadataGuard.checkImage(thumbnail) == .clean, "\(type)")
      #expect(!Self.hasGainMap([UInt8](thumbnail)), "\(type)")
      photo.close()
    }
  }

  // MARK: - iOS: the metadata ImageIO writes

  @Test("should drop the Exif and Photoshop blocks ImageIO writes into every JPEG")
  func dropsImageIoJpegBlocks() throws {
    // Given - an encoder that writes what ImageIO writes for a Display P3 picture: Exif, APP13 and an ICC profile
    let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let encoder = writingEncoder { image, format, quality in
      let tagged = image.copy(colorSpace: p3) ?? image
      return platformBytes(tagged, format, quality)
    }
    let written = platformBytes(
      TestImages.cornered(64, 48, Color.blue, Color.red).cgImage(colorSpace: p3), .jpeg, 82)
    let platformMarkers = TestImages.jpegMarkersBeforeScan(written)
    #expect(
      platformMarkers.contains(0xE1) && platformMarkers.contains(0xE2)
        && platformMarkers.contains(0xED))
    let source = TestImages.encode(TestImages.gradient(64, 48), .jpeg)

    // When
    let (outcome, output) = try ImageChecks.reencode(source, with: Self.reencoder(encoder: encoder))

    // Then - none of them, and the guard passes it
    let markers = TestImages.jpegMarkersBeforeScan(output)
    #expect(
      !markers.contains(0xE1) && !markers.contains(0xE2) && !markers.contains(0xED),
      "markers \(markers)")
    #expect(ContainerMetadataGuard.checkImage(output) == .clean)
    try ImageChecks.reencoded(outcome).close()
  }

  @Test("should leave what else an encoder writes to the guard's caller")
  func leavesOtherMetadataInPlace() throws {
    // Given - an encoder that regressed into writing XMP
    let xmp = TestImages.segment(0xE1, Array("http://ns.adobe.com/xap/1.0/\0<x:xmpmeta/>".utf8))
    let encoder = writingEncoder { image, format, quality in
      TestImages.withSegmentAfterSoi(platformBytes(image, format, quality), xmp)
    }
    let source = TestImages.encode(TestImages.gradient(64, 48), .jpeg)

    // When
    let (outcome, output) = try ImageChecks.reencode(source, with: Self.reencoder(encoder: encoder))

    // Then - it reaches the output, where the guard finds it
    #expect(ContainerMetadataGuard.checkImage(output) == .rejected(found: "APP1"))
    try ImageChecks.reencoded(outcome).close()
  }

  // MARK: - iOS: HEIF

  @Test(
    "should refuse an HEIF sequence as animated, as ImageIO reads it",
    .enabled(if: ImageReencoderTests.canWrite("public.heics")))
  func refusesHeifSequence() throws {
    let source = try Self.heif("public.heics", frames: 2)

    let (outcome, _) = try ImageChecks.reencode(source)

    #expect(outcome == .refused(.animated))
  }

  @Test(
    "should re-encode the primary image of an HEIC of two that is no sequence, a stereo pair among them",
    .enabled(if: ImageReencoderTests.canWrite("public.heic")))
  func reencodesPrimaryImageOfHeifCollection() throws {
    // Given - a spatial photo's stereo pair, its left image first and primary, and two images whose
    // second is the primary: the one blue with a red corner, the other red with a blue corner
    let primary = TestImages.cornered(64, 48, Color.blue, Color.red)
    let other = TestImages.cornered(64, 48, Color.red, Color.blue)
    let stereoPair = try Self.heif(
      "public.heic",
      [(primary, Self.stereoPairImage(left: true)), (other, Self.stereoPairImage(left: false))])
    let primarySecond = try Self.heif(
      "public.heic",
      [
        (other, [kCGImagePropertyPrimaryImage: false]),
        (primary, [kCGImagePropertyPrimaryImage: true]),
      ])

    for (source, primaryIndex) in [(stereoPair, 0), (primarySecond, 1)] {
      // ImageIO reads two images, no sequence, and which is the primary
      let read = try #require(CGImageSourceCreateWithData(Data(source) as CFData, nil))
      #expect(CGImageSourceGetCount(read) == 2)
      #expect(CGImageSourceGetType(read) as String? == "public.heic")
      #expect(CGImageSourceGetPrimaryImageIndex(read) == primaryIndex)

      // When
      let (outcome, output) = try ImageChecks.reencode(source)

      // Then - one JPEG of the primary image, which the guard passes
      let reencoded = try ImageChecks.reencoded(outcome)
      #expect(reencoded.mediaType == "image/jpeg")
      #expect((reencoded.width, reencoded.height) == (64, 48))
      #expect(ContainerMetadataGuard.checkImage(output) == .clean)
      let decoded = try ImageChecks.decoded(output)
      #expect(ImageChecks.isRed(decoded.pixel(4, 4)), "primary \(primaryIndex)")
      #expect(ImageChecks.isBlue(decoded.pixel(59, 43)), "primary \(primaryIndex)")
      reencoded.close()
    }
  }

  // MARK: - iOS: colour and the encoder's settings

  @Test("should write a picture outside sRGB in sRGB")
  func convertsToSrgb() throws {
    // Given - Display P3 red at 200 of 255, which sRGB holds at about 218
    let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let source = TestImages.encode(
      TestBitmap(width: 32, height: 32, color: 0xFFC8_0000), .png, colorSpace: p3)
    let jpeg = TestImages.encode(
      TestBitmap(width: 32, height: 32, color: 0xFFC8_0000), .jpeg, quality: 100, colorSpace: p3)

    for bytes in [source, jpeg] {
      // When
      let (outcome, output) = try ImageChecks.reencode(bytes)

      // Then - converted, not the P3 values taken as sRGB ones
      let red = TestImages.Color.redChannel(try ImageChecks.decoded(output).pixel(16, 16))
      #expect((210...226).contains(red), "red \(red)")
      try ImageChecks.reencoded(outcome).close()
    }
  }

  @Test("should ask the encoder for a JPEG at quality 82, or a PNG for a picture with alpha")
  func asksEncoderForFormatAndQuality() throws {
    let asked = EncoderLog()
    let encoder = writingEncoder { image, format, quality in
      asked.append(format, quality)
      return platformBytes(image, format, quality)
    }
    let opaque = TestImages.encode(TestImages.gradient(32, 16), .jpeg)
    let alpha = TestImages.encode(TestImages.cornered(32, 16, Color.transparent, Color.red), .png)

    for source in [opaque, alpha] {
      try ImageChecks.reencoded(
        ImageChecks.reencode(source, with: Self.reencoder(encoder: encoder)).0
      ).close()
    }

    #expect(asked.values.map(\.format) == [.jpeg, .png])
    #expect(asked.values.first?.quality == 82)
  }

  @Test("should read the type ImageIO names as the sniffed one, HEIF and AVIF for each other")
  func matchesDecoderTypeToSniffedFormat() {
    #expect(ImageReencoder.decodesAs(.jpeg, "public.jpeg"))
    #expect(!ImageReencoder.decodesAs(.jpeg, "public.png"))
    #expect(!ImageReencoder.decodesAs(.png, nil))
    #expect(ImageReencoder.decodesAs(.gif, "com.compuserve.gif"))
    #expect(ImageReencoder.decodesAs(.webp, "org.webmproject.webp"))
    #expect(!ImageReencoder.decodesAs(.webp, "public.heic"))
    for type in ["public.heic", "public.heif", "public.heics", "public.avif", "public.avis"] {
      #expect(ImageReencoder.decodesAs(.heif, type) && ImageReencoder.decodesAs(.avif, type))
    }
    #expect(!ImageReencoder.decodesAs(.heif, "public.jpeg"))
  }

  // MARK: - iOS: failures

  @Test("should refuse what the encoder fails to write, or writes as no JPEG, as an encode failure")
  func refusesEncoderFailure() throws {
    let source = TestImages.encode(TestImages.gradient(64, 48), .jpeg)
    let failing = BitmapEncoder { _, _, _, _ in false }
    let garbage = writingEncoder { _, _, _ in [UInt8](repeating: 0x42, count: 64) }
    let truncated = writingEncoder { image, format, quality in
      Array(platformBytes(image, format, quality).prefix(20))
    }

    for encoder in [failing, garbage, truncated] {
      let (outcome, _) = try ImageChecks.reencode(source, with: Self.reencoder(encoder: encoder))

      #expect(outcome == .refused(.encodeFailed))
    }
  }

  @Test("should hand what the source throws to the caller")
  func rethrowsSourceFailure() {
    let source = TestImages.encode(TestImages.noise(256, 256), .jpeg)
    #expect(source.count > 5_001)

    // In the head, in the rest, and at the one more byte that tells a full buffer from its end
    for after in [0, 100, 5_000, source.count] {
      #expect(throws: FailingSource.Failure.self) {
        try ImageReencoder().reencode(
          FailingSource(source, after: after), sizeHint: Int64(source.count))
      }
    }
  }

  @Test("should grow its buffer past the size the provider said, up to the cap")
  func growsBufferUpToCap() throws {
    // Given - 1 byte said, the whole source read; a cap one byte short of it refuses
    let source = TestImages.encode(TestImages.noise(256, 256), .jpeg)
    #expect(source.count > 4_096)

    let (outcome, _) = try ImageChecks.reencode(source, with: Self.reencoder(), sizeHint: 1)
    let exact = try Self.reencoder(maxSourceBytes: source.count).reencode(
      DataByteSource(Data(source)), sizeHint: nil)
    let short = try Self.reencoder(maxSourceBytes: source.count - 1).reencode(
      DataByteSource(Data(source)), sizeHint: nil)

    // Then
    try ImageChecks.reencoded(outcome).close()
    try ImageChecks.reencoded(exact).close()
    #expect(short == .refused(.sourceTooLarge))
  }

  // MARK: - Helpers

  /// The JPEG qualities an encoder was asked for, in order.
  final class QualityLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int] = []

    var values: [Int] { lock.withLock { stored } }

    func append(_ quality: Int) { lock.withLock { stored.append(quality) } }
  }

  enum Corner: CaseIterable {
    case topLeft, topRight, bottomRight, bottomLeft

    func x(_ width: Int) -> Int {
      switch self {
      case .topLeft, .bottomLeft: 4
      case .topRight, .bottomRight: width - 5
      }
    }

    func y(_ height: Int) -> Int {
      switch self {
      case .topLeft, .topRight: 4
      case .bottomRight, .bottomLeft: height - 5
      }
    }
  }

  static func reencoder(
    encoder: BitmapEncoder = .platform,
    maxSourceBytes: Int = ImageReencoder.maxSourceBytes,
    maxOutputBytes: Int = ImageReencoder.maxOutputBytes
  ) -> ImageReencoder {
    ImageReencoder(encoder: encoder, maxSourceBytes: maxSourceBytes, maxOutputBytes: maxOutputBytes)
  }

  /// An RGB PNG, colour type 2: no alpha channel, every pixel the same grey.
  static func rgbPng(_ width: Int, _ height: Int) -> [UInt8] {
    let raw = (0..<height * (1 + 3 * width)).map { $0 % (1 + 3 * width) == 0 ? UInt8(0) : 0x40 }
    let ihdr = TestImages.bigEndian32(width) + TestImages.bigEndian32(height) + [8, 2, 0, 0, 0]
    return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + TestImages.chunk("IHDR", ihdr)
      + TestImages.chunk("IDAT", TestDeflate.zlib(raw)) + TestImages.chunk("IEND", [])
  }

  /// Whether `bytes` embed a JPEG of their own, an EXIF thumbnail: `ExifInterface.hasThumbnail`.
  /// ImageIO makes a thumbnail of a small picture whether one is embedded or not, so this looks
  /// for a second SOI, which no entropy-coded data holds (an `FF` there is followed by `00` or a
  /// restart marker).
  static func hasEmbeddedThumbnail(_ bytes: [UInt8]) -> Bool {
    guard bytes.count > 3 else { return false }
    return (1..<bytes.count - 2).contains {
      bytes[$0] == 0xFF && bytes[$0 + 1] == 0xD8 && bytes[$0 + 2] == 0xFF
    }
  }

  /// Whether ImageIO here writes the uniform type `type`.
  static func canWrite(_ type: String) -> Bool {
    (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(type)
  }

  /// A 64 x 48 picture, blue with a red corner, `frames` times over, as ImageIO writes `type`,
  /// each with `properties`.
  static func heif(_ type: String, frames: Int, properties: [CFString: Any]? = nil)
    throws -> [UInt8]
  {
    let image = TestImages.cornered(64, 48, Color.blue, Color.red)
    return try heif(type, Array(repeating: (image, properties), count: frames))
  }

  /// `images` as ImageIO writes `type`, in order, each with its properties.
  static func heif(_ type: String, _ images: [(TestBitmap, [CFString: Any]?)]) throws
    -> [UInt8]
  {
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, type as CFString, images.count, nil))
    for (image, properties) in images {
      CGImageDestinationAddImage(destination, image.cgImage(), properties as CFDictionary?)
    }
    #expect(CGImageDestinationFinalize(destination))
    return [UInt8](data as Data)
  }

  /// The camera's name the HEIC case writes, and looks for in the output.
  static let cameraMake = "NyxTestCam"

  /// What a camera writes into a photo's EXIF: its make and model, and where it was.
  static var cameraProperties: [CFString: Any] {
    [
      kCGImagePropertyTIFFDictionary: [
        kCGImagePropertyTIFFMake: cameraMake, kCGImagePropertyTIFFModel: "NyxTestCam 1",
      ],
      kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 44.82, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 20.46, kCGImagePropertyGPSLongitudeRef: "E",
      ] as [CFString: Any],
    ]
  }

  /// The properties of one image of a spatial photo's stereo pair, its left or its right.
  static func stereoPairImage(left: Bool) -> [CFString: Any] {
    let side = left ? kCGImagePropertyGroupImageIsLeftImage : kCGImagePropertyGroupImageIsRightImage
    let group: [CFString: Any] = [
      kCGImagePropertyGroupIndex: 0,
      kCGImagePropertyGroupType: kCGImagePropertyGroupTypeStereoPair,
      side: true,
    ]
    return [kCGImagePropertyGroups: group]
  }

  /// A 640 x 480 photo as ImageIO writes `type` with Apple's gain map; nil when ImageIO here
  /// writes none.
  static func gainMapped(_ type: String) -> [UInt8]? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, TestImages.gradient(640, 480).cgImage(), nil)
    CGImageDestinationAddAuxiliaryDataInfo(
      destination, kCGImageAuxiliaryDataTypeHDRGainMap, appleGainMap(160, 120) as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    let bytes = [UInt8](data as Data)
    return hasGainMap(bytes) ? bytes : nil
  }

  /// Whether ImageIO reads a gain map, Apple's or an ISO one, with the first image of `bytes`.
  static func hasGainMap(_ bytes: [UInt8]) -> Bool {
    guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil) else { return false }
    var types = [kCGImageAuxiliaryDataTypeHDRGainMap]
    if #available(iOS 18, macOS 15, *) { types.append(kCGImageAuxiliaryDataTypeISOGainMap) }
    return types.contains { CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil }
  }

  /// Apple's gain map as ImageIO takes it: `width` × `height` 8-bit gains of one half, and the
  /// headroom they reach.
  static func appleGainMap(_ width: Int, _ height: Int) -> [CFString: Any] {
    let metadata = CGImageMetadataCreateMutable()
    let namespace = "http://ns.apple.com/HDRGainMap/1.0/" as CFString
    CGImageMetadataRegisterNamespaceForPrefix(metadata, namespace, "HDRGainMap" as CFString, nil)
    CGImageMetadataSetValueWithPath(
      metadata, nil, "HDRGainMap:HDRGainMapVersion" as CFString, 65_536 as CFNumber)
    CGImageMetadataSetValueWithPath(
      metadata, nil, "HDRGainMap:HDRGainMapHeadroom" as CFString, 4.0 as CFNumber)
    return [
      kCGImageAuxiliaryDataInfoData: Data(repeating: 128, count: width * height),
      kCGImageAuxiliaryDataInfoDataDescription: [
        kCGImagePropertyWidth: width, kCGImagePropertyHeight: height,
        kCGImagePropertyBytesPerRow: width,
        kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8,
      ] as [CFString: Any],
      kCGImageAuxiliaryDataInfoMetadata: metadata,
    ]
  }
}
