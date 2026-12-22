import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxDomain
import NyxFoundation

/// How a re-encoded photo is sized (`docs/protocols/attachments.md`, "On the device"), chosen from
/// the conversation it goes into (`forConversation(_:)`).
public enum ImageGeometry: Sendable, Equatable {
  /// Direct and group conversations: the long edge brought down to at most 2 560 px, the aspect
  /// kept.
  case chat

  /// Whistle threads: scaled, up or down, to a long edge of exactly 2 048 px, then the short edge
  /// centre-cropped down to a multiple of 64 px, so neither a screen's resolution nor a sensor's
  /// aspect ratio survives into the output or the descriptor's `width` and `height`.
  case whistle

  /// The geometry of a conversation of `type`; a type that is not known gets the whistle's, the
  /// stricter one.
  public static func forConversation(_ type: ConversationType?) -> ImageGeometry {
    switch type {
    case .direct, .group, .noteToSelf: .chat
    case .whistle, nil: .whistle
    }
  }
}

/// Why a picked image was not re-encoded: nyx-android's `ReencodeRefusal`. Neither kind of item is
/// ever sent with the source's own bytes.
public enum ReencodeRefusal: Sendable, Equatable, CaseIterable {
  /// Not a still-image format by its bytes (JPEG, PNG, GIF, WebP, HEIF or AVIF), or one ImageIO
  /// reads as another: it is not a photo.
  case notAnImage

  /// An animated GIF, WebP or PNG, what ImageIO reads as more than one frame of one, or an HEIF or
  /// AVIF sequence: the attachments protocol sends it as a file, which the caller decides before
  /// the item exists.
  case animated

  /// More than `ImageReencoder.maxSourceBytes` to read into memory.
  case sourceTooLarge

  /// The header names more than `ImageReencoder.maxSourcePixels`; nothing was allocated for its
  /// pixels.
  case tooManyPixels

  /// ImageIO could not read it, or the memory for it could not be allocated.
  case undecodable

  /// At the whistle geometry's long edge of 2 048 px the short edge would come to less than 64 px
  /// (an aspect beyond 32:1), which no crop down to a multiple of 64 can keep.
  case tooNarrow

  /// The output came to more than `ImageReencoder.maxOutputBytes`.
  case outputTooLarge

  /// The encoder failed, or the memory for its output could not be allocated.
  case encodeFailed
}

/// What re-encoding one picked image came to.
///
/// Not `Sendable`: a `Reencoded` owns the output's bytes, which its caller encrypts and closes.
public enum ReencodeOutcome: Equatable {
  case reencoded(Reencoded)

  /// Nothing was kept: what was read or written of it is zeroed.
  case refused(ReencodeRefusal)

  /// `encoded` holds the picture as `mediaType`, `width` × `height`. `bitmap` is what was written,
  /// kept for the thumbnail; it carries no gain map, and can be let go of as soon as the thumbnail
  /// is made. `close()` lets go of it and zeroes `encoded`.
  public final class Reencoded {
    public let mediaType: String
    public let width: Int
    public let height: Int
    /// The picture, until `close()`; nil from then on, as a recycled `Bitmap` is on Android.
    public private(set) var bitmap: CGImage?
    public let encoded: SecretBytes

    init(mediaType: String, width: Int, height: Int, bitmap: CGImage, encoded: SecretBytes) {
      self.mediaType = mediaType
      self.width = width
      self.height = height
      self.bitmap = bitmap
      self.encoded = encoded
    }

    /// Lets go of `bitmap` and zeroes `encoded`, which keeps its size.
    public func close() {
      bitmap = nil
      encoded.wipe()
    }
  }

  /// The refusal, or nil for a re-encoded picture.
  public var refusal: ReencodeRefusal? {
    if case .refused(let reason) = self { return reason }
    return nil
  }

  /// A re-encoded picture equals only itself.
  public static func == (lhs: ReencodeOutcome, rhs: ReencodeOutcome) -> Bool {
    switch (lhs, rhs) {
    case (.reencoded(let left), .reencoded(let right)): left === right
    case (.refused(let left), .refused(let right)): left == right
    default: false
    }
  }
}

