import Foundation
import NyxFoundation
import NyxPersistence
import os

/// Where attachment files live on the device, and the sweep that deletes the ones nothing owns
/// (`docs/protocols/attachments.md`, "On the device").
///
/// - `Application Support/attachments/<local uuid>.nyxb`: the ciphertext of an item, exactly as it
///   goes on the wire, named by a random local id and never by the blob id or the name the user
///   picked. A download in progress is `<name>.part` until it is verified. The item's
///   `attachments` row names the file in `local_file`; an item encrypted again from this device's
///   own copy of another names that copy in `source_uri` until it is encrypted
///   (`isLocalFileName(_:)`).
/// - `Application Support/tmp/`: plaintext of a voice note or a video while it is being recorded
///   or prepared (`newTmpFile()`): the in-app camera's raw recording until its item is encrypted,
///   and a transcoder's output until it is encrypted. It is emptied at every start
///   (`emptyTmpAtStart()`), at the app lock and at a logout (`emptyTmp()`), never by the sweep.
///
/// Both directories are excluded from backups, as Android's `noBackupFilesDir` is from Auto
/// Backup. `attachments/` holds ciphertext and gets `completeUntilFirstUserAuthentication` file
/// protection, which its files take: a transfer can go on in the background while the device is
/// locked, once it was unlocked after its start. `tmp/` holds plaintext and gets
/// `completeUnlessOpen`: a recording that is open when the device locks goes on, and once it is
/// locked no file there can be opened again, so plaintext does not sit readable from the first
/// unlock to the next reboot. Neither is the `complete` class `docs/protocols/attachments.md` names
/// for iOS, which would fail every open of an attachment while the device is locked
/// (docs/parity.md, Attachment files). They get theirs whenever this store creates a directory, and
/// again once per process before its first file. The database is reached through a closure, so
/// building this class opens neither SQLCipher nor anything else; only the sweep reads it.
///
/// A writer names its file in the row before it creates the file, or, for a file no row names yet
/// (a voice draft), holds its name in memory (`hold(_:)`) before it creates the file and until a
/// row names it. So the sweep never mistakes a file of a live item or of a draft for an orphan.
///
/// Names are compared code unit for code unit, as Kotlin compares them.
public final class AttachmentFileStore: Sendable {
  private static let attachmentsDirectory = "attachments"
  private static let tmpDirectory = "tmp"
  private static let ciphertextExtension = ".nyxb"
  private static let partialExtension = ".part"
  private static let voiceExtension = ".m4a"
  private static let videoExtension = ".mp4"

  /// The protection of `attachments/` and of every file created in it.
  static let fileProtection = FileProtectionType.completeUntilFirstUserAuthentication

  /// The protection of `tmp/` and of every file created in it: plaintext.
  static let tmpProtection = FileProtectionType.completeUnlessOpen

  private struct State {
    /// Set by the first sweep of this process; see `sweepOrphanedFiles()`.
    var swept = false
    /// The names under `attachments/` the sweep leaves alone though no row names them; see
    /// `hold(_:)`.
    var held: Set<CodeUnits> = []
    /// Whether `attachments/` got its protection and backup exclusion in this process.
    var attachmentsPrepared = false
  }

  private let referencedFileNames: @Sendable () async throws -> [String]
  private let attachmentsDir: URL
  private let tmpDir: URL
  // FileManager's methods are safe to call from any thread; Foundation does not mark it Sendable
  nonisolated(unsafe) private let fileManager: FileManager
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Whether this process has emptied `tmp/` once (`emptyTmpAtStart()`). A lock of its own, held
  /// while `tmp/` is emptied, so a first file waits for the emptying: Kotlin's
  /// `synchronized(tmpStart)`.
  private let tmpEmptiedAtStart = OSAllocatedUnfairLock(initialState: false)

  /// The app's store, under the app's Application Support directory, reading the names the
  /// `attachments` rows hold from `attachmentStore`, which is called by the sweep only.
  public convenience init(attachmentStore: @escaping @Sendable () throws -> AttachmentStore) {
    self.init(
      referencedFileNames: { try await attachmentStore().getLocalFileNames() },
      directory: URL.applicationSupportDirectory)
  }

