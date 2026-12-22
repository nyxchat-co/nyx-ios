import Foundation
import NyxAttachments
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxProtocol
import UniformTypeIdentifiers
import os

/// The copies of the items the attach sheet's pickers picked (`docs/parity.md`, Chat pickers): the
/// picked-item provider of `CapturedFrameSources`, in place of nyx-android's `content://` URIs and
/// their read grants.
///
/// Neither of iOS's pickers hands out a URI another process can open, so each pick is kept as a
/// plaintext copy of its own, `Application Support/picks/<random UUID>.<extension>`, addressed by a
/// source URI of the `scheme` scheme, which no picker or camera hands out. The name the user's file
/// had, and the media type, are kept beside it in memory, for the composer's chip and the
/// classifier (`describe(_:)`); the file's own name is never the user's.
///
/// A copy lasts as long as something needs it, and at most as long as the process:
/// - the view model hands back each pick no selection holds any more (`discard(_:)`);
/// - the preparer gives back a pick that went with a message once its item is encrypted
///   (`releaseGrant(_:)`), which deletes it;
/// - the app lock (`onLocked()`), every start and a logout (`empty()`) delete them all, as they
///   empty the attachments' `tmp/`, so an item not yet encrypted by then finds its source gone and
///   fails as "Source no longer available", as a camera recording does.
///
/// No grant outlives the process (`keepGrant(_:)` says so): the URIs are forgotten with it. A copy
/// staged while an `empty()` ran is deleted rather than kept. The directory is excluded from
/// backups and every copy gets `completeUnlessOpen`, as `tmp/` does: a copy a transfer has open
/// when the device locks is read to its end, and once the device is locked no copy can be opened
/// again, so the plaintext of a pick is not readable from the first unlock to the next reboot. No
/// URI, name or path reaches a log.
public final class PickedFiles: AttachmentSources, AppLockCleanup, Sendable {
  /// The scheme of a pick's source URI.
  public static let scheme = "nyx-pick://"

  /// The directory under Application Support.
  static let directoryName = "picks"

  /// The protection of the directory and of every copy in it.
  static let fileProtection = FileProtectionType.completeUnlessOpen

  /// What is kept of one pick.
  struct Pick {
    let file: URL
    let displayName: String?
    let mediaType: String?
  }

  private struct State {
    var picks: [String: Pick] = [:]
    /// Moves on at each `empty()`, so a copy staged across one is not kept.
    var generation = 0
  }

  let directory: URL
  // FileManager's methods are safe to call from any thread; Foundation does not mark it Sendable
  nonisolated(unsafe) private let fileManager: FileManager
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The copies under `baseDirectory`, the app's Application Support directory.
  public init(baseDirectory: URL, fileManager: FileManager = .default) {
    directory = baseDirectory.appending(path: Self.directoryName, directoryHint: .isDirectory)
    self.fileManager = fileManager
  }

  /// Whether `uri` names a pick of these copies.
  public static func isPickUri(_ uri: String) -> Bool {
    uri.hasPrefix(scheme)
  }

  // MARK: - Staging

  /// Where a copy is staged now: the generation `keep(_:at:displayName:mediaType:)` checks.
  var generation: Int { state.withLock { $0.generation } }

  /// Moves `file`, a copy that is the app's alone, into the directory and returns the source URI it
  /// is kept under, with the name the user's file had and its media type. `file` is gone after
  /// the call, kept or not.
  ///
  /// - Parameter generation: `generation` as the staging began; when an `empty()` ran since, the
  ///   copy is deleted and nil returned.
  /// - Returns: nil when the copy could not be kept.
  func keep(
    movingFrom file: URL, generation: Int, displayName: String?, mediaType: String?
  ) -> String? {
    let target = directory.appending(
      path: Self.fileName(extension: file.pathExtension), directoryHint: .notDirectory)
    do {
      try prepareDirectory()
      try fileManager.moveItem(at: file, to: target)
      try fileManager.setAttributes(
        [.protectionKey: Self.fileProtection], ofItemAtPath: target.path(percentEncoded: false))
    } catch {
      try? fileManager.removeItem(at: file)
      try? fileManager.removeItem(at: target)
      NyxLog(.attachments).warning("Pick not staged: \(errorTypeName(error))")
      return nil
    }
    let uri = Self.scheme + UUID().uuidString.lowercased()
    let kept = state.withLock { state in
      guard state.generation == generation else { return false }
      state.picks[uri] = Pick(file: target, displayName: displayName, mediaType: mediaType)
      return true
    }
    if !kept {
      try? fileManager.removeItem(at: target)
      return nil
    }
    return uri
  }

