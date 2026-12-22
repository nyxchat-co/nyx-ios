import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxData

/// `QrCodeGenerator`: a code a scanner reads back as its content, laid out as nyx-android's ZXing
/// render lays it out, and failing where ZXing fails. Android's `QrCodeGeneratorTest` pins the same
/// level and quiet zone.
@Suite
struct QrCodeGeneratorTests {
  /// The QR code's JSON as `InviteRepositoryImpl.generateInviteLink` writes it, with a name in
  /// Serbian Latin and Cyrillic and an emoji, so the content is UTF-8 beyond ASCII.
  private static let invitePayload =
    #"{"did":"did:peer:2.Ez6LSbysY2xFMRpGMhb7tFTLMpeuPRaqaWM8ecxnYuo1Ubg2M","#
    + #""nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Đorđe Ђорђе 🙂"}"#

  private let generator = QrCodeGenerator()

  @Test(
    "renders a code a scanner reads back as its content",
    arguments: [invitePayload, "hello", String(repeating: "N", count: 64)])
  func rendersAReadableCode(content: String) throws {
    let image = try generator.generateQrCode(content: content)

    #expect(try decoded(image) == [content])
  }

  @Test("renders through the domain's renderer port as it does directly")
  func rendersThroughTheRendererPort() throws {
    let renderer: any QrCodeRenderer = generator

    let image = try renderer.render(content: Self.invitePayload, sizePixels: 400)

    #expect(image.width == image.height)
    #expect(image.width <= 400)
    #expect(try decoded(image) == [Self.invitePayload])
  }

  @Test("renders the largest whole pixels per module that fit the side asked for, 1600 unless told")
  func rendersTheSideAskedFor() throws {
    let image = try generator.generateQrCode(content: "hello")

    // Version 1 is 21 modules, 29 with the quiet zone: 55 pixels each is 1595
    #expect(QrCodeGenerator.defaultSizePixels == 1_600)
    #expect(image.width == 29 * 55)
    #expect(image.height == 29 * 55)
  }

  @Test("lays the modules out as Android does: whole pixels each, with a four-module margin")
  func laysTheModulesOutAsAndroidDoes() throws {
    // "hello" at level L is a version 1 code: 21 modules, 29 with the quiet zone. In 1600 pixels
    // each module is 1600 / 29 = 55 pixels, and the code starts 4 * 55 = 220 in.
    let pixels = try Pixels(try generator.generateQrCode(content: "hello", sizePixels: 1_600))
    let module = 55
    let start = 220

    // The finder pattern's top row: seven dark modules from the corner, then its light separator
    #expect(!pixels.isDark(start - 1, start))
    #expect(!pixels.isDark(start, start - 1))
    #expect(pixels.isDark(start, start))
    #expect(pixels.isDark(start + 7 * module - 1, start))
    #expect(!pixels.isDark(start + 7 * module, start))
    // and its light ring one module in, a whole module wide
    #expect(pixels.isDark(start + module - 1, start + module))
    #expect(!pixels.isDark(start + module, start + module))
    #expect(!pixels.isDark(start + 2 * module - 1, start + module))
    #expect(pixels.isDark(start + 2 * module, start + 2 * module))
    // The right-hand finder ends four modules short of the edge too
    let end = start + 21 * module
    #expect(pixels.isDark(end - 1, start))
    #expect(!pixels.isDark(end, start))
  }

  @Test("grows the image to the code's own width when the size asked for is smaller")
  func growsToTheCodesWidth() throws {
    // One pixel a module: the code and its quiet zone
    let pixels = try Pixels(try generator.generateQrCode(content: "hello", sizePixels: 0))

    #expect(pixels.width == 29)
    #expect(pixels.height == 29)
    #expect(!pixels.isDark(0, 0))
    #expect(pixels.isDark(4, 4))
    #expect(pixels.isDark(10, 4))
    #expect(!pixels.isDark(11, 4))
  }

  @Test("pins error correction level L and a four-module quiet zone")
  func pinsLevelAndQuietZone() throws {
    let image = try generator.generateQrCode(content: Self.invitePayload, sizePixels: 800)
    let detector = try #require(
      CIDetector(
        ofType: CIDetectorTypeQRCode, context: nil,
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
    let feature = try #require(
      detector.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)
    let descriptor = try #require(feature.symbolDescriptor)
    #expect(descriptor.errorCorrectionLevel == .levelL)

    let pixels = try Pixels(image)
    let module = image.width / (descriptor.symbolVersion * 4 + 17 + 8)
    let margin = 4 * module
    #expect(!pixels.isDark(margin - 1, margin))
    #expect(pixels.isDark(margin, margin))
    #expect((0..<margin).allSatisfy { !pixels.isDark($0, margin) && !pixels.isDark(margin, $0) })
  }

