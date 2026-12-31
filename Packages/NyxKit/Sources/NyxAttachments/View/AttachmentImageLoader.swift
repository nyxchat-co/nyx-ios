import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxDomain

/// The images of attachment items for the UI (`docs/protocols/attachments.md`, "On the device"):
/// the iOS counterpart of the app's Coil ImageLoader with nyx-android's `AttachmentImageComponents`
/// (`data/attachments/view/AttachmentImageComponents.kt`):
/// - `NyxAttachmentFetcher`, which decrypts the item or reads its thumbnail;
/// - `AttachmentImageDecoder`, which decodes them in `HardenedImageDecoder`;
/// - `AttachmentMemoryCache` as the only cache, in memory, which the app lock empties, under a key
///   made of the part and the item's local id. Nothing is ever written to a disk cache: there is
///   none.
///
/// A request that was still running when the memory cache was emptied, or that ends once the
/// session is not usable, takes its image out of the cache again and fails with
/// `AttachmentViewError.Reason.sessionClosed`.
///
/// Building it builds no store, file store or database: the fetcher's store reaches them when a
/// request runs, so the app may build it before any PIN.
public final class AttachmentImageLoader: AttachmentImageLoading {
  private let fetcher: NyxAttachmentFetcher
  private let decoder: AttachmentImageDecoder
  private let memoryCache: AttachmentMemoryCache
  private let sessionUsable: @Sendable () -> Bool
  private let displayLongSide: Int

  /// The app's loader, over `store`, decoding in `decoder` into images of at most
  /// `displayLongSide` pixels when a request leaves its size undefined.
  public convenience init(
    store: AttachmentViewStore,
    memoryCache: AttachmentMemoryCache,
    decoder: HardenedImageDecoder,
    displayLongSide: Int,
    cipher: BlobCipher = BlobCipher()
  ) {
    self.init(
      store: store, memoryCache: memoryCache, cipher: cipher, displayLongSide: displayLongSide,
      decode: { try await decoder.decode($0, kind: $1, targetWidth: $2, targetHeight: $3) })
  }

  /// A loader whose decodes go to `decode`, for tests.
  init(
    store: AttachmentViewStore,
    memoryCache: AttachmentMemoryCache,
    cipher: BlobCipher = BlobCipher(),
    displayLongSide: Int,
    decode: @escaping @Sendable (ImageSource, DecodeKind, Int, Int) async throws -> DecodeResult
  ) {
    fetcher = NyxAttachmentFetcher(store: store, cipher: cipher)
    decoder = AttachmentImageDecoder(
      sessionUsable: { store.isSessionUsable }, hardenedDecode: decode,
      displayLongSide: displayLongSide)
    self.memoryCache = memoryCache
    sessionUsable = { store.isSessionUsable }
    self.displayLongSide = displayLongSide
  }

  /// The image `ref` names, from the memory cache when it holds one large enough, otherwise
  /// fetched and decoded into a box of `maxPixelSize` on each side (undefined when it is not
  /// positive) and kept in the memory cache.
  public func image(for ref: AttachmentImageRef, maxPixelSize: Int) async throws -> CGImage {
    let key = Self.key(ref)
    let size = maxPixelSize > 0 ? maxPixelSize : nil
    let generation = memoryCache.generation
    let image: CGImage
    if let cached = memoryCache.entry(key), Self.isValid(cached, size: size) {
      image = cached.image
    } else {
      let decoded: DecodedAttachmentImage
      if ref.part == .firstFrame {
        decoded = try await firstFrame(ref.attachmentId, size: size)
      } else {
        let fetched = try await fetcher.fetch(ref)
        decoded = try await decoder.decode(fetched, width: size, height: size)
      }
      memoryCache.put(
        AttachmentMemoryCache.Entry(image: decoded.image, isSampled: decoded.isSampled), key)
      image = decoded.image
    }
    if memoryCache.generation == generation && sessionUsable() { return image }
    memoryCache.remove(key)
    throw AttachmentViewError(.sessionClosed)
  }

  /// The sanitised bytes of an animated item, once ImageIO, which plays them in this process, agrees
  /// with the sanitiser about their type, their canvas and their frame count
  /// (`AnimationImageIOCheck`); otherwise `AttachmentViewError.Reason.undecodable`.
  public func animation(for ref: AttachmentImageRef) async throws -> Data {
    let generation = memoryCache.generation
    let animation = try await fetcher.animation(ref.attachmentId)
    defer { animation.wipe() }
    if memoryCache.generation != generation || !sessionUsable() {
      throw AttachmentViewError(.sessionClosed)
    }
    guard
      AnimationImageIOCheck.accepts(
        animation.bytes, mediaType: animation.mediaType, width: animation.width,
        height: animation.height)
    else { throw AttachmentViewError(.undecodable) }
    return Data(animation.bytes)
  }

  /// The first frame of an animated item, decoded by ImageIO into a box of `size` on each side
  /// (the longer side of the screen when it is nil), the animation's own frames never decoded
  /// past it, and only once ImageIO agrees with the sanitiser about the type and the canvas.
  private func firstFrame(_ attachmentId: String, size: Int?) async throws -> DecodedAttachmentImage
  {
    let animation = try await fetcher.animation(attachmentId)
    defer { animation.wipe() }
    let box = min(max(size ?? displayLongSide, 1), DecodeKind.image.maxSide)
    let frame = AnimationImageIOCheck.firstFrame(
      animation.bytes, mediaType: animation.mediaType, width: animation.width,
      height: animation.height, box: box)
    guard let frame else { throw AttachmentViewError(.undecodable) }
    return DecodedAttachmentImage(
      image: frame, isSampled: frame.width >= box || frame.height >= box)
  }

  public func clearMemoryCache() {
    memoryCache.clear()
  }

  /// The memory cache key of an attachment image: its part and the item's local id.
  static func key(_ ref: AttachmentImageRef) -> String {
    // A link preview's thumbnail is keyed by its message id alone
    if ref.part == .linkPreview { return "nyx-link-preview:\(ref.attachmentId)" }
    // A picture is keyed by its revision and its conversation, so a changed one is a new key
    if ref.part == .avatar { return "nyx-avatar:\(ref.attachmentId)" }
    if ref.part == .localAvatar { return "nyx-contact-picture:\(ref.attachmentId)" }
    return "nyx-attachment:\(ref.part.rawValue):\(ref.attachmentId)"
  }

  /// Whether `entry` serves a request of `size` on its longer side: an image decoded whole serves
  /// every size, one scaled down only one that is no larger than it.
  private static func isValid(_ entry: AttachmentMemoryCache.Entry, size: Int?) -> Bool {
    guard entry.isSampled else { return true }
    guard let size else { return false }
    return max(entry.image.width, entry.image.height) >= size
  }
}
