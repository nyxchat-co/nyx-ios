import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxDomain
import NyxProtocol

/// A decoded image, or why there is none: nyx-android's `DecodeResult`, which is also what the
/// engine produces here (Android's `DecodeOutcome`), since no reply crosses a process.
enum DecodeResult: Equatable, Sendable {
  /// 8-bit RGBA in sRGB, premultiplied, of the request's output size.
  case decoded(CGImage)
  case failed(DecodeFailure)
}

/// The decode itself, nyx-android's `ImageDecodeEngine` (`data/attachments/decode/`), which Android
/// runs in the isolated process and iOS in its own (`docs/protocols/attachments.md`, "On the
/// device"; docs/parity.md, Image decoder isolation). Nothing here is decoded before the caps have
/// passed:
///
/// 1. the request: a target inside the caps, and a thumbnail only as JPEG;
/// 2. the input, read up to the kind's byte cap and refused one byte past it;
/// 3. the first bytes, which must be the format the request names: JPEG or PNG, or WebP for a
///    link preview's picture;
/// 4. the header, read by this code before ImageIO sees a byte: the JPEG's frame header
///    (`JpegFrame`), the PNG's IHDR or the WebP's first chunk, whose dimensions must be within the kind's side cap and
///    50 MP;
/// 5. ImageIO's own reading of the same header, without a pixel: its type is that same format, it
///    holds one image only (an APNG or an MPO counts as animated; a WebP is read for its first
///    frame whatever follows), and its dimensions are the ones
///    step 4 read.
///
/// Only then does it decode, straight to the request's output size through
/// `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceThumbnailMaxPixelSize`, from the image
/// itself (never a thumbnail embedded in it), without the image's orientation and with no cache,
/// and draws the result into 8-bit sRGB RGBA of exactly that size. The image that comes back is
/// those pixels alone: no metadata, colour profile or embedded thumbnail of the source goes with
/// it. The format checks keep HEIF and GIF away from ImageIO, and WebP unless the request is for a
/// link preview's picture.
struct ImageDecodeEngine: Sendable {
  /// The decode of an `imageSource` whose header passed, to `size`; nil when it does not decode.
  /// `thumbnail(_:_:)` outside tests.
  let rasterize: @Sendable (CGImageSource, PixelSize) -> CGImage?

  init(rasterize: @escaping @Sendable (CGImageSource, PixelSize) -> CGImage? = Self.thumbnail) {
    self.rasterize = rasterize
  }

