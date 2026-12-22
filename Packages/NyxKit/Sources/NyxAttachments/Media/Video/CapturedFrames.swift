import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import os

/// The photos the in-app camera took, held in memory until each is encrypted
/// (`docs/protocols/attachments.md`, "On the device": no plaintext of a photo rests on disk). The
/// port of nyx-android's `CapturedFrames`.
///
/// Each frame is kept upright (`CapturedPhotos.upright`, as nyx-android's is) under a source
/// URI of the `scheme` scheme, which `CapturedFrameSources` routes here, so the item's row, the
/// preparer and the stale sweep treat it like a picked source: `isKept(_:)` stands for its grant,
/// `open(_:)` for its content, and `release(_:)` gives it back once the item is `ENCRYPTED`. The
/// app lock drops every frame (`onLocked()`), as it drops the voice-draft keys, and a process
/// death drops them with the process; an item left `PREPARING` then fails as "Source no longer
/// available". Every drop zeroes the bytes. No URI reaches a log.
///
/// A frame is decoded at the long edge of the media quality chosen when it is kept, so a large
/// sensor frame at Standard costs no more memory than it always did. A level changed before the
/// send reaches the preparer with the pixels the frame was kept with.
public final class CapturedFrames: CapturedPhotoRepository, AppLockCleanup {
  /// The scheme of a kept frame's source URI; no provider's URI starts with it.
  public static let scheme = "nyx-capture://"

  /// The media type every kept frame has: `CapturedPhotos.upright` writes JPEG.
  public static let mediaType = "image/jpeg"

  private let frames = OSAllocatedUnfairLock(initialState: Frames())
  private let mediaQuality: any MediaQualityRepository

  public init(mediaQuality: any MediaQualityRepository) {
    self.mediaQuality = mediaQuality
  }

  /// Whether `sourceUri` names a kept frame rather than a provider's item.
  public static func isCaptureUri(_ sourceUri: String) -> Bool {
    sourceUri.hasPrefix(scheme)
  }

  public func keep(jpeg: inout Data, rotationDegrees: Int) async throws -> String? {
    // The turn wipes the copy it is handed, however it ends; the frame it returns is the one kept
    let source = SecretBytes(copying: jpeg)
    jpeg.wipe()
    let maxLongEdge: Int
    do {
      maxLongEdge = MediaEncodings.photo(try mediaQuality.quality()).maxLongEdge
    } catch {
      source.wipe()
      throw error
    }
    guard
      let turned = CapturedPhotos.upright(
        source, rotationDegrees: rotationDegrees, maxLongEdge: maxLongEdge)
    else {
      return nil
    }
    let frame = Frame(turned)
    let uri = Self.scheme + UUID().uuidString.lowercased()
    frames.withLock { $0.kept[uri] = frame }
    return uri
  }

  public func discard(sourceUri: String) {
    frames.withLock { $0.kept.removeValue(forKey: sourceUri) }?.bytes.wipe()
  }

  /// Drops every frame, zeroing each.
  @MainActor public func onLocked() throws {
    let dropped = frames.withLock { frames in
      defer { frames.kept.removeAll() }
      return Array(frames.kept.values)
    }
    for frame in dropped { frame.bytes.wipe() }
  }

  /// Whether a frame is kept under `sourceUri`.
  public func isKept(_ sourceUri: String) -> Bool {
    frames.withLock { $0.kept[sourceUri] != nil }
  }

  /// The length of the frame under `sourceUri`, or nil when none is kept.
  public func sizeOf(_ sourceUri: String) -> Int64? {
    frames.withLock { $0.kept[sourceUri] }.map { Int64($0.bytes.count) }
  }

  /// The size the frame under `sourceUri` is shown at, or nil when none is kept. A frame is kept
  /// upright and without metadata, so its pixels are its shown size.
  public func shownSize(_ sourceUri: String) -> ShownSize? {
    guard let frame = frames.withLock({ $0.kept[sourceUri] }) else { return nil }
    // The header is read before this returns, so nothing holds the bytes once they are wiped
    return frame.bytes.withUnsafeBytes { bytes in
      guard let base = bytes.baseAddress, !bytes.isEmpty else { return nil }
      let shared = Data(
        bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count,
        deallocator: .none)
      return MediaHeaders.imageSize(of: shared)
    }
  }

  /// The frame under `sourceUri`, from its first byte.
  ///
  /// - Throws: `SourceGoneError` when no frame is kept under it.
  public func open(_ sourceUri: String) throws -> any BlobByteSource {
    guard let frame = frames.withLock({ $0.kept[sourceUri] }) else { throw SourceGoneError() }
    return FrameSource(frame)
  }

  /// Gives the frame under `sourceUri` back once its item is encrypted: `discard(sourceUri:)`.
  public func release(_ sourceUri: String) {
    discard(sourceUri: sourceUri)
  }

  /// How many frames are kept, for tests.
  var count: Int { frames.withLock { $0.kept.count } }

  private struct Frames: @unchecked Sendable {
    var kept: [String: Frame] = [:]
  }

  /// One kept frame's bytes.
  ///
  /// `@unchecked Sendable`: the bytes are written once, at `init`, then only read, and wiped
  /// when the frame is dropped.
  private final class Frame: @unchecked Sendable {
    let bytes: SecretBytes

    init(_ bytes: SecretBytes) {
      self.bytes = bytes
    }
  }

  /// Reads a frame from its first byte; a frame wiped meanwhile reads as zeros.
  private final class FrameSource: BlobByteSource {
    private let frame: Frame
    private var position = 0

    init(_ frame: Frame) {
      self.frame = frame
    }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
      frame.bytes.withUnsafeBytes { bytes in
        let count = min(buffer.count, bytes.count - position)
        guard count > 0, let target = buffer.baseAddress, let base = bytes.baseAddress else {
          return 0
        }
        target.copyMemory(from: base + position, byteCount: count)
        position += count
        return count
      }
    }
  }
}
