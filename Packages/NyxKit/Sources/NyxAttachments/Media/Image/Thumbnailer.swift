import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxProtocol

/// What making a thumbnail came to.
public enum ThumbnailOutcome: Sendable, Equatable {
  /// A baseline JPEG of at most `Thumbnailer.maxBytes` bytes and `Thumbnailer.maxSide` px a side.
  case made(jpeg: Data)

  /// It did not fit at any quality, or the encoder failed: the item goes without one (the
  /// attachments protocol, `thumb` is optional).
  case none

  /// `ContainerMetadataGuard` found `found` in what the encoder wrote: the encoder regressed.
  case rejected(found: String)
}

/// The thumbnail of a re-encoded photo, for its descriptor's `thumb`
/// (`docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`" step 2):
/// nyx-android's `data/attachments/media/Thumbnailer.kt`. The picture is scaled to at most
/// `maxSide` px on its long edge, never up, and written as a JPEG at a quality stepped down
/// (`qualities`) until it is at most `maxBytes` bytes. One that fits at no step is no thumbnail;
/// receivers then show a placeholder.
///
/// Every attempt is checked by `ContainerMetadataGuard`, as the photo itself is, and must be the
/// baseline JPEG within 128 px that the descriptor's rule names; the metadata ImageIO writes on its
/// own is left out (`EncoderMetadataDroppingSink`), which also leaves its bytes to the picture.
///
/// A link preview's picture (`Thumbnailer.forLinkPreview()`, `docs/protocols/whistles.md`,
/// "Messages, receipts and the ratchet") is the same at `linkPreviewMaxSide` px and
/// `linkPreviewMaxBytes` bytes, with the same quality steps.
///
/// The image it is given stays the caller's, and carries no gain map (`ImageReencoder`'s output
/// never does); the scaled copy is drawn here, in sRGB. `encoder` is ImageIO's outside tests.
/// Nothing here logs.
public struct Thumbnailer: Sendable {
  /// The long edge of a thumbnail, at most.
  public static let maxSide = 128

  /// A thumbnail's bytes, at most.
  public static let maxBytes = 2_048

  /// The JPEG qualities tried, best first: a thumbnail is shown blurred, as a placeholder. ImageIO
  /// writes larger files than Android's encoder at each step (see `docs/parity.md`): at the last
  /// step a smooth 128 x 96 picture comes to about 1.1 KiB and pure noise to about 5 KiB, so an
  /// image of little structure still gets a thumbnail.
  private static let qualities = [75, 60, 45, 30, 20]

  /// The long edge of a link preview's thumbnail, at most (`docs/protocols/whistles.md`, "Messages,
  /// receipts and the ratchet").
  public static let linkPreviewMaxSide = 256

  /// A link preview thumbnail's bytes, at most.
  public static let linkPreviewMaxBytes = 32_768

  private let encoder: BitmapEncoder
  private let sideLimit: Int
  private let byteLimit: Int

  public init() {
    self.init(encoder: .platform)
  }

  init(
    encoder: BitmapEncoder, sideLimit: Int = Thumbnailer.maxSide,
    byteLimit: Int = Thumbnailer.maxBytes
  ) {
    self.encoder = encoder
    self.sideLimit = sideLimit
    self.byteLimit = byteLimit
  }

  /// A thumbnailer for a link preview's picture: 256 px and 32 768 bytes, the same quality steps.
  public static func forLinkPreview() -> Thumbnailer {
    Thumbnailer(
      encoder: .platform, sideLimit: linkPreviewMaxSide, byteLimit: linkPreviewMaxBytes)
  }

  public func thumbnail(_ image: CGImage) -> ThumbnailOutcome {
    let (width, height) = ImageReencoder.fitLongEdge(image.width, image.height, sideLimit)
    let scaled: CGImage
    if width == image.width && height == image.height {
      scaled = image
    } else {
      guard let drawn = Self.scale(image, width, height) else { return .none }
      scaled = drawn
    }
    for quality in Self.qualities {
      guard let jpeg = encode(scaled, quality) else { return .none }
      if case .rejected(let found) = ContainerMetadataGuard.checkImage(jpeg) {
        return .rejected(found: found)
      }
      if jpeg.count > byteLimit { continue }
      guard let frame = MediaSniffer.jpegFrame(jpeg), frame.isBaseline,
        (1...sideLimit).contains(frame.width), (1...sideLimit).contains(frame.height)
      else { return .none }
      return .made(jpeg: Data(jpeg))
    }
    return .none
  }

  /// `bitmap` as a JPEG at `quality`, without the metadata ImageIO adds; nil when the encoder
  /// fails.
  private func encode(_ bitmap: CGImage, _ quality: Int) -> [UInt8]? {
    let output = DataByteSink()
    let dropping = EncoderMetadataDroppingSink(.jpeg, out: output)
    guard encoder.encode(bitmap, .jpeg, quality, dropping) else { return nil }
    do {
      try dropping.finish()
    } catch {
      return nil
    }
    return [UInt8](output.data)
  }

  /// `image` drawn at `width` × `height`, filtered, in an 8-bit sRGB bitmap with alpha when
  /// `image` has it: `Bitmap.scale(width, height, filter = true)`.
  private static func scale(_ image: CGImage, _ width: Int, _ height: Int) -> CGImage? {
    let alpha: CGImageAlphaInfo
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: alpha = .noneSkipLast
    default: alpha = .premultipliedLast
    }
    guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
        bitmapInfo: alpha.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}