  /// Copies `file`, which stays its owner's, into a file of the directory named with
  /// `pathExtension`, for `keep(movingFrom:generation:displayName:mediaType:)`: the photo picker
  /// deletes its file once its handler returns. An `empty()` deletes the copy too.
  ///
  /// - Throws: what the file system throws.
  func copyForStaging(_ file: URL, pathExtension: String) throws -> URL {
    try prepareDirectory()
    let copy = directory.appending(
      path: ".staging-" + Self.fileName(extension: pathExtension), directoryHint: .notDirectory)
    try fileManager.copyItem(at: file, to: copy)
    return copy
  }

  /// Writes `data` to a staging file with `pathExtension`, for `keep(movingFrom:...)`.
  func writeForStaging(_ data: Data, pathExtension: String) throws -> URL {
    try prepareDirectory()
    let file = directory.appending(
      path: ".staging-" + Self.fileName(extension: pathExtension), directoryHint: .notDirectory)
    try data.write(to: file, options: [.atomic, .completeFileProtection])
    return file
  }

  /// Deletes the copy `uri` names; nothing for a URI it does not keep.
  public func discard(_ uri: String) {
    guard let pick = state.withLock({ $0.picks.removeValue(forKey: uri) }) else { return }
    try? fileManager.removeItem(at: pick.file)
  }

  /// Forgets every pick and empties the directory: at the app lock, at every start and at a
  /// logout. It reads no row and no key.
  public func empty() {
    state.withLock { state in
      state.picks.removeAll()
      state.generation += 1
    }
    let files =
      (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for file in files { try? fileManager.removeItem(at: file) }
  }

  /// How many picks are kept, for tests.
  var count: Int { state.withLock { $0.picks.count } }

  /// The file `uri` names, for the video transcoder; nil for one it does not keep.
  public func fileURL(for uri: String) -> URL? {
    state.withLock { $0.picks[uri]?.file }
  }

  // MARK: - AttachmentSources

  /// No pick outlives the process.
  public func keepGrant(_ uri: String) -> Bool { false }

  /// The item is encrypted: its copy goes.
  public func releaseGrant(_ uri: String) {
    discard(uri)
  }

  public func isGranted(_ uri: String) -> Bool {
    guard let pick = state.withLock({ $0.picks[uri] }) else { return false }
    return length(of: pick.file) != nil
  }

  public func describe(_ uri: String) -> SourceDescription {
    guard let pick = state.withLock({ $0.picks[uri] }) else {
      return SourceDescription(displayName: nil, mediaType: nil, size: nil)
    }
    return SourceDescription(
      displayName: pick.displayName, mediaType: pick.mediaType, size: length(of: pick.file))
  }

  public func shownSize(_ uri: String, kind: AttachmentKind) async -> ShownSize? {
    guard let pick = state.withLock({ $0.picks[uri] }) else { return nil }
    switch kind {
    case .image: return MediaHeaders.imageSize(at: pick.file)
    case .video: return await MediaHeaders.videoSize(at: pick.file)
    case .voice, .file: return nil
    }
  }

  public func open(_ uri: String) throws -> any BlobByteSource {
    guard let pick = state.withLock({ $0.picks[uri] }),
      let handle = try? FileHandle(forReadingFrom: pick.file)
    else { throw SourceGoneError() }
    return FileSource(handle)
  }

  // MARK: - AppLockCleanup

  /// The lock deletes every copy, as it empties `tmp/`.
  @MainActor public func onLocked() throws {
    empty()
  }

  // MARK: - Files

  /// The media type of a file of `type`, or of a file named with `pathExtension`; nil when neither
  /// says.
  static func mediaType(of type: UTType?, pathExtension: String) -> String? {
    type?.preferredMIMEType
      ?? (pathExtension.isEmpty
        ? nil : UTType(filenameExtension: pathExtension)?.preferredMIMEType)
  }

  /// A fresh file name with `fileExtension` kept, which the video transcoder reads the container
  /// by.
  private static func fileName(extension fileExtension: String) -> String {
    let name = UUID().uuidString.lowercased()
    return fileExtension.isEmpty ? name : name + "." + fileExtension
  }

  /// Creates the directory when there is none, with its protection and backup exclusion.
  private func prepareDirectory() throws {
    try fileManager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: Self.fileProtection])
    try directory.excludeFromBackup()
  }

  /// The length of the regular file at `url`; nil when there is none.
  private func length(of url: URL) -> Int64? {
    guard
      let attributes = try? fileManager.attributesOfItem(atPath: url.path(percentEncoded: false)),
      attributes[.type] as? FileAttributeType == .typeRegular
    else { return nil }
    return (attributes[.size] as? NSNumber)?.int64Value ?? 0
  }
}
