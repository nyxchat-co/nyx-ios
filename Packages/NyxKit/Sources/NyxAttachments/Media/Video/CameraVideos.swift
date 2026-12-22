import Foundation
import NyxBlobCrypto
import NyxDomain
import os

/// The videos the in-app camera records (`docs/protocols/attachments.md`, "On the device"): each
/// one raw, in a fresh file under `tmp/` (`MediaFileStore.newTmpVideoFile()`), the only place a
/// video exists as plaintext before it is transcoded. Never the photo library. The port of
/// nyx-android's `CameraVideos`.
///
/// A recording is addressed by the `file://` URI of its file, which `CapturedFrameSources` routes
/// here, so the item's row, the preparer and the stale sweep treat it like a picked source, and the
/// transcoder reads it by that URI as it reads a picked one: `isKept(_:)` stands for its grant,
/// `open(_:)` for its content, and `release(_:)` deletes the file once the item is `ENCRYPTED`.
/// Only a URI this class handed out in this process counts: any other `file://` URI is a source
/// that is gone, so nothing but the camera's own recordings is ever read this way.
///
/// The raw file goes when the user removes the item (`discard(sourceUri:)`), at the app lock
/// (`onLocked()`, with `tmp/` emptied beside it), and at every start, when `tmp/` is emptied
/// before anything records into it; a process death forgets the URIs with it, so an item left
/// `PREPARING` then fails as "Source no longer available". No URI or path reaches a log.
public final class CameraVideos: CameraVideoRepository, AppLockCleanup {
  /// The scheme of a recording's source URI; no picker hands out one.
  public static let scheme = "file://"

  /// The media type the camera's recorder writes.
  public static let mediaType = "video/mp4"

  private let files: any MediaFileStore
  private let recordings = OSAllocatedUnfairLock(initialState: [String: URL]())

  public init(files: any MediaFileStore) {
    self.files = files
  }

  /// Whether `sourceUri` names a camera recording rather than a provider's item.
  public static func isCameraVideoUri(_ sourceUri: String) -> Bool {
    sourceUri.hasPrefix(scheme)
  }

  public func newRecording() async throws -> CameraVideoTarget? {
    guard let file = try? files.newTmpVideoFile() else { return nil }
    let path = file.standardizedFileURL.path(percentEncoded: false)
    let uri = Self.scheme + path
    recordings.withLock { $0[uri] = file }
    return CameraVideoTarget(sourceUri: uri, filePath: path)
  }

  public func finish(sourceUri: String) async throws -> Int64? {
    guard let file = recordings.withLock({ $0[sourceUri] }) else { return nil }
    if let length = Self.length(of: file), length > 0 { return length }
    discard(sourceUri: sourceUri)
    return nil
  }

  public func discard(sourceUri: String) {
    guard let file = recordings.withLock({ $0.removeValue(forKey: sourceUri) }) else { return }
    try? FileManager.default.removeItem(at: file)
  }

  /// Deletes every recording; nothing of it waits for the lock's suspending part.
  @MainActor public func onLocked() throws {
    let dropped = recordings.withLock { recordings in
      defer { recordings.removeAll() }
      return Array(recordings.values)
    }
    for file in dropped { try? FileManager.default.removeItem(at: file) }
  }

  /// Whether a recording is kept under `sourceUri`: one this class handed out, still on disk.
  public func isKept(_ sourceUri: String) -> Bool {
    recordings.withLock { $0[sourceUri] }.map { Self.length(of: $0) != nil } ?? false
  }

  /// The length of the recording under `sourceUri`, or nil when none is kept.
  public func sizeOf(_ sourceUri: String) -> Int64? {
    recordings.withLock { $0[sourceUri] }.flatMap(Self.length)
  }

  /// The size the recording under `sourceUri` is shown at, or nil when none is kept or its header
  /// reads no size.
  public func shownSize(_ sourceUri: String) async -> ShownSize? {
    guard let file = recordings.withLock({ $0[sourceUri] }) else { return nil }
    return await MediaHeaders.videoSize(at: file)
  }

  /// The recording under `sourceUri`, from its first byte.
  ///
  /// - Throws: `SourceGoneError` when no recording is kept under it.
  public func open(_ sourceUri: String) throws -> any BlobByteSource {
    guard let file = recordings.withLock({ $0[sourceUri] }),
      let handle = try? FileHandle(forReadingFrom: file)
    else { throw SourceGoneError() }
    return FileSource(handle)
  }

  /// Deletes the recording under `sourceUri` once its item is encrypted: `discard(sourceUri:)`.
  public func release(_ sourceUri: String) {
    discard(sourceUri: sourceUri)
  }

  /// How many recordings are kept, for tests.
  var count: Int { recordings.withLock { $0.count } }

  /// The length of the regular file at `url`, read from the file system each time; nil when there
  /// is none.
  private static func length(of url: URL) -> Int64? {
    guard
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: url.path(percentEncoded: false)),
      attributes[.type] as? FileAttributeType == .typeRegular
    else { return nil }
    return (attributes[.size] as? NSNumber)?.int64Value ?? 0
  }
}

/// A file read from its first byte, closed when the value is released.
public final class FileSource: BlobByteSource {
  private let handle: FileHandle
  private let source: FileByteSource

  public init(_ handle: FileHandle) {
    self.handle = handle
    source = FileByteSource(handle)
  }

  deinit {
    try? handle.close()
  }

  public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    try source.read(into: buffer)
  }
}
