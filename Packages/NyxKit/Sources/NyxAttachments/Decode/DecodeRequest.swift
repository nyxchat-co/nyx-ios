import NyxBlobCrypto
import NyxDomain

/// The decode caps of the attachments protocol: nyx-android's `DecodeLimits`
/// (`data/attachments/decode/DecoderProtocol.kt`). Every one of them is checked before any pixel
/// is decoded: the byte caps while the input is read, the others against the dimensions in the
/// header.
enum DecodeLimits {
  /// The longest side the header of an image may name.
  static let maxSide = 16_384

  /// The most pixels the header of an image may name: 50 MP.
  static let maxPixels: Int64 = 50_000_000

  /// The most encoded bytes of an image. A Nyx sender produces at most 10 MiB; anything
  /// larger is not an image a Nyx app made, and is refused before it fills the decoder's memory.
  static let imageMaxBytes = 16 * 1024 * 1024

  /// A thumbnail: JPEG only, at most 2 048 bytes and 128 px per side.
  static let thumbnailMaxBytes = 2_048
  static let thumbnailMaxSide = 128

  /// A link preview's thumbnail: JPEG only, at most 32 768 bytes and 256 px per side.
  static let linkPreviewMaxBytes = 32_768
  static let linkPreviewMaxSide = 256

  /// 8-bit RGBA, the layout every decoded image is drawn into.
  static let bytesPerPixel = 4
}

/// What is decoded, with its own caps. The raw value is the Kotlin name.
enum DecodeKind: String, Sendable, Hashable, CaseIterable {
  /// A received image, shown in a bubble or the viewer.
  case image = "IMAGE"

  /// A descriptor's thumbnail, shown until the image itself is there.
  case thumbnail = "THUMBNAIL"

  /// A link preview's thumbnail a sender built and a receiver got: JPEG only, 32 768 bytes and
  /// 256 px.
  case linkPreview = "LINK_PREVIEW"

  /// The most encoded bytes of this kind.
  var maxInputBytes: Int {
    switch self {
    case .image: DecodeLimits.imageMaxBytes
    case .thumbnail: DecodeLimits.thumbnailMaxBytes
    case .linkPreview: DecodeLimits.linkPreviewMaxBytes
    }
  }

  /// The longest side a header of this kind may name, and a result of it may have.
  var maxSide: Int {
    switch self {
    case .image: DecodeLimits.maxSide
    case .thumbnail: DecodeLimits.thumbnailMaxSide
    case .linkPreview: DecodeLimits.linkPreviewMaxSide
    }
  }
}

/// The formats the decoder reads. A peer's image may render as JPEG or PNG only (`peerFormats`);
/// WebP is read only for a link preview's picture, which this device fetched itself
/// (`linkPreviewFormats`). HEIF and GIF are in neither. The raw value is the Kotlin name.
enum ImageFormat: String, Sendable, Hashable, CaseIterable {
  case jpeg = "JPEG"
  case png = "PNG"
  case webp = "WEBP"

  static let peerFormats: [ImageFormat] = [.jpeg, .png]
  static let linkPreviewFormats: [ImageFormat] = [.jpeg, .png, .webp]

  /// The media type an image of this format claims.
  var mediaType: String { sniffedType.mediaType }

  /// What its first bytes sniff as.
  var sniffedType: SniffedType {
    switch self {
    case .jpeg: .jpeg
    case .png: .png
    case .webp: .webp
    }
  }

  /// The ImageIO type the decoder reads this format as, and must find there.
  var typeIdentifier: String {
    switch self {
    case .jpeg: "public.jpeg"
    case .png: "public.png"
    case .webp: "org.webmproject.webp"
    }
  }

  /// The format a peer's bytes sniffed as `type` may be decoded as, or nil when they may not.
  static func of(_ type: SniffedType) -> ImageFormat? {
    peerFormats.first { $0.sniffedType == type }
  }

  /// The format a link preview's picture sniffed as `type` may be decoded as, or nil.
  static func ofLinkPreview(_ type: SniffedType) -> ImageFormat? {
    linkPreviewFormats.first { $0.sniffedType == type }
  }
}

/// A width and a height in pixels.
struct PixelSize: Equatable, Sendable {
  var width: Int
  var height: Int
}

/// One decode: what the bytes are, and the box the result has to fit in, usually the display
/// size. The result keeps the aspect ratio and is never larger than the image.
struct DecodeRequest: Equatable, Sendable {
  var kind: DecodeKind
  var format: ImageFormat
  var targetWidth: Int
  var targetHeight: Int

  /// Why the decoder refuses this request whatever the bytes, or nil when it does not.
  func problem() -> DecodeFailure? {
    let sides = 1...DecodeLimits.maxSide
    if !sides.contains(targetWidth) || !sides.contains(targetHeight) { return .badRequest }
    if Int64(targetWidth) * Int64(targetHeight) > DecodeLimits.maxPixels { return .badRequest }
    if kind != .image && format != .jpeg { return .refusedFormat }
    return nil
  }

  /// The widest a decoded result may be: the target, and the kind's cap.
  var maxWidth: Int { min(targetWidth, kind.maxSide) }

  /// The tallest a decoded result may be: the target, and the kind's cap.
  var maxHeight: Int { min(targetHeight, kind.maxSide) }

  /// The size an image of `width` × `height` decodes to: the image itself when it fits the target,
  /// otherwise scaled down to fit it, rounding down and never below one pixel.
  func outputSize(width: Int, height: Int) -> PixelSize {
    if width <= targetWidth && height <= targetHeight {
      return PixelSize(width: width, height: height)
    }
    // The width limits the scale: targetWidth / width <= targetHeight / height.
    if Int64(width) * Int64(targetHeight) >= Int64(height) * Int64(targetWidth) {
      let scaled = max(1, Int64(height) * Int64(targetWidth) / Int64(width))
      return PixelSize(width: targetWidth, height: Int(scaled))
    }
    let scaled = max(1, Int64(width) * Int64(targetHeight) / Int64(height))
    return PixelSize(width: Int(scaled), height: targetHeight)
  }
}