/// Re-encodes a photo the user picked from their own device (`docs/protocols/attachments.md`, "On
/// the device", image row), so that none of the original's metadata leaves it: EXIF with GPS, XMP,
/// MakerNotes, comments and the embedded EXIF thumbnail all stay behind, because only decoded
/// pixels are written again. Every still format ImageIO decodes is re-encoded. nyx-android's
/// `data/attachments/media/ImageReencoder.kt`, step for step, on ImageIO where Android has
/// `ImageDecoder` and `Bitmap.compress`:
///
/// 1. The first `MediaSniffer.headSize` bytes are sniffed: anything but a JPEG, PNG, GIF, WebP,
///    HEIF or AVIF is `ReencodeRefusal.notAnImage` at once, and nothing more of it is read.
/// 2. The source is read into memory, at most `maxSourceBytes`. It is the user's own file and is
///    decoded in this process; the memory is zeroed once decoded.
///    An animated GIF, WebP or PNG is `ReencodeRefusal.animated` before ImageIO sees it
///    (`AnimatedImages`).
/// 3. The header is read before any pixel memory exists (`CGImageSourceCopyPropertiesAtIndex`):
///    the type ImageIO reads it as must be the one its bytes sniffed as, an HEIF or AVIF sequence
///    and more than one frame of any other format are `ReencodeRefusal.animated`, and more than
///    `maxSourcePixels` is refused there. Of an HEIF or AVIF collection that is no sequence (a
///    spatial photo's stereo pair) the primary image is read and decoded, as Android's decoder
///    does; of any other source, the first. ImageIO answers no size at all for a header past its
///    own limits (a JPEG of more than 100 MP, a PNG whose data is far too short for its size); the
///    cap then reads the size the bytes themselves name (`storedSize(_:_:)`), so such a header is
///    refused for its pixels as on Android, not as undecodable.
/// 4. The decode brings the picture to its `ImageGeometry`, with the orientation applied and the
///    colours in sRGB: `ImageGeometry.chat` brings the long edge to at most `maxLongEdge`, or to
///    the `MediaQuality.hd` level's longer one (`MediaEncodings.photo(_:)`);
///    `ImageGeometry.whistle` scales it, up or down, to exactly `whistleLongEdge` and centre-crops
///    the short edge down to a multiple of `whistleShortEdgeStep` (`boxOf(_:_:_:)`). ImageIO
///    decodes it oriented and at about the size it is scaled to
///    (`CGImageSourceCreateThumbnailAtIndex` from the full image, never its embedded thumbnail),
///    and one draw into an 8-bit sRGB bitmap brings it to the exact size and crop.
/// 5. The decode is standard dynamic range, so no gain map of an HDR photo reaches the output.
/// 6. The bitmap is written into memory by ImageIO: PNG when the source has alpha, JPEG at quality
///    `jpegQuality` (the `MediaQuality.hd` level's higher one) otherwise, without the metadata
///    ImageIO writes on its own (`EncoderMetadataDroppingSink`). More than `maxOutputBytes` is
///    refused. The output never touches the disk (`CappedImageOutput`); what is refused is zeroed.
///
/// A decode or encode failure, a failed allocation included, is a refusal, never a crash. What the
/// source throws (the session check, a provider failure) reaches the caller. The caller checks the
/// output with `ContainerMetadataGuard` and closes the outcome once it is encrypted. Nothing here
/// logs.
///
/// `encoder` is ImageIO's outside tests.
public struct ImageReencoder: Sendable {
  /// The long edge of every re-encoded photo in a direct or group conversation, at most.
  public static let maxLongEdge = 2_560

  /// The long edge of every re-encoded photo in a whistle thread, exactly.
  public static let whistleLongEdge = 2_048

  /// A whistle photo's short edge is a multiple of this, at least once.
  public static let whistleShortEdgeStep = 64

