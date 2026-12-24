import Foundation

/// The JPEG thumbnail of a link preview's fetched picture (`docs/protocols/whistles.md`, "Messages,
/// receipts and the ratchet"): the picture must sniff as JPEG, PNG or WebP (first frame only), is decoded by
/// `HardenedImageDecoder` to fit 256 px, and comes out as a `Thumbnailer.forLinkPreview()` JPEG, at
/// most 32 768 bytes. Nyx-android's `LinkPreviewFetcher.thumbnailOf`, with its isolated image
/// decoder.
public struct LinkPreviewThumbnailer: Sendable {
  private let decoder: HardenedImageDecoder
  private let thumbnailer: Thumbnailer

  public init(decoder: HardenedImageDecoder) {
    self.decoder = decoder
    thumbnailer = .forLinkPreview()
  }

  /// The thumbnail of the picture `bytes` hold, or nil when any step refuses.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled; nothing else.
  public func thumbnail(of bytes: [UInt8]) async throws -> [UInt8]? {
    guard let source = ImageSource.ofLinkPreview(Data(bytes)) else { return nil }
    let result: DecodeResult
    do {
      result = try await decoder.decode(
        source, kind: .image, targetWidth: Thumbnailer.linkPreviewMaxSide,
        targetHeight: Thumbnailer.linkPreviewMaxSide)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return nil
    }
    guard case .decoded(let image) = result else { return nil }
    guard case .made(let jpeg) = thumbnailer.thumbnail(image) else { return nil }
    return [UInt8](jpeg)
  }
}
