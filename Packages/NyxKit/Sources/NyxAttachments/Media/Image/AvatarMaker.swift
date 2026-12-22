import CoreGraphics
import Foundation
import NyxBlobCrypto

/// The profile or group picture made of a photo the user picked: re-encoded by `ImageReencoder`
/// (sniffed, capped, orientation applied, sRGB, no metadata), cut to a centred square, then a
/// `Thumbnailer.forLinkPreview()` JPEG of at most 256 px and 32 768 bytes, which is what travels
/// in a `profile` frame. Nyx-android's `AvatarMaker`. Nothing here logs.
public struct AvatarMaker: Sendable {
  private let reencoder: ImageReencoder
  private let thumbnailer: Thumbnailer

  public init() {
    self.init(reencoder: ImageReencoder(), thumbnailer: .forLinkPreview())
  }

  init(reencoder: ImageReencoder, thumbnailer: Thumbnailer) {
    self.reencoder = reencoder
    self.thumbnailer = thumbnailer
  }

  /// The picture the image `bytes` hold, or nil when it is refused (not a still image, too large,
  /// undecodable) or fits no thumbnail.
  public func avatar(of bytes: Data) -> Data? {
    let outcome: ReencodeOutcome
    do {
      outcome = try reencoder.reencode(DataByteSource(bytes), sizeHint: Int64(bytes.count))
    } catch {
      return nil
    }
    guard case .reencoded(let picture) = outcome else { return nil }
    defer { picture.close() }
    guard let bitmap = picture.bitmap, let square = Self.centredSquare(bitmap),
      case .made(let jpeg) = thumbnailer.thumbnail(square)
    else { return nil }
    return jpeg
  }

  private static func centredSquare(_ image: CGImage) -> CGImage? {
    let side = min(image.width, image.height)
    let rect = CGRect(
      x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
    return image.cropping(to: rect)
  }
}
