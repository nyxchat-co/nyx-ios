import Foundation
import NyxFoundation
import NyxProtocol

/// The last verified directory as it came back off disk, together with what is needed to
/// revalidate it and to throttle the next attempt.
struct CachedDirectory: Sendable {
  let document: VerifiedDirectoryDocument
  let etag: String?
  let fetchedAt: Int64
}

/// What `OrgDirectoryRepositoryImpl` keeps the last verified directory in: `OrgDirectoryCache`, or
/// a test's stand-in for it, where nyx-android's tests mock the class.
protocol DirectoryCaching: Sendable {
  /// `OrgDirectoryCache.load()`.
  func load() async -> CachedDirectory?

  /// `OrgDirectoryCache.store(_:etag:fetchedAt:)`.
  func store(_ document: VerifiedDirectoryDocument, etag: String?, fetchedAt: Int64) async

  /// `OrgDirectoryCache.clear()`.
  func clear() async
}

/// Persists the last verified directory document so the list renders offline
/// (`docs/protocols/whistles.md`, "Signed directory").
///
/// Two rules make this safe to read back:
///
/// - **The signature is checked again on load.** The cache is a file in app storage, not a trust
///   boundary. A document that was verified before going in still has to verify coming out, so a
///   tampered or truncated file is discarded instead of rendered.
/// - **Writes are atomic.** Bytes go to a temporary file and are renamed into place, so a process
///   death mid-write leaves the previous good document rather than half of a new one.
///
/// Only the signed bytes and the `ETag` are stored. Nothing here says which entry the user looked
/// at or opened: the file is identical on every device that fetched the same directory.
///
/// The folder is `directory` in the app's Application Support, Android's
/// `File(context.filesDir, "directory")`. It is excluded from backups, as Android's app is, and
/// has the file protection `completeUntilFirstUserAuthentication`, what Android's
/// credential-encrypted `filesDir` gives; each file is made with that protection too, through the
/// file manager, so a test's recording file manager sees the class each one asks for.
public final class OrgDirectoryCache: DirectoryCaching, Sendable {
  /// The signed document's file.
  static let documentFileName = "directory.json"

  /// The file of the `ETag` and the time of the fetch.
  static let metaFileName = "directory.meta.json"

  /// What a file is written under before it is renamed into place.
  static let temporarySuffix = ".tmp"

  /// The file protection of the folder and of each file written in it.
  static let fileProtection = FileProtectionType.completeUntilFirstUserAuthentication

  private static let fieldEtag = "etag"
  private static let fieldFetchedAt = "fetched_at"

  /// The app's: `directory` in its Application Support directory.
  public static var applicationSupportDirectory: URL {
    URL.applicationSupportDirectory.appending(path: "directory", directoryHint: .isDirectory)
  }

  private let cacheDirectory: URL
  private let verifier: SignedDirectoryVerifier
  private let originConfig: MediatorOriginConfig
  // FileManager's methods are safe to call from any thread; Foundation does not mark it Sendable
  nonisolated(unsafe) private let fileManager: FileManager
  private let log: NyxLog

  /// The cache in `cacheDirectory`, which verifies what it reads back with `verifier`, against the
  /// trust anchors unless it is handed another, and resolves the logos against `originConfig`'s
  /// origin.
  public convenience init(
    originConfig: MediatorOriginConfig,
    cacheDirectory: URL = OrgDirectoryCache.applicationSupportDirectory,
    verifier: SignedDirectoryVerifier = SignedDirectoryVerifier()
  ) {
    self.init(
      cacheDirectory: cacheDirectory, verifier: verifier, originConfig: originConfig,
      fileManager: .default, log: NyxLog(.whistles))
  }

  init(
    cacheDirectory: URL,
    verifier: SignedDirectoryVerifier,
    originConfig: MediatorOriginConfig,
    fileManager: FileManager,
    log: NyxLog
  ) {
    self.cacheDirectory = cacheDirectory
    self.verifier = verifier
    self.originConfig = originConfig
    self.fileManager = fileManager
    self.log = log
  }

