import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation

/// The photo editor's way to the pending photo and back (A13): `PhotoEditorRepository` over the
/// composer's sources.
///
/// - **In:** the photo is read from its source and decoded by `ImageReencoder`, as the preparer
///   decodes it when the message goes: every cap of that path holds, an animated picture is
///   refused, and the orientation is applied. The bitmap is brought down to `workingLongEdge`, so
///   the editor, whose undo keeps a few copies of it, costs a bounded amount of memory; the
///   re-encoded bytes the decode also made are zeroed at once.
/// - **Out:** the edited bitmap is written as a JPEG with no metadata at all, the way a captured
///   frame is (`CapturedPhotos`), so it goes through `CapturedPhotoRepository.keep` and then the
///   preparer's re-encode like any camera photo, at the quality class chosen when it was kept.
///
/// Nothing here logs, and no path or pixel reaches an error.
public final class PhotoEditorImages: PhotoEditorRepository {
  /// The longest side of the bitmap the editor works on.
  public static let workingLongEdge = 2_048

  private let sources: any AttachmentSources
  private let reencoder: ImageReencoder

  public init(sources: any AttachmentSources) {
    self.sources = sources
    reencoder = ImageReencoder()
  }

  public func open(sourceUri: String) async -> CGImage? {
    let sources = sources
    let reencoder = reencoder
    return await Task.detached(priority: .userInitiated) {
      Self.decode(sourceUri, sources: sources, reencoder: reencoder)
    }.value
  }

  public func encode(_ edited: CGImage) async -> Data? {
    await Task.detached(priority: .userInitiated) { Self.jpeg(edited) }.value
  }

  private static func decode(
    _ sourceUri: String, sources: any AttachmentSources, reencoder: ImageReencoder
  ) -> CGImage? {
    guard let source = try? sources.open(sourceUri) else { return nil }
    let size = sources.describe(sourceUri).size
    guard let outcome = try? reencoder.reencode(source, sizeHint: size) else { return nil }
    guard case .reencoded(let picture) = outcome else { return nil }
    defer { picture.close() }
    guard let bitmap = picture.bitmap else { return nil }
    return capped(bitmap, longEdge: workingLongEdge)
  }

  /// `bitmap` drawn into an 8-bit sRGB bitmap of its own, scaled down to `longEdge` when it is
  /// longer. Alpha is flattened onto white, as the JPEG it leaves as has none.
  static func capped(_ bitmap: CGImage, longEdge: Int) -> CGImage? {
    let (width, height) = ImageReencoder.fitLongEdge(bitmap.width, bitmap.height, longEdge)
    guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.interpolationQuality = .high
    context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }

  private static func jpeg(_ bitmap: CGImage) -> Data? {
    guard let bytes = CapturedPhotos.metadataFreeJpeg(bitmap, initialCapacity: 1_024 * 1_024)
    else { return nil }
    defer { bytes.wipe() }
    return bytes.withUnsafeBytes { Data($0) }
  }
}