  @Test("draws opaque black modules on opaque white, with nothing in between")
  func drawsBlackOnWhite() throws {
    let pixels = try Pixels(
      try generator.generateQrCode(content: Self.invitePayload, sizePixels: 300))

    let colours = Set(
      stride(from: 0, to: pixels.bytes.count, by: 4).map { offset in
        Array(pixels.bytes[offset..<(offset + 4)])
      })
    #expect(colours == [[0, 0, 0, 0xFF], [0xFF, 0xFF, 0xFF, 0xFF]])
  }

  @Test("fails on empty content, as ZXing does")
  func failsOnEmptyContent() {
    #expect(throws: KotlinException("Failed to generate QR code: Found empty contents")) {
      try generator.generateQrCode(content: "")
    }
  }

  @Test("fails on a negative size, as ZXing does")
  func failsOnANegativeSize() {
    #expect(
      throws: KotlinException(
        "Failed to generate QR code: Requested dimensions are too small: -1x-1")
    ) {
      try generator.generateQrCode(content: "hello", sizePixels: -1)
    }
  }

  /// Contents at the last length ZXing 3.5.4 encodes at level L with Android's hints and the first
  /// it refuses with `Data too big`, counted from the version 40 capacity: bytes behind the UTF-8
  /// ECI designator (2952, where 2953 fit without the hint), two- and four-byte characters, digits, the
  /// alphanumeric set, and a lowercase letter before digits, which ZXing writes as bytes but Core
  /// Image would fit as two segments. Core Image draws one-mode content that fills ZXing's limit
  /// as a version 40 code too; the mixed contents it splits into segments, a smaller version.
  private static let capacityBoundaries:
    [(name: String, fits: String, tooBig: String, version40: Bool)] = [
      ("bytes", String(repeating: "a", count: 2_952), String(repeating: "a", count: 2_953), true),
      (
        "two-byte", String(repeating: "\u{E9}", count: 1_476),
        String(repeating: "\u{E9}", count: 1_477), true
      ),
      ("four-byte", String(repeating: "🙂", count: 738), String(repeating: "🙂", count: 739), true),
      ("digits", String(repeating: "1", count: 7_089), String(repeating: "1", count: 7_090), true),
      (
        "alphanumeric", String(repeating: "A", count: 4_296), String(repeating: "A", count: 4_297),
        true
      ),
      (
        "alphanumeric and digits", "A" + String(repeating: "1", count: 4_295),
        "A" + String(repeating: "1", count: 4_296), false
      ),
      (
        "a letter and digits", "a" + String(repeating: "1", count: 2_951),
        "a" + String(repeating: "1", count: 2_952), false
      ),
    ]

  @Test(
    "fits content up to ZXing's limit at level L and fails one character over it, as ZXing does",
    arguments: capacityBoundaries.indices)
  func failsOnContentTooLong(index: Int) throws {
    let boundary = Self.capacityBoundaries[index]

    let fits = try generator.generateQrCode(content: boundary.fits, sizePixels: 0)
    if boundary.version40 {
      #expect(fits.width == 177 + 8, "\(boundary.name)")
    }
    #expect(
      throws: KotlinException("Failed to generate QR code: Data too big"), "\(boundary.name)"
    ) {
      try generator.generateQrCode(content: boundary.tooBig)
    }
  }

  @Test("refuses content Core Image alone would still draw")
  func refusesWhatOnlyCoreImageFits() throws {
    // Precondition: without ZXing's limit the content over it would render
    let filter = CIFilter.qrCodeGenerator()
    filter.correctionLevel = "L"
    for content in [
      String(repeating: "a", count: 2_953), "a" + String(repeating: "1", count: 2_952),
    ] {
      filter.message = Data(content.utf8)
      #expect(filter.outputImage != nil)
      #expect(throws: KotlinException("Failed to generate QR code: Data too big")) {
        try generator.generateQrCode(content: content)
      }
    }
  }

  @Test("writes byte content without an ECI designator, where ZXing writes one for UTF-8")
  func writesNoEciDesignator() throws {
    let image = try generator.generateQrCode(content: Self.invitePayload, sizePixels: 800)

    let detector = try #require(
      CIDetector(
        ofType: CIDetectorTypeQRCode, context: nil,
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
    let feature = try #require(
      detector.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)
    let payload = try #require(feature.symbolDescriptor?.errorCorrectedPayload)
    // The first segment's mode indicator: 0100 is bytes, 0111 would be an ECI designator
    #expect(payload.first.map { $0 >> 4 } == 0b0100)
    #expect(feature.messageString == Self.invitePayload)
  }

  /// The modules ZXing 3.5.4 writes for `Đorđe 🙂` with Android's hints: a version 2 code whose
  /// byte segment follows a UTF-8 ECI designator.
  private static let zxingEciCode = [
    "#######.#....####.#######",
    "#.....#.###...##..#.....#",
    "#.###.#.##.#.##.#.#.###.#",
    "#.###.#..#..#.#...#.###.#",
    "#.###.#...#..##.#.#.###.#",
    "#.....#.#.#.#...#.#.....#",
    "#######.#.#.#.#.#.#######",
    "........###.#..#.........",
    "..###.#.#.....#.####..###",
    "##......##...####.#..##.#",
    "..###.#...#.###.##..#..##",
    "..#.##..#.###..###...#..#",
    "...##.#...#.#.#...##.#.#.",
    "#.#.##.....#..##..##....#",
    "#.#...##.###.#.#....####.",
    "#.##.#..#......#.###..#.#",
    "#..#..#..##..#.######.#.#",
    "........####.#.##...#...#",
    "#######...###.#.#.#.#.###",
    "#.....#....#.####...##...",
    "#.###.#.#..#.##########..",
    "#.###.#.#...##.#.#.#..###",
    "#.###.#.#.#.##.###...#..#",
    "#.....#..##.#.#....#...#.",
    "#######...###.#####.##.##",
  ]

  @Test("reads ZXing's code with its ECI designator back as the same text")
  func readsZxingsEciCode() throws {
    let image = try Self.image(of: Self.zxingEciCode)

    let detector = try #require(
      CIDetector(
        ofType: CIDetectorTypeQRCode, context: nil,
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
    let feature = try #require(
      detector.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)
    let payload = try #require(feature.symbolDescriptor?.errorCorrectedPayload)
    // Precondition: the code starts with an ECI designator, 0111, for UTF-8 (26)
    #expect(Array(payload.prefix(2)) == [0b0111_0001, 0b1010_0100])
    #expect(feature.messageString == "\u{110}or\u{111}e 🙂")
  }

  @Test("fails on an image too large for the 32-bit pixel count Android's bitmap has")
  func failsOnAnImageTooLarge() {
    #expect(
      throws: KotlinException(
        "Failed to generate QR code: Requested dimensions are too large: 29986x29986")
    ) {
      try generator.generateQrCode(content: "hello", sizePixels: 30_000)
    }
  }

  // MARK: - Helpers

  /// `modules` (`#` dark) drawn ten pixels a module inside a four-module white quiet zone.
  private static func image(of modules: [String]) throws -> CGImage {
    let scale = 10
    let quiet = 4
    let side = (modules.count + quiet * 2) * scale
    var luminance = [UInt8](repeating: 0xFF, count: side * side)
    for (y, row) in modules.enumerated() {
      for (x, module) in row.enumerated() where module == "#" {
        for py in 0..<scale {
          let start = ((y + quiet) * scale + py) * side + (x + quiet) * scale
          luminance.replaceSubrange(start..<(start + scale), with: repeatElement(0, count: scale))
        }
      }
    }
    let provider = try #require(CGDataProvider(data: Data(luminance) as CFData))
    return try #require(
      CGImage(
        width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
  }

  /// What Core Image's QR detector reads off `image`.
  private func decoded(_ image: CGImage) throws -> [String] {
    let detector = try #require(
      CIDetector(
        ofType: CIDetectorTypeQRCode, context: nil,
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
    return detector.features(in: CIImage(cgImage: image)).compactMap {
      ($0 as? CIQRCodeFeature)?.messageString
    }
  }
}

/// An image's pixels as sRGB RGBA bytes, top row first.
private struct Pixels {
  let width: Int
  let height: Int
  let bytes: [UInt8]

  init(_ image: CGImage) throws {
    let width = image.width
    let height = image.height
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.interpolationQuality = .none
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    try #require(drawn)
    self.width = width
    self.height = height
    self.bytes = bytes
  }

  /// Whether the pixel `x` from the left and `y` from the top is dark.
  func isDark(_ x: Int, _ y: Int) -> Bool {
    bytes[(y * width + x) * 4] < 0x80
  }
}