  /// Decodes `source` for `request`, reading it on the caller's thread.
  ///
  /// - Throws: what opening or reading `source` throws.
  func decode(_ request: DecodeRequest, _ source: ImageSource) throws -> DecodeResult {
    if let problem = request.problem() { return .failed(problem) }
    let input = try source.open()
    guard let bytes = try Self.readCapped(input, cap: request.kind.maxInputBytes) else {
      return .failed(.refusedSize)
    }
    if MediaSniffer.sniff([UInt8](bytes.prefix(MediaSniffer.headSize)))
      != request.format.sniffedType
    {
      return .failed(.refusedFormat)
    }
    guard let header = Self.header(bytes, request.format) else { return .failed(.undecodable) }
    if let problem = Self.headerProblem(
      request, width: header.width, height: header.height, mediaType: request.format.mediaType,
      animated: false)
    {
      return .failed(problem)
    }

    let options =
      [
        kCGImageSourceShouldCache: false,
        kCGImageSourceTypeIdentifierHint: request.format.typeIdentifier,
      ] as CFDictionary
    guard let imageSource = CGImageSourceCreateWithData(bytes as CFData, options),
      CGImageSourceGetStatusAtIndex(imageSource, 0) == .statusComplete,
      let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, options)
        as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return .failed(.undecodable) }
    let mediaType = ImageFormat.allCases.first {
      $0.typeIdentifier == CGImageSourceGetType(imageSource) as String?
    }?.mediaType
    if let problem = Self.headerProblem(
      request, width: width, height: height, mediaType: mediaType,
      // A WebP is read for its first frame only, whatever follows it
      animated: request.format != .webp && CGImageSourceGetCount(imageSource) > 1)
    {
      return .failed(problem)
    }
    if width != header.width || height != header.height { return .failed(.undecodable) }

    let size = request.outputSize(width: width, height: height)
    guard let image = rasterize(imageSource, size) else { return .failed(.undecodable) }
    // Anything but the size the request allows is not the image this code drew.
    if !(1...request.maxWidth).contains(image.width)
      || !(1...request.maxHeight).contains(image.height)
    {
      return .failed(.undecodable)
    }
    return .decoded(image)
  }

  /// The canvas of the WebP in `bytes`, from its first chunk (`VP8 `, `VP8L` or `VP8X`), or nil
  /// when there is none to read.
  static func webpSize(_ bytes: [UInt8]) -> PixelSize? {
    guard bytes.count >= 30 else { return nil }
    func le(_ offset: Int, _ length: Int) -> Int {
      (0..<length).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
    }
    switch String(decoding: bytes[12..<16], as: UTF8.self) {
    case "VP8 ":
      guard bytes[23..<26].elementsEqual([0x9D, 0x01, 0x2A]) else { return nil }
      return PixelSize(width: le(26, 2) & 0x3FFF, height: le(28, 2) & 0x3FFF)
    case "VP8L":
      guard bytes[20] == 0x2F else { return nil }
      let bits = le(21, 4)
      return PixelSize(width: (bits & 0x3FFF) + 1, height: ((bits >> 14) & 0x3FFF) + 1)
    case "VP8X":
      return PixelSize(width: le(24, 3) + 1, height: le(27, 3) + 1)
    default:
      return nil
    }
  }

  /// The JPEG's frame header or the PNG's IHDR in `bytes`, or nil when there is none to read.
  static func header(_ bytes: Data, _ format: ImageFormat) -> PixelSize? {
    switch format {
    case .jpeg:
      return MediaSniffer.jpegFrame([UInt8](bytes)).map {
        PixelSize(width: $0.width, height: $0.height)
      }
    case .png:
      // The signature, then the first chunk: its length, "IHDR", the width and the height.
      let start = bytes.startIndex
      guard bytes.count >= 24, bytes[start + 12..<start + 16].elementsEqual(Array("IHDR".utf8))
      else { return nil }
      func uint32(_ offset: Int) -> Int {
        bytes[start + offset..<start + offset + 4].reduce(0) { $0 << 8 | Int($1) }
      }
      return PixelSize(width: uint32(16), height: uint32(20))
    case .webp:
      return webpSize([UInt8](bytes))
    }
  }

  /// Why a header of `width` × `height` with `mediaType` may not be decoded for `request`, or nil
  /// when it may.
  static func headerProblem(
    _ request: DecodeRequest, width: Int, height: Int, mediaType: String?, animated: Bool
  ) -> DecodeFailure? {
    if width <= 0 || height <= 0 { return .undecodable }
    if mediaType != request.format.mediaType || animated { return .refusedFormat }
    if width > request.kind.maxSide || height > request.kind.maxSide { return .refusedDimensions }
    if Int64(width) * Int64(height) > DecodeLimits.maxPixels { return .refusedDimensions }
    return nil
  }

  /// Everything `input` holds, or nil when it holds more than `cap` bytes; reads at most one byte
  /// past it.
  static func readCapped(_ input: some BlobByteSource, cap: Int) throws -> Data? {
    var collected = Data()
    collected.reserveCapacity(min(cap, readBuffer))
    var buffer = [UInt8](repeating: 0, count: readBuffer)
    var total = 0
    while true {
      let wanted = min(buffer.count, cap + 1 - total)
      let count = try buffer.withUnsafeMutableBytes { buffer in
        try input.read(into: UnsafeMutableRawBufferPointer(rebasing: buffer[..<wanted]))
      }
      if count <= 0 { return collected }
      total += count
      if total > cap { return nil }
      collected.append(contentsOf: buffer[..<count])
    }
  }

  /// `imageSource`'s first image, decoded to fit `size` and drawn into 8-bit sRGB RGBA of exactly
  /// that size.
  static func thumbnail(_ imageSource: CGImageSource, _ size: PixelSize) -> CGImage? {
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height),
        kCGImageSourceCreateThumbnailWithTransform: false,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceShouldCache: false,
      ] as CFDictionary
    guard let decoded = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options),
      let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
        bytesPerRow: size.width * DecodeLimits.bytesPerPixel, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.draw(decoded, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
    return context.makeImage()
  }

  private static let readBuffer = 64 * 1024
}
