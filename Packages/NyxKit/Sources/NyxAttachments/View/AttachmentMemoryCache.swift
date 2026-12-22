import CoreGraphics
import Foundation
import os

/// The memory cache of `AttachmentImageLoader`, held here so the app lock can empty it
/// (`docs/protocols/attachments.md`, "On the device"; `TransferLockCleanup`, through
/// `AttachmentImageCacheCleanup`): decoded attachment images may stay in memory while the app
/// is unlocked, and are gone from it at the lock.
///
/// A request still running at the lock puts its image in after the cache was emptied.
/// `generation` counts the times `clear()` ran, so that request sees it changed and takes the
/// image out again (`AttachmentImageLoader`).
///
/// The cache is an `NSCache`, built on first use, whose cost is the bytes of each image, up to a
/// tenth of the device's memory and at most 256 MiB, and which the system also empties under
/// memory pressure; `clear()` before the first use builds nothing.
public final class AttachmentMemoryCache: Sendable {
  /// One decoded image, and whether it was decoded smaller than its source.
  final class Entry: Sendable {
    let image: CGImage
    let isSampled: Bool

    init(image: CGImage, isSampled: Bool) {
      self.image = image
      self.isSampled = isSampled
    }
  }

  private let build: @Sendable () -> NSCache<NSString, Entry>
  // NSCache is safe to use from any thread; Foundation does not mark it Sendable
  private let memoryCache = OSAllocatedUnfairLock<NSCache<NSString, Entry>?>(uncheckedState: nil)
  private let clears = OSAllocatedUnfairLock(initialState: 0)

  /// The app's cache.
  public convenience init() {
    self.init(build: Self.makeCache)
  }

  init(build: @escaping @Sendable () -> NSCache<NSString, Entry>) {
    self.build = build
  }

  /// The cache, built now if it was not yet.
  private func cache() -> NSCache<NSString, Entry> {
    memoryCache.withLockUnchecked { cache in
      if let cache { return cache }
      let built = build()
      cache = built
      return built
    }
  }

  /// The cache when it was built; nil before its first use.
  private var builtCache: NSCache<NSString, Entry>? {
    memoryCache.withLockUnchecked { $0 }
  }

  /// How many times `clear()` has run.
  var generation: Int { clears.withLock { $0 } }

  /// The entry under `key`, if there is one.
  func entry(_ key: String) -> Entry? {
    cache().object(forKey: key as NSString)
  }

  /// Keeps `entry` under `key`, costed at the image's bytes.
  func put(_ entry: Entry, _ key: String) {
    cache().setObject(
      entry, forKey: key as NSString, cost: entry.image.bytesPerRow * entry.image.height)
  }

  /// Empties the cache. Safe from any thread.
  ///
  /// The generation moves before the cache empties, so an image put in at any point after the
  /// move is seen by its request, and one put in before it goes with the emptying.
  public func clear() {
    clears.withLock { $0 += 1 }
    builtCache?.removeAllObjects()
  }

  /// Takes `key` out of the cache; nothing when the cache was never built.
  func remove(_ key: String) {
    builtCache?.removeObject(forKey: key as NSString)
  }

  private static let maxCost = 256 * 1024 * 1024

  @Sendable
  private static func makeCache() -> NSCache<NSString, Entry> {
    let cache = NSCache<NSString, Entry>()
    cache.totalCostLimit = Int(min(ProcessInfo.processInfo.physicalMemory / 10, UInt64(maxCost)))
    return cache
  }
}

/// The app lock's part (`TransferLockCleanup`): `clear()`.
extension AttachmentMemoryCache: AttachmentImageCacheCleanup {}