  /// A store under `directory`, which tests point at a folder of their own, reading the names
  /// rows hold with `referencedFileNames`.
  init(
    referencedFileNames: @escaping @Sendable () async throws -> [String],
    directory: URL,
    fileManager: FileManager = .default
  ) {
    self.referencedFileNames = referencedFileNames
    attachmentsDir = directory.appending(
      path: Self.attachmentsDirectory, directoryHint: .isDirectory)
    tmpDir = directory.appending(path: Self.tmpDirectory, directoryHint: .isDirectory)
    self.fileManager = fileManager
  }

  /// A fresh file name for a new item's ciphertext: `<random UUID>.nyxb`, in lower case, as
  /// Java writes a UUID.
  public func newLocalFileName() -> String {
    UUID().uuidString.lowercased() + Self.ciphertextExtension
  }

  /// A fresh file under `tmp/`, for the plaintext of a voice note being recorded, or of a
  /// video being transcoded (`newTmpVideoFile()`); `tmp/` is created when it is missing. Every
  /// writer of `tmp/` takes its file from here. The first call of a process empties `tmp/` first,
  /// unless `emptyTmpAtStart()` did already, so that emptying never deletes a file of this
  /// process. The file itself is not created. Call it off the main thread: it touches the disk.
  ///
  /// - Throws: what the file system throws when it cannot create `tmp/` or protect it.
  public func newTmpFile() throws -> URL {
    try newTmp(Self.voiceExtension)
  }

  /// A fresh file under `tmp/` for a video being recorded by the in-app camera or transcoded
  ///, as `newTmpFile()` makes one.
  ///
  /// - Throws: what the file system throws when it cannot create `tmp/` or protect it.
  public func newTmpVideoFile() throws -> URL {
    try newTmp(Self.videoExtension)
  }

  private func newTmp(_ fileExtension: String) throws -> URL {
    emptyTmpOnce()
    try prepare(tmpDir, protection: Self.tmpProtection)
    return tmpDir.appending(
      path: UUID().uuidString.lowercased() + fileExtension, directoryHint: .notDirectory)
  }

  /// Keeps the sweep away from `localFile`, a name under `attachments/` that no row names yet: a
  /// voice draft's. The writer holds the name before it creates the file and
  /// `release(_:)`s it once a row names the file, or once the file is gone. A hold lives in memory
  /// only, so it ends with the process, and the app lock, which discards every draft, ends each
  /// one.
  public func hold(_ localFile: String) {
    state.withLock { _ = $0.held.insert(CodeUnits(localFile)) }
  }

  /// Ends the `hold(_:)` on `localFile`: a row names the file now, or it is gone.
  public func release(_ localFile: String) {
    state.withLock { _ = $0.held.remove(CodeUnits(localFile)) }
  }

  /// The file `localFile` names under `attachments/`, which gets its protection and its backup
  /// exclusion first, once per process.
  ///
  /// - Throws: `LocalFileNameError` for a name that is not a single path segment; what the file
  ///   system throws when it cannot create `attachments/` or protect it.
  public func fileFor(_ localFile: String) throws -> URL {
    guard Self.isSingleSegment(localFile) else { throw LocalFileNameError() }
    try prepareAttachmentsOnce()
    return attachmentsDir.appending(path: localFile, directoryHint: .notDirectory)
  }

  /// The `.part` of `localFile`: a download in progress, until it is verified and renamed to
  /// `fileFor(_:)`.
  ///
  /// - Throws: as `fileFor(_:)` does.
  public func partialFileFor(_ localFile: String) throws -> URL {
    try fileFor(localFile + Self.partialExtension)
  }

  /// Whether the file `localFile` names under `attachments/` is there; a name that is not a
  /// single path segment names none.
  public func exists(_ localFile: String) async -> Bool {
    guard Self.isSingleSegment(localFile) else { return false }
    return isFile(attachmentsDir.appending(path: localFile, directoryHint: .notDirectory))
  }

  /// Empties `tmp/`, the plaintext of preparations in progress, as the app lock does. It
  /// reads no row.
  public func emptyTmp() async {
    deleteTmpContents()
  }

  /// Empties `tmp/` at the start of a process: the plaintext a crash, a
  /// kill or a dead battery left of a recording or a preparation. It reads no row and opens no
  /// key, so the app calls it before any PIN. It empties `tmp/` once per process, and not at all
  /// once `newTmpFile()` did, so a file this process is writing never goes.
  public func emptyTmpAtStart() async {
    emptyTmpOnce()
  }

