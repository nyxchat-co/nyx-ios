import Foundation
import NyxDomain
import NyxFoundation
import os

/// `Application Support/tmp/exports/`, the one place where an attachment's plaintext rests in a
/// file for another app (`docs/protocols/attachments.md`, "On the device"): the copies "Open with"
/// and "Share" decrypt for the share sheet, and the documents "Save to device" hands the document
/// picker, which `ExportItemSource` serves and nothing else does. The port of nyx-android's
/// `data/attachments/export/ExportDirectory.kt`, which keeps them in `cacheDir/export/`.
///
/// - **Names.** Each copy is named by a random id and an extension from its claimed type
///   (`newFile(_:)`), never by the item's name or ids; a document for the picker is named as
///   `SavedDocuments` says, in a folder named by a random id (`newDocument(named:)`).
/// - **Ten minutes at most.** A copy handed out (`track(_:)`) is deleted `ttl` after it was handed
///   out, or when the other app returns (`remove(_:)`), whichever comes first. Its age is on the
///   continuous clock, which counts through sleep. Its timer waits on a clock that may not, so it
///   reads the continuous clock again at least every `AppConstants.Security.appLockDeadlineRecheck`,
///   and a copy goes within that much awake time once the device wakes past its 10 minutes. Until
///   then `isServable(_:)` already refuses it.
/// - **This process's copies only.** A copy is served only while this process tracks it and it is
///   within its 10 minutes (`isServable(_:)`). What an earlier process left has no timer here:
///   `emptyAtStart(_:)` deletes it at the start of every process, and `expire()` deletes whatever
///   is left by its write time, before every new copy and whenever another app returns.
/// - **The lock and the PIN.** `sweep()` deletes everything here, at the app lock before the
///   lock's cleanup first suspends (`TransferLockCleanup`, through `ExportDirectoryCleanup`), and
///   `empty()` after each PIN and at a logout (`TransferManager`).
/// - **On disk.** The folder sits in `AttachmentFileStore`'s `tmp/`, which the store empties at
///   the start of a process, at the lock and at a logout too. It is excluded from backups, and it
///   and every file in it are created with `complete` protection: a copy is made and handed to
///   the share sheet or the document picker while the device is unlocked, and once it locks no
///   copy can be opened until the next unlock.
///
/// URLs are compared by their text, as Kotlin compares the URI strings. Building it touches no file
/// and opens no key.
public final class ExportDirectory: Sendable {
  /// How long a copy lives at most.
  static let ttl = Duration.seconds(10 * 60)

  static let fileProtection = FileProtectionType.complete

  /// A copy handed out at `handedOutAt`, on the continuous clock.
  private struct Export: Sendable {
    let file: URL
    let handedOutAt: Duration
    let timer: Task<Void, Never>
  }

  private let directory: URL
  private let clock: any Clock<Duration>
  private let wallNow: @Sendable () -> Date
  private let elapsedRealtime: @Sendable () -> Duration
  // FileManager's methods are safe to call from any thread; Foundation does not mark it Sendable
  nonisolated(unsafe) private let fileManager: FileManager

  /// The copies handed out and not yet deleted, by the URL each was handed out under.
  private let exports = OSAllocatedUnfairLock(initialState: [CodeUnitKey: Export]())

  /// The app's directory, under the app's Application Support directory.
  public convenience init() {
    let origin = ContinuousClock.now
    self.init(
      directory: Self.defaultDirectory,
      clock: ContinuousClock(),
      // A file's write time is on the wall clock
      wallNow: { Date() },
      // A copy's age, which the user cannot wind back and which counts through sleep
      elapsedRealtime: { origin.duration(to: .now) })
  }

  /// A directory at `directory`, whose timers wait on `clock` and read copies' ages from
  /// `elapsedRealtime`, and which reads file write times against `wallNow`.
  init(
    directory: URL,
    clock: any Clock<Duration>,
    wallNow: @escaping @Sendable () -> Date,
    elapsedRealtime: @escaping @Sendable () -> Duration,
    fileManager: FileManager = .default
  ) {
    self.directory = directory
    self.clock = clock
    self.wallNow = wallNow
    self.elapsedRealtime = elapsedRealtime
    self.fileManager = fileManager
  }

  /// `Application Support/tmp/exports`.
  static var defaultDirectory: URL {
    URL.applicationSupportDirectory.appending(path: "tmp/exports", directoryHint: .isDirectory)
  }

  /// A new, empty file here, named by a random id and `fileExtension`; named `fileName`, in a
  /// folder of its own named by a random id, when one is given (the share sheet shows it).
  ///
  /// - Throws: what the file system throws when it cannot create the folder or the file.
  func newFile(_ fileExtension: String?, named fileName: String? = nil) throws -> URL {
    if let fileName { return try newDocument(named: fileName) }
    try prepare()
    let name = UUID().uuidString.lowercased() + (fileExtension.map { ".\($0)" } ?? "")
    return try create(directory.appending(path: name, directoryHint: .notDirectory))
  }