  /// The most pixels a source's header may name: 100 MP.
  public static let maxSourcePixels: Int64 = 100_000_000

  /// The most a source may hold in memory while it is decoded.
  public static let maxSourceBytes = 64 * 1_024 * 1_024

  /// The most a re-encoded photo may come to: 10 MiB.
  public static let maxOutputBytes = 10 * 1_024 * 1_024

  /// The JPEG quality of a `MediaQuality.standard` photo.
  public static let jpegQuality = 82

  /// PNG is lossless: the quality is ignored.
  private static let pngQuality = 100

  private static let initialBufferBytes = 1_024 * 1_024
  private static let readChunkBytes = 64 * 1_024

  /// The still-image formats a picked photo may be, by its bytes; ImageIO reads each of them.
  private static let stillFormats: Set<SniffedType> = [.jpeg, .png, .gif, .webp, .heif, .avif]

  /// HEIF and AVIF, stills and sequences: one container, whose brands writers order either way.
  private static let heifTypes: Set<String> = [
    "public.heic", "public.heif", "public.heics", "public.avif", "public.avis",
  ]

  /// The HEIF and AVIF sequences, by the type ImageIO reads them as.
  private static let sequenceTypes: Set<String> = ["public.heics", "public.avis"]

  private let encoder: BitmapEncoder
  private let maxSourceBytes: Int
  private let maxOutputBytes: Int

  public init() {
    self.init(
      encoder: .platform, maxSourceBytes: Self.maxSourceBytes, maxOutputBytes: Self.maxOutputBytes)
  }

  init(encoder: BitmapEncoder, maxSourceBytes: Int, maxOutputBytes: Int) {
    self.encoder = encoder
    self.maxSourceBytes = maxSourceBytes
    self.maxOutputBytes = maxOutputBytes
  }

  /// Re-encodes `source`, whose provider says it is `sizeHint` bytes long (or nothing), to
  /// `geometry`, at `quality`: the level changes the long edge and the JPEG quality of
  /// `ImageGeometry.chat` only, `ImageGeometry.whistle` takes the same whatever it is. Reads
  /// `source` to its end unless it is refused first; the caller closes it.
  ///
  /// - Throws: what `source` throws; what was read of it is zeroed first.
  public func reencode(
    _ source: any BlobByteSource,
    sizeHint: Int64?,
    geometry: ImageGeometry = .chat,
    quality: MediaQuality = .standard
  ) throws -> ReencodeOutcome {
    let encoding = MediaEncodings.photo(geometry == .whistle ? .standard : quality)
    let read: SourceBytes
    switch try readSource(source, sizeHint) {
    case .refused(let reason): return .refused(reason)
    case .bytes(let bytes): read = bytes
    }

    let decoded: DecodeResult
    do {
      defer { read.buffer.zero() }
      let animated = read.buffer.withUnsafeBytes {
        AnimatedImages.isAnimated($0, length: $0.count, format: read.format)
      }
      if animated { return .refused(.animated) }
      decoded = decode(read, geometry, encoding)
    }
    switch decoded {
    case .refused(let reason):
      return .refused(reason)
    case .decoded(let bitmap, let hasAlpha):
      switch write(bitmap, png: hasAlpha, encoding) {
      case .refused(let reason):
        return .refused(reason)
      case .written(let mediaType, let encoded):
        return .reencoded(
          ReencodeOutcome.Reencoded(
            mediaType: mediaType, width: bitmap.width, height: bitmap.height, bitmap: bitmap,
            encoded: encoded))
      }
    }
  }

  // MARK: - Reading

  private struct SourceBytes {
    let buffer: ZeroingBuffer
    let format: SniffedType
  }

  private enum SourceRead {
    case bytes(SourceBytes)
    case refused(ReencodeRefusal)
  }