  private func emptyTmpOnce() {
    tmpEmptiedAtStart.withLock { emptied in
      if emptied { return }
      emptied = true
      deleteTmpContents()
    }
  }

  private func deleteTmpContents() {
    for file in contents(of: tmpDir) { try? fileManager.removeItem(at: file) }
  }

  /// Deletes the files `localFiles` name under `attachments/`, and their `.part`, after the rows
  /// that named them are gone. A name that is not a single path segment is skipped.
  public func deleteFiles(_ localFiles: some Collection<String>) async {
    for name in localFiles where Self.isSingleSegment(name) {
      let file = attachmentsDir.appending(path: name, directoryHint: .notDirectory)
      try? fileManager.removeItem(at: file)
      try? fileManager.removeItem(
        at: attachmentsDir.appending(
          path: name + Self.partialExtension, directoryHint: .notDirectory))
    }
  }

  /// Copies the finished file `localFile` names to a new file under a fresh name, and returns the
  /// new name; nil when `localFile` is not there, is not a single path segment or cannot be read
  /// or written, in which case no file is left. The copy is `hold(_:)`en: the caller `release(_:)`s
  /// it once a row names it, or deletes it (`deleteFiles(_:)`) when none will. A message forwarded
  /// takes a copy of each item's ciphertext this way, because encrypting an item again deletes the
  /// file it reads and the original belongs to the message it came from.
  public func copyOf(_ localFile: String) async -> String? {
    guard Self.isSingleSegment(localFile), let source = try? fileFor(localFile) else { return nil }
    let name = newLocalFileName()
    hold(name)
    guard let target = try? fileFor(name), isFile(source) else {
      release(name)
      return nil
    }
    do {
      try fileManager.copyItem(at: source, to: target)
    } catch {
      try? fileManager.removeItem(at: target)
      release(name)
      return nil
    }
    return name
  }

  /// The bytes of every file under `attachments/`, finished or `.part`, as they are on disk.
  public func attachmentsBytes() async -> Int64 {
    contents(of: attachmentsDir).reduce(into: Int64(0)) { total, file in
      total &+= fileLength(file)
    }
  }

  /// The bytes under `tmp/`, the plaintext of preparations in progress.
  public func tmpBytes() async -> Int64 {
    var total: Int64 = 0
    let walk = fileManager.enumerator(at: tmpDir, includingPropertiesForKeys: nil)
    while let file = walk?.nextObject() as? URL { total &+= fileLength(file) }
    return total
  }

  /// The bytes the file `localFile` names holds on disk, and its `.part`; 0 for a file that is not
  /// there and for a name that is not a single path segment.
  public func sizeOf(_ localFile: String) async -> Int64 {
    guard Self.isSingleSegment(localFile) else { return 0 }
    let file = attachmentsDir.appending(path: localFile, directoryHint: .notDirectory)
    let partial = attachmentsDir.appending(
      path: localFile + Self.partialExtension, directoryHint: .notDirectory)
    return fileLength(file) &+ fileLength(partial)
  }

  /// Deletes every file under `attachments/` whose name, or whose name without `.part`, no row
  /// references and no `hold(_:)` keeps. Such a file is ciphertext whose key is gone: left by a
  /// crash, a voice draft of a process that died (its key lived in memory only), or a downgrade
  /// that recreated the database.
  ///
  /// The transfer layer calls it after each PIN, once the session is usable; it reads the
  /// database. The first call in a process sweeps, and so do the first call after a sweep that
  /// threw or was cancelled and the first after `armNextSweep()`; every other call returns 0 at
  /// once, because by then a preparation of this process can own a file no row names yet.
  ///
  /// `tmp/` is left alone: the PIN's sweep runs once Navia is open, by when a voice note can be
  /// being recorded into `tmp/`. The start and the app lock empty it instead.
  ///
  /// The files are listed, then the holds are read, then the rows: a file listed is either still
  /// held when the holds are read, or named by a row stored before its hold ended. The rows are
  /// read before anything is deleted, so a failed or cancelled read deletes nothing and lets the
  /// next call sweep again. With no attachment file at all, the database is not read.
  ///
  /// - Returns: how many files it deleted.
  /// - Throws: what reading the rows throws, `CancellationError` included.
  public func sweepOrphanedFiles() async throws -> Int {
    let first = state.withLock { state in
      defer { state.swept = true }
      return !state.swept
    }
    guard first else { return 0 }
    do {
      let files = contents(of: attachmentsDir)
      if files.isEmpty { return 0 }

      var kept = state.withLock { $0.held }
      kept.formUnion(try await referencedFileNames().map(CodeUnits.init))
      try Task.checkCancellation()
      let partial = Array(Self.partialExtension.utf16)
      return files.count { file in
        // Kotlin's removeSuffix(".part")
        var name = Array(file.lastPathComponent.utf16)
        if name.count >= partial.count
          && name[(name.count - partial.count)...].elementsEqual(partial)
        {
          name.removeLast(partial.count)
        }
        return !kept.contains(CodeUnits(name)) && (try? fileManager.removeItem(at: file)) != nil
      }
    } catch {
      state.withLock { $0.swept = false }
      throw error
    }
  }

