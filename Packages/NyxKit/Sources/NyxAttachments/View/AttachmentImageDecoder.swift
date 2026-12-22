import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxDomain

/// An attachment image the loader decoded, and whether it may be smaller than its source.
struct DecodedAttachmentImage: Sendable {
  let image: CGImage
  /// Whether the image reaches a side of the box it was decoded into, so may have been scaled
  /// down; one that does not is the whole image.
  let isSampled: Bool
}

/// The decode of `AttachmentImageLoader` (`docs/protocols/attachments.md`, "On the device"): it
/// streams the bytes `NyxAttachmentFetcher` hands on to `HardenedImageDecoder`, and makes the image
/// that comes back the request's.
///
/// - **What it refuses.** No bytes itself: the header check, the format check and the caps are
///   the hardened decoder's, whose refusal fails the request with
///   `AttachmentViewError.Reason.undecodable` and the decoder's `DecodeFailure`.
/// - **The session.** The hardened decoder decodes one image at a time and opens the bytes when
///   its turn comes. Opening them checks the session, so a request that waited its turn past the
///   app lock sends nothing and fails with `AttachmentViewError.Reason.sessionClosed`
///   (`docs/protocols/attachments.md`, "On the device").
/// - **The size.** The request's size is the box the image is decoded into, keeping its aspect
///   ratio, never enlarged. An undefined side is the screen's longer side for an image and the
///   thumbnail cap for a thumbnail; each side stays within the kind's cap and the box within
///   50 MP, the hardened decoder's limits.
struct AttachmentImageDecoder: Sendable {
  let sessionUsable: @Sendable () -> Bool
  let hardenedDecode: @Sendable (ImageSource, DecodeKind, Int, Int) async throws -> DecodeResult
  /// The longer side of the screen, in pixels.
  let displayLongSide: Int

  /// `fetched` decoded into a box of `width` × `height`, nil standing for an undefined side.
  ///
  /// - Throws: `AttachmentViewError`; `CancellationError`; what reading the bytes throws.
  func decode(_ fetched: FetchedImage, width: Int?, height: Int?) async throws
    -> DecodedAttachmentImage
  {
    let (targetWidth, targetHeight) = Self.targetSize(
      width: width, height: height, kind: fetched.kind, displayLongSide: displayLongSide)
    let sessionUsable = sessionUsable
    let open = fetched.source.open
    // The bytes stream from the fetcher's source into the decoder, never whole in memory
    let bytes = ImageSource.sniffed(fetched.format) {
      if !sessionUsable() { throw AttachmentViewError(.sessionClosed) }
      return try open()
    }
    switch try await hardenedDecode(bytes, fetched.kind, targetWidth, targetHeight) {
    case .decoded(let image):
      return DecodedAttachmentImage(
        image: image,
        // The image itself comes back when it fits the box; one that reaches a side of it may be
        // scaled down
        isSampled: image.width >= targetWidth || image.height >= targetHeight)
    case .failed(let failure):
      throw AttachmentViewError(.undecodable, decodeFailure: failure)
    }
  }

  /// The box a request of `width` × `height` (nil for an undefined side) decodes `kind` into, as
  /// the hardened decoder takes it.
  static func targetSize(width: Int?, height: Int?, kind: DecodeKind, displayLongSide: Int)
    -> (width: Int, height: Int)
  {
    let fallback = kind != .image ? kind.maxSide : displayLongSide
    var width = min(max(width ?? fallback, 1), kind.maxSide)
    var height = min(max(height ?? fallback, 1), kind.maxSide)
    let pixels = Int64(width) * Int64(height)
    if pixels > DecodeLimits.maxPixels {
      let scale = (Double(DecodeLimits.maxPixels) / Double(pixels)).squareRoot()
      width = max(Int(Double(width) * scale), 1)
      height = max(Int(Double(height) * scale), 1)
    }
    return (width, height)
  }
}