  /// The whole of `source` when it is a still-image format of at most `maxSourceBytes`. Of
  /// anything else only the head is read; of a source the provider says is too long, nothing past
  /// the head.
  private func readSource(_ source: any BlobByteSource, _ sizeHint: Int64?) throws -> SourceRead {
    var head = [UInt8](repeating: 0, count: MediaSniffer.headSize)
    defer { head.zeroAll() }
    let headLength = try Self.readUpTo(source, &head)
    let format = MediaSniffer.sniff(head, length: headLength)
    guard Self.stillFormats.contains(format) else { return .refused(.notAnImage) }
    if headLength > maxSourceBytes || (sizeHint.map { $0 > Int64(maxSourceBytes) } ?? false) {
      return .refused(.sourceTooLarge)
    }

    // Kotlin's coerceIn(headLength, maxSourceBytes)
    let initial = Int(
      min(
        max(sizeHint ?? Int64(Self.initialBufferBytes), Int64(headLength)),
        Int64(maxSourceBytes)))
    guard let buffer = ZeroingBuffer(capacity: max(initial, 1)) else {
      return .refused(.undecodable)
    }
    head.withUnsafeBytes { buffer.append(UnsafeRawBufferPointer(rebasing: $0[0..<headLength])) }
    do {
      while true {
        if buffer.free == 0 {
          // Full: one more byte tells the end from a longer source
          var next: UInt8 = 0
          defer { withUnsafeMutableBytes(of: &next) { zeroBytes($0) } }
          let count = try withUnsafeMutableBytes(of: &next) { try source.read(into: $0) }
          if count == 0 { break }
          if buffer.count >= maxSourceBytes {
            buffer.zero()
            return .refused(.sourceTooLarge)
          }
          let grown = min(max(buffer.capacity * 2, Self.initialBufferBytes), maxSourceBytes)
          guard buffer.grow(to: grown) else {
            buffer.zero()
            return .refused(.undecodable)
          }
          withUnsafeBytes(of: &next) { buffer.append($0) }
          continue
        }
        if try buffer.read(from: source, limit: Self.readChunkBytes) == 0 { break }
      }
    } catch {
      buffer.zero()
      throw error
    }
    return .bytes(SourceBytes(buffer: buffer, format: format))
  }