  /// Lets the next `sweepOrphanedFiles()` sweep, whether or not this process swept already. It
  /// reads no row and touches no file. The app lock calls it, once the transfers and the
  /// preparations have stopped and the voice drafts are discarded: from then on every file no row
  /// names is an orphan, and the next PIN's sweep, once the session is usable, deletes it.
  public func armNextSweep() {
    state.withLock { $0.swept = false }
  }

  /// Whether `source`, an item's `source_uri`, names a file under `attachments/` rather than a
  /// picked URI: this device's own copy of an item, which an item of a message sent again past
  /// its replay window is encrypted again from. A file name has no scheme, so no `:`, and
  /// is a single path segment; `AttachmentStore` tells them apart by the `:` as well.
  public static func isLocalFileName(_ source: String) -> Bool {
    !source.utf16.contains(UInt16(UInt8(ascii: ":"))) && isSingleSegment(source)
  }

  private static func isSingleSegment(_ name: String) -> Bool {
    let units = Array(name.utf16)
    return !units.isEmpty && units != Array(".".utf16) && units != Array("..".utf16)
      && !units.contains(UInt16(UInt8(ascii: "/")))
      && !units.contains(UInt16(UInt8(ascii: "\\")))
  }

  /// What `directory` holds, or nothing when it is missing or cannot be listed: `listFiles()`.
  private func contents(of directory: URL) -> [URL] {
    (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
  }

  private func isFile(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return fileManager.fileExists(
      atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }

  /// The length of the file at `url`, or 0 for a directory, a missing file or a file whose
  /// attributes cannot be read: Kotlin's `if (file.isFile) file.length() else 0L`.
  private func fileLength(_ url: URL) -> Int64 {
    guard isFile(url),
      let size = try? fileManager.attributesOfItem(atPath: url.path(percentEncoded: false))[.size]
        as? NSNumber
    else { return 0 }
    return size.int64Value
  }

  /// Prepares `attachments/` unless it was in this process; a failure is tried again next time.
  private func prepareAttachmentsOnce() throws {
    if state.withLock({ $0.attachmentsPrepared }) { return }
    try prepare(attachmentsDir, protection: Self.fileProtection)
    state.withLock { $0.attachmentsPrepared = true }
  }

  /// Creates `directory` when there is none, and gives it the file protection, which the files
  /// created in it later take, and the backup exclusion.
  private func prepare(_ directory: URL, protection: FileProtectionType) throws {
    try fileManager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: protection])
    try fileManager.setAttributes(
      [.protectionKey: protection], ofItemAtPath: directory.path(percentEncoded: false))
    try directory.excludeFromBackup()
  }
}

/// A name `AttachmentFileStore` was given that is not a single path segment, so names no file
/// under `attachments/`: Kotlin's `IllegalArgumentException("Not a local attachment file name")`.
public struct LocalFileNameError: Error, Equatable, Sendable, CustomStringConvertible {
  public init() {}

  public var description: String { "Not a local attachment file name" }
}

/// A text as its UTF-16 code units, for a set that compares names as Kotlin's `HashSet<String>`
/// does.
private struct CodeUnits: Hashable {
  let units: [UInt16]

  init(_ text: String) {
    units = Array(text.utf16)
  }

  init(_ units: [UInt16]) {
    self.units = units
  }
}

/// The store is what the media pipeline writes through: `CameraVideos`, `VoiceRecorder` and
/// `VoiceDrafts` take it as their `MediaFileStore`.
extension AttachmentFileStore: MediaFileStore {}