  /// A new, empty document here named `fileName`, in a folder of its own named by a random id, for
  /// the document picker, which offers it under its name.
  ///
  /// - Throws: what the file system throws when it cannot create the folders or the file.
  public func newDocument(named fileName: String) throws -> URL {
    try prepare()
    let folder = directory.appending(
      path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
    try fileManager.createDirectory(
      at: folder, withIntermediateDirectories: false,
      attributes: [.protectionKey: Self.fileProtection])
    return try create(folder.appending(path: fileName, directoryHint: .notDirectory))
  }

  /// `file`, written in full, is handed out as `url`: its 10 minutes start now.
  func track(_ file: URL, _ url: URL) {
    let key = CodeUnitKey(url.absoluteString)
    let handedOutAt = elapsedRealtime()
    let timer = Task { [weak self] in
      guard let self else { return }
      while true {
        let left = timeLeft(handedOutAt)
        if left == .zero { break }
        do {
          try await clock.sleep(for: min(left, AppConstants.Security.appLockDeadlineRecheck))
        } catch {
          return
        }
      }
      if let export = forget(key) { delete(export.file) }
    }
    let replaced = exports.withLock { exports in
      defer { exports[key] = Export(file: file, handedOutAt: handedOutAt, timer: timer) }
      return exports[key]
    }
    if let replaced {
      replaced.timer.cancel()
      if replaced.file != file { delete(replaced.file) }
    }
  }

  /// Whether `url` names a copy this process handed out and has not deleted, within its 10
  /// minutes: nothing else is served. A copy past them is deleted here, before its timer gets to
  /// it.
  func isServable(_ url: URL) -> Bool {
    let key = CodeUnitKey(url.absoluteString)
    let (servable, expired) = exports.withLock { exports -> (Bool, Export?) in
      guard let export = exports[key] else { return (false, nil) }
      if timeLeft(export.handedOutAt) > .zero { return (true, nil) }
      exports[key] = nil
      return (false, export)
    }
    if let expired {
      expired.timer.cancel()
      delete(expired.file)
    }
    return servable
  }

  /// The other app returned from `url`: its copy is deleted, and its timer stopped.
  ///
  /// - Returns: whether `url` named a copy handed out here and not deleted yet.
  @discardableResult
  func remove(_ url: URL) -> Bool {
    guard let export = forget(CodeUnitKey(url.absoluteString)) else { return false }
    delete(export.file)
    return true
  }

  /// Deletes every copy handed out `ttl` ago or longer, and every file here written that long ago
  /// by its write time, such as one an earlier process left that `emptyAtStart(_:)` could not
  /// delete.
  func expire() {
    let due = exports.withLock { exports in
      exports.filter { timeLeft($0.value.handedOutAt) == .zero }.map(\.key)
    }
    for key in due {
      if let export = forget(key) { delete(export.file) }
    }
    let cutoff = wallNow().addingTimeInterval(-Self.ttlSeconds)
    let expired = contents().filter { file in
      let written = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      return written.map { $0 <= cutoff } ?? false
    }
    if expired.isEmpty { return }
    let expiredPaths = Set(expired.map { CodeUnitKey($0.standardizedFileURL.path) })
    let tracked = exports.withLock { exports in
      exports.filter { expiredPaths.contains(CodeUnitKey($0.value.file.standardizedFileURL.path)) }
        .map(\.key)
    }
    for key in tracked { forget(key) }
    for file in expired { delete(file) }
  }

  /// Deletes everything here and stops every timer, at once, on the caller's thread.
  public func sweep() {
    let keys = exports.withLock { Array($0.keys) }
    for key in keys { forget(key) }
    Self.deleteContents(directory, fileManager)
  }

  /// `sweep()`, off the caller's thread.
  public func empty() async {
    await Task.detached(priority: .utility) { self.sweep() }.value
  }

  /// Deletes everything in `exports/` under `directory`, the export directory, at the start of a
  /// process, before it hands out or serves any copy: no timer of the new process tracks what an
  /// earlier one left there. It builds nothing and reads no key. `Application Support/tmp/exports`
  /// for nil.
  public static func emptyAtStart(_ directory: URL? = nil) {
    deleteContents(directory ?? defaultDirectory, .default)
  }

  private static let ttlSeconds = Double(ttl.components.seconds)

  private func timeLeft(_ handedOutAt: Duration) -> Duration {
    max(handedOutAt + Self.ttl - elapsedRealtime(), .zero)
  }

  @discardableResult
  private func forget(_ key: CodeUnitKey) -> Export? {
    let export = exports.withLock { $0.removeValue(forKey: key) }
    export?.timer.cancel()
    return export
  }

  /// The folder, made with its protection and excluded from backups when it is not there.
  private func prepare() throws {
    try fileManager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: Self.fileProtection])
    try directory.excludeFromBackup()
  }

  private func create(_ file: URL) throws -> URL {
    guard
      fileManager.createFile(
        atPath: file.path(percentEncoded: false), contents: nil,
        attributes: [.protectionKey: Self.fileProtection])
    else { throw CocoaError(.fileWriteUnknown) }
    return file
  }

  private func contents() -> [URL] {
    (try? fileManager.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
  }

  /// Deletes `file`, and the folder of its own a document is in.
  public func delete(_ file: URL) {
    let folder = file.deletingLastPathComponent()
    let isDocument = KotlinText.equals(
      folder.deletingLastPathComponent().standardizedFileURL.path,
      directory.standardizedFileURL.path)
    try? fileManager.removeItem(at: isDocument ? folder : file)
  }

  private static func deleteContents(_ directory: URL, _ fileManager: FileManager) {
    let contents =
      (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for item in contents { try? fileManager.removeItem(at: item) }
  }
}

/// The app lock's and the transfer layer's part (`TransferLockCleanup`, `TransferManager`): `sweep()`
/// at the lock, `empty()` after each PIN and at a logout.
extension ExportDirectory: ExportDirectoryCleanup {}
