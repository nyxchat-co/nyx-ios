import CoreGraphics
import Foundation
import os

/// The decoded logos and avatars `OrgLogoFetcher` has fetched, kept in memory only, so that a list
/// of rows, a thread and a directory that scroll them in and out of view ask the mediator once
/// each, as Coil's memory cache does for nyx-android (`OrgLogoKeyer`, the cache that stays while
/// its disk cache is off). Nothing is written to disk. A request for a logo names the organisation
/// the device is looking at, so the fewer of them go out the better.
///
/// The cache is an `NSCache` costed at the bytes of each picture, up to 32 MiB, which the system
/// also empties under memory pressure. The app lock empties it with the attachments' images
/// (`AttachmentImageCacheCleanup`).
public final class OrgLogoCache: Sendable {
  private static let maxCost = 32 * 1024 * 1024

  // NSCache is safe to use from any thread; Foundation does not mark it Sendable
  private let cache: OSAllocatedUnfairLock<NSCache<NSString, CGImage>>

  public init() {
    let cache = NSCache<NSString, CGImage>()
    cache.totalCostLimit = Self.maxCost
    self.cache = OSAllocatedUnfairLock(uncheckedState: cache)
  }

  /// The picture kept for `url` at `side` pixels, if there is one.
  public func image(for url: URL, side: Int) -> CGImage? {
    let key = Self.key(url, side)
    return cache.withLockUnchecked { $0.object(forKey: key) }
  }

  /// Keeps `image` for `url` at `side` pixels.
  public func put(_ image: CGImage, for url: URL, side: Int) {
    let key = Self.key(url, side)
    let cost = image.bytesPerRow * image.height
    cache.withLockUnchecked { $0.setObject(image, forKey: key, cost: cost) }
  }

  private let misses = OSAllocatedUnfairLock(initialState: Set<URL>())

  /// Whether the mediator answered 404 for `url`, so that it is not asked again.
  public func isMissing(_ url: URL) -> Bool { misses.withLock { $0.contains(url) } }

  public func markMissing(_ url: URL) { misses.withLock { _ = $0.insert(url) } }

  /// Forgets the 404s, for a logo that may have been uploaded since. Safe from any thread.
  public func forgetMisses() { misses.withLock { $0.removeAll() } }

  /// Empties the cache and the 404s. Safe from any thread.
  public func clear() {
    cache.withLockUnchecked { $0.removeAllObjects() }
    forgetMisses()
  }

  private static func key(_ url: URL, _ side: Int) -> NSString {
    "\(side)|\(url.absoluteString)" as NSString
  }
}

extension OrgLogoCache: AttachmentImageCacheCleanup {}