  /// The cached document, or nil when there is none, it cannot be read, or it no longer verifies.
  ///
  /// A document that fails verification here is deleted: keeping it would mean re-checking a
  /// known-bad file on every launch, and there is nothing to salvage from it.
  func load() async -> CachedDirectory? {
    // No origin means no way to resolve the logo URLs the document carries, so there is nothing
    // that can be verified into a usable directory.
    guard let mediatorOrigin = originConfig.origin else { return nil }

    let documentFile = file(Self.documentFileName)
    guard isFile(documentFile) else { return nil }

    let bytes: Data
    do {
      bytes = try Data(contentsOf: documentFile)
    } catch {
      log.warning(
        "Could not read the cached directory: \(String(describing: type(of: error)))")
      return nil
    }
    do {
      // minVersion 0: this *is* the highest version this device has verified, so it has nothing
      // to be a rollback of. Rollback protection applies to what arrives next.
      // No freshAt: threads that are already open read the organisation's DID from this document,
      // so it has to load after its expiry too.
      let document = try verifier.verify(
        bodyBytes: bytes, mediatorOrigin: mediatorOrigin, minVersion: 0, freshAt: nil)
      let meta = readMeta()
      return CachedDirectory(
        document: document,
        etag: meta.map { $0.optString(Self.fieldEtag) }.flatMap { $0.isEmpty ? nil : $0 },
        fetchedAt: meta?.optLong(Self.fieldFetchedAt, fallback: 0) ?? 0)
    } catch {
      log.security("Cached directory no longer verifies, discarding it: \(error.description)")
      await clear()
      return nil
    }
  }

  /// Replaces the cached document with `document`.
  ///
  /// Best effort: a cache that cannot be written costs an extra fetch next launch, which is not
  /// worth failing a refresh the user already got a good answer from.
  ///
  /// Public for the UI tests' launch hook (`UITestLaunch` in NyxAppCore), which seeds the cache
  /// with a signed fixture. `load()` verifies what it reads, so a document stored here is used
  /// only if its signature verifies with the cache's verifier.
  public func store(_ document: VerifiedDirectoryDocument, etag: String?, fetchedAt: Int64) async {
    do {
      try prepareDirectory()
    } catch {
      log.warning("Could not create the directory cache folder")
      return
    }
    do {
      try writeAtomically(Self.documentFileName, document.rawBytes)

      var meta = JSONObject()
      meta.put(Self.fieldEtag, etag ?? "")
      meta.put(Self.fieldFetchedAt, fetchedAt)
      try writeAtomically(Self.metaFileName, Data((meta.serialized() ?? "{}").utf8))
    } catch {
      log.warning(
        "Could not write the directory cache: \(String(describing: type(of: error)))")
    }
  }

  /// Removes the cached document and its metadata.
  func clear() async {
    try? fileManager.removeItem(at: file(Self.documentFileName))
    try? fileManager.removeItem(at: file(Self.metaFileName))
  }

  /// Writes `bytes` to `name` through a temporary file so a reader never sees a partial document.
  ///
  /// `rename(2)` within one directory replaces the target atomically: the reader sees either the
  /// old file or the whole new one.
  private func writeAtomically(_ name: String, _ bytes: Data) throws {
    let target = file(name)
    let temporary = file(name + Self.temporarySuffix)

    guard
      fileManager.createFile(
        atPath: temporary.path(percentEncoded: false), contents: bytes,
        attributes: [.protectionKey: Self.fileProtection])
    else { throw CocoaError(.fileWriteUnknown) }
    if !replace(target, with: temporary) {
      // A file system that refuses to rename onto an existing file gets the way cleared and one
      // more try. A failure after that leaves the previous document intact.
      try? fileManager.removeItem(at: target)
      if !replace(target, with: temporary) {
        try? fileManager.removeItem(at: temporary)
        throw CocoaError(.fileWriteUnknown)
      }
    }
  }

  /// Renames `source` to `target`, replacing it: Java's `File.renameTo`.
  private func replace(_ target: URL, with source: URL) -> Bool {
    rename(source.path(percentEncoded: false), target.path(percentEncoded: false)) == 0
  }

  /// The metadata, or nil when there is none or it does not read.
  private func readMeta() -> JSONObject? {
    let metaFile = file(Self.metaFileName)
    guard isFile(metaFile), let data = try? Data(contentsOf: metaFile) else { return nil }
    return try? JSONObject(parsing: String(decoding: data, as: UTF8.self))
  }

  /// Creates the folder when there is none, and gives it the file protection and the backup
  /// exclusion.
  private func prepareDirectory() throws {
    try fileManager.createDirectory(
      at: cacheDirectory, withIntermediateDirectories: true,
      attributes: [.protectionKey: Self.fileProtection])
    try fileManager.setAttributes(
      [.protectionKey: Self.fileProtection],
      ofItemAtPath: cacheDirectory.path(percentEncoded: false))
    try cacheDirectory.excludeFromBackup()
  }

  private func file(_ name: String) -> URL {
    cacheDirectory.appending(path: name, directoryHint: .notDirectory)
  }

  /// Whether `url` names a regular file: Java's `File.isFile`.
  private func isFile(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return fileManager.fileExists(
      atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }
}