  /// Fills `target` from `source` as far as it goes; how many bytes it read.
  private static func readUpTo(_ source: any BlobByteSource, _ target: inout [UInt8]) throws
    -> Int
  {
    var filled = 0
    while filled < target.count {
      let count = try target.withUnsafeMutableBytes {
        try source.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[filled...]))
      }
      if count == 0 { break }
      filled += count
    }
    return filled
  }

  // MARK: - Decoding

  private enum DecodeResult {
    case decoded(CGImage, hasAlpha: Bool)
    case refused(ReencodeRefusal)
  }

  /// `read` decoded by ImageIO and drawn to its box under `geometry`, in sRGB.
  private func decode(
    _ read: SourceBytes, _ geometry: ImageGeometry, _ encoding: MediaEncodings.Photo
  ) -> DecodeResult {
    let options: [CFString: Any] = [
      kCGImageSourceShouldCache: false,
      kCGImageSourceTypeIdentifierHint: Self.typeHint(read.format),
    ]
    guard
      let source = CGImageSourceCreateWithData(
        read.buffer.sharedData() as CFData, options as CFDictionary)
    else { return .refused(.undecodable) }

    // The header, as stored, and the size as shown
    var header = ImageHeader(source)
    if header.width <= 0 || header.height <= 0,
      let size = read.buffer.withUnsafeBytes({ Self.storedSize($0, read.format) })
    {
      // ImageIO answers no size for a header past its own limits: the cap reads the bytes' own
      header.width = size.width
      header.height = size.height
    }
    if let refusal = Self.refusalOf(header, format: read.format) { return .refused(refusal) }
    let transposed = header.orientation >= 5
    let shownWidth = transposed ? header.height : header.width
    let shownHeight = transposed ? header.width : header.height
    guard let box = Self.boxOf(shownWidth, shownHeight, geometry, encoding.maxLongEdge) else {
      return .refused(.tooNarrow)
    }

    // Oriented, at about the size it is scaled to, never larger than it is
    let scaledLongEdge = max(box.scaledWidth, box.scaledHeight)
    let thumbnailOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: min(scaledLongEdge, max(shownWidth, shownHeight)),
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard
      let picture = CGImageSourceCreateThumbnailAtIndex(
        source, header.index, thumbnailOptions as CFDictionary)
    else { return .refused(.undecodable) }
    guard let bitmap = Self.draw(picture, into: box, hasAlpha: header.hasAlpha) else {
      return .refused(.undecodable)
    }
    return .decoded(bitmap, hasAlpha: header.hasAlpha)
  }

  /// What ImageIO reads from a source's primary image, and of the source, before it decodes a
  /// pixel.
  private struct ImageHeader {
    /// The size as stored, before the orientation; 0 when the header could not be read.
    var width = 0
    var height = 0
    /// The EXIF orientation, 1 to 8: 5 to 8 swap the width and the height.
    var orientation = 1
    var hasAlpha = false
    /// The uniform type identifier of the format ImageIO reads it as.
    var typeIdentifier: String?
    /// How many images ImageIO finds in the source.
    var imageCount = 0
    /// The image read and decoded: the primary one of an HEIF or AVIF collection, the first of any
    /// other source.
    var index = 0
    /// Whether ImageIO reads the source as an HEIF or AVIF sequence: by its type, or by the HEICS
    /// or AVIS properties (frame delays, loop count) it reads for the whole source.
    var isSequence = false

    init(_ source: CGImageSource) {
      typeIdentifier = CGImageSourceGetType(source) as String?
      imageCount = CGImageSourceGetCount(source)
      index = CGImageSourceGetPrimaryImageIndex(source)
      let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
      isSequence =
        typeIdentifier.map { ImageReencoder.sequenceTypes.contains($0) } ?? false
        || container?[kCGImagePropertyHEICSDictionary] != nil
        || container?[kCGImagePropertyAVISDictionary] != nil
      guard index < imageCount,
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
          as? [CFString: Any]
      else { return }
      width = (properties[kCGImagePropertyPixelWidth] as? Int) ?? 0
      height = (properties[kCGImagePropertyPixelHeight] as? Int) ?? 0
      if let value = properties[kCGImagePropertyOrientation] as? Int, (1...8).contains(value) {
        orientation = value
      }
      hasAlpha = (properties[kCGImagePropertyHasAlpha] as? Bool) ?? false
    }
  }

  /// `picture` scaled to the box's scaled size and cropped to its size, centred, in an 8-bit sRGB
  /// bitmap with alpha when the source has it; nil when the memory for it cannot be had.
  private static func draw(_ picture: CGImage, into box: OutputBox, hasAlpha: Bool) -> CGImage? {
    guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: box.width, height: box.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: hasAlpha
          ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    // Core Graphics counts rows from the bottom: the crop's bottom edge is where the picture starts
    let cropBottom = box.scaledHeight - box.height - box.cropTop
    context.draw(
      picture,
      in: CGRect(
        x: -box.cropLeft, y: -cropBottom, width: box.scaledWidth, height: box.scaledHeight))
    return context.makeImage()
  }

  // MARK: - Writing

  private enum WriteResult {
    case written(mediaType: String, encoded: SecretBytes)
    case refused(ReencodeRefusal)
  }

  /// Writes `bitmap` into memory: PNG when it has alpha, JPEG at `encoding`'s quality otherwise.
  private func write(_ bitmap: CGImage, png: Bool, _ encoding: MediaEncodings.Photo)
    -> WriteResult
  {
    let output = CappedImageOutput(limit: maxOutputBytes)
    let format: BitmapEncoder.Format = png ? .png : .jpeg
    let dropping = EncoderMetadataDroppingSink(format, out: output)
    var written = encoder.encode(
      bitmap, format, png ? Self.pngQuality : encoding.jpegQuality, dropping)
    if written {
      do {
        try dropping.finish()
      } catch {
        written = false
      }
    }
    if output.exceeded {
      output.zero()
      return .refused(.outputTooLarge)
    }
    if !written {
      output.zero()
      return .refused(.encodeFailed)
    }
    return .written(
      mediaType: png ? SniffedType.png.mediaType : SniffedType.jpeg.mediaType,
      encoded: output.detach())
  }

  // MARK: - The stored size

  /// How far into a JPEG its frame header is looked for: past any number of APP segments a camera
  /// or an editor writes.
  private static let maxJpegFrameScan = 1_024 * 1_024

  /// The size the header in `bytes` names, as stored, read from the bytes themselves: what the
  /// pixel cap reads when ImageIO answers no size. JPEG (its frame header), PNG (`IHDR`), GIF (the
  /// logical screen) and WebP (the `VP8X` canvas, or the `VP8L` or `VP8 ` frame); nil for HEIF and
  /// AVIF, and for a header that breaks off.
  static func storedSize(_ bytes: UnsafeRawBufferPointer, _ format: SniffedType) -> (
    width: Int, height: Int
  )? {
    switch format {
    case .jpeg:
      var copy = [UInt8](bytes.prefix(maxJpegFrameScan))
      defer { copy.zeroAll() }
      return MediaSniffer.jpegFrame(copy).map { ($0.width, $0.height) }
    case .png:
      guard bytes.count >= 24, isAscii(bytes, 12, "IHDR") else { return nil }
      return (bigEndian32(bytes, 16), bigEndian32(bytes, 20))
    case .gif:
      guard bytes.count >= 10 else { return nil }
      return (littleEndian(bytes, 6, count: 2), littleEndian(bytes, 8, count: 2))
    case .webp:
      return webpSize(bytes)
    default:
      return nil
    }
  }

  /// The canvas of a `VP8X` WebP, or the frame of a simple one; nil when it breaks off.
  private static func webpSize(_ bytes: UnsafeRawBufferPointer) -> (width: Int, height: Int)? {
    guard bytes.count >= 30 else { return nil }
    if isAscii(bytes, 12, "VP8X") {
      return (littleEndian(bytes, 24, count: 3) + 1, littleEndian(bytes, 27, count: 3) + 1)
    }
    // The signature, then 14 bits each of the width and the height less one
    if isAscii(bytes, 12, "VP8L"), bytes[20] == 0x2F {
      let bits = littleEndian(bytes, 21, count: 4)
      return ((bits & 0x3FFF) + 1, (bits >> 14 & 0x3FFF) + 1)
    }
    // The frame tag, the start code, then 14 bits each of the width and the height
    if isAscii(bytes, 12, "VP8 "), bytes[23] == 0x9D, bytes[24] == 0x01, bytes[25] == 0x2A {
      return (
        littleEndian(bytes, 26, count: 2) & 0x3FFF, littleEndian(bytes, 28, count: 2) & 0x3FFF
      )
    }
    return nil
  }

  private static func isAscii(_ bytes: UnsafeRawBufferPointer, _ index: Int, _ text: String)
    -> Bool
  {
    let ascii = Array(text.utf8)
    return index + ascii.count <= bytes.count
      && bytes[index..<index + ascii.count].elementsEqual(ascii)
  }

  /// Four bytes, big-endian, as an unsigned value.
  private static func bigEndian32(_ bytes: UnsafeRawBufferPointer, _ index: Int) -> Int {
    (0..<4).reduce(0) { $0 << 8 | Int(bytes[index + $1]) }
  }

  /// `count` bytes, little-endian, as an unsigned value.
  private static func littleEndian(_ bytes: UnsafeRawBufferPointer, _ index: Int, count: Int)
    -> Int
  {
    (0..<count).reduce(0) { $0 | Int(bytes[index + $1]) << (8 * $1) }
  }

  // MARK: - Rules

  /// Why a header may not be re-encoded as the `format` its bytes sniffed as, or nil when it may.
  private static func refusalOf(_ header: ImageHeader, format: SniffedType) -> ReencodeRefusal? {
    if header.width <= 0 || header.height <= 0 { return .undecodable }
    if !decodesAs(format, header.typeIdentifier) { return .notAnImage }
    // More than one image of an HEIF or AVIF is a sequence only when ImageIO reads it as one
    let heif = format == .heif || format == .avif
    if header.imageCount > 1 && (header.isSequence || !heif) { return .animated }
    // A size the bytes name may be two sides of up to 2^32 − 1 each: past Int64 is past the cap
    let pixels = Int64(header.width).multipliedReportingOverflow(by: Int64(header.height))
    if pixels.overflow || pixels.partialValue > maxSourcePixels { return .tooManyPixels }
    return nil
  }

  /// Whether the type ImageIO reads the source as is the `format` its bytes sniffed as. HEIF and
  /// AVIF share one container, whose brands writers order either way, so each stands for the
  /// other.
  static func decodesAs(_ format: SniffedType, _ typeIdentifier: String?) -> Bool {
    guard let typeIdentifier else { return false }
    switch format {
    case .heif, .avif: return heifTypes.contains(typeIdentifier)
    default: return typeHint(format) == typeIdentifier
    }
  }

  /// The uniform type identifier ImageIO names `format` by.
  private static func typeHint(_ format: SniffedType) -> String {
    switch format {
    case .jpeg: "public.jpeg"
    case .png: "public.png"
    case .gif: "com.compuserve.gif"
    case .webp: "org.webmproject.webp"
    case .heif: "public.heic"
    case .avif: "public.avif"
    default: "public.data"
    }
  }

  /// Where a picture shown as `width` × `height` goes under `geometry`: the size it is scaled to,
  /// then the part of that kept, centred, at `OutputBox.cropLeft`, `OutputBox.cropTop`. Nil when
  /// the whistle geometry's short edge would come to less than one step of 64 px.
  /// `ImageGeometry.chat` brings the long edge to at most `maxLongEdge`; the whistle geometry has
  /// its own and ignores it.
  static func boxOf(
    _ width: Int, _ height: Int, _ geometry: ImageGeometry,
    _ maxLongEdge: Int = ImageReencoder.maxLongEdge
  ) -> OutputBox? {
    switch geometry {
    case .chat:
      let (fittedWidth, fittedHeight) = fitLongEdge(width, height, maxLongEdge)
      return OutputBox(
        scaledWidth: fittedWidth, scaledHeight: fittedHeight, width: fittedWidth,
        height: fittedHeight)
    case .whistle:
      let long = max(width, height)
      guard long > 0 else { return nil }
      let scaledShort = max(1, (min(width, height) * whistleLongEdge + long / 2) / long)
      let croppedShort = scaledShort / whistleShortEdgeStep * whistleShortEdgeStep
      if croppedShort == 0 { return nil }
      return width >= height
        ? OutputBox(
          scaledWidth: whistleLongEdge, scaledHeight: scaledShort, width: whistleLongEdge,
          height: croppedShort)
        : OutputBox(
          scaledWidth: scaledShort, scaledHeight: whistleLongEdge, width: croppedShort,
          height: whistleLongEdge)
    }
  }

  /// `width` × `height` with its long edge brought to at most `maxLongEdge`, the aspect kept and
  /// the short edge rounded, never below one pixel. An image within it keeps its size.
  static func fitLongEdge(_ width: Int, _ height: Int, _ maxLongEdge: Int) -> (Int, Int) {
    let long = max(width, height)
    if long <= maxLongEdge { return (width, height) }
    let short = max(1, (min(width, height) * maxLongEdge + long / 2) / long)
    return width >= height ? (maxLongEdge, short) : (short, maxLongEdge)
  }
}

/// Where a picture goes under an `ImageGeometry`: it is scaled to `scaledWidth` × `scaledHeight`,
/// then `width` × `height` of that is kept, centred. Uncropped when the two are the same.
struct OutputBox: Equatable {
  var scaledWidth: Int
  var scaledHeight: Int
  var width: Int
  var height: Int

  var cropLeft: Int { (scaledWidth - width) / 2 }
  var cropTop: Int { (scaledHeight - height) / 2 }
}
