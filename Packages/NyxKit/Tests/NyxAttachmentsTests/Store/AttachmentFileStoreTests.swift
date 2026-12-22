import Foundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The orphan sweep of `AttachmentFileStore` (`docs/protocols/attachments.md`, "On the device"):
/// every file under `attachments/` that no `attachments` row names and no hold keeps is ciphertext
/// whose key is gone, and goes; every file a row names or a voice draft holds stays, with its
/// `.part`. `tmp/` is emptied at the start of a process, before its first file, and never by the
/// sweep. The port of nyx-android's `AttachmentFileStoreTest`, case for case, then the protection
/// and the backup exclusion the iOS directories get.
@Suite(.timeLimit(.minutes(1)))
final class AttachmentFileStoreTests: Sendable {
  private struct Rows {
    var referenced: [String] = []
    var reads = 0
  }

  let base = TemporaryFolder()
  private let rows = OSAllocatedUnfairLock(initialState: Rows())

  private var databaseReads: Int { rows.withLock { $0.reads } }

  private func reference(_ name: String) {
    rows.withLock { $0.referenced.append(name) }
  }

  private func store(
    _ names: (@Sendable () async throws -> [String])? = nil,
    fileManager: FileManager = .default
  ) -> AttachmentFileStore {
    let rows = rows
    return AttachmentFileStore(
      referencedFileNames: names
        ?? {
          rows.withLock { rows in
            rows.reads += 1
            return rows.referenced
          }
        },
      directory: base.url, fileManager: fileManager)
  }

  private var attachmentsDirectory: URL { base.url.appending(path: "attachments") }
  private var tmpDirectory: URL { base.url.appending(path: "tmp") }

  private func attachmentFile(_ name: String) throws -> URL {
    try FileManager.default.createDirectory(
      at: attachmentsDirectory, withIntermediateDirectories: true)
    let file = attachmentsDirectory.appending(path: name)
    try Data([1, 2, 3]).write(to: file)
    return file
  }

  private func tmpFile(_ path: String) throws -> URL {
    let file = tmpDirectory.appending(path: path)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("plaintext".utf8).write(to: file)
    return file
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private func isFile(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(
      atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) && !isDirectory.boolValue
  }

  private func isDirectory(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(
      atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) && isDirectory.boolValue
  }

  /// The path of `directory`, standardized, without a trailing slash.
  private func directoryPath(_ directory: URL) -> String {
    var path = directory.standardizedFileURL.path(percentEncoded: false)
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    return path
  }

  private func write(_ url: URL) throws -> URL {
    try Data("plaintext".utf8).write(to: url)
    return url
  }

  @Test("should delete every file no row names and keep the ones a row names")
  func sweepsOrphans() async throws {
    // Given one file a row names, its resumable download, and three files nothing names
    let kept = try attachmentFile("kept.nyxb")
    let keptPart = try attachmentFile("kept.nyxb.part")
    let orphan = try attachmentFile("orphan.nyxb")
    let orphanPart = try attachmentFile("orphan.nyxb.part")
    let stray = try attachmentFile("stray")
    reference("kept.nyxb")

    // When
    let deleted = try await store().sweepOrphanedFiles()

    // Then
    #expect(deleted == 3)
    #expect(isFile(kept))
    #expect(isFile(keptPart))
    #expect(!exists(orphan))
    #expect(!exists(orphanPart))
    #expect(!exists(stray))
  }

  @Test("should leave tmp alone at the sweep, where a voice note can be being recorded")
  func sweepLeavesTmp() async throws {
    // Given - a recording under way as the PIN's first sweep comes, and an orphan
    let store = store()
    let recording = try write(try store.newTmpFile())
    let orphan = try attachmentFile("orphan.nyxb")

    // When
    _ = try await store.sweepOrphanedFiles()

    // Then
    #expect(isFile(recording))
    #expect(!exists(orphan))
  }

  @Test("should empty tmp at the start, reading no row")
  func emptiesTmpAtStart() async throws {
    // Given - plaintext a crash left in tmp
    let leftover = try tmpFile("voice.m4a")
    let nested = try tmpFile("camera/raw.mp4")

    // When
    await store().emptyTmpAtStart()

    // Then
    #expect(!exists(leftover))
    #expect(!exists(nested))
    #expect(isDirectory(tmpDirectory), "tmp itself stays for the next preparation")
    #expect(databaseReads == 0)
  }

  @Test(
    "should empty tmp at its first file when the start has not yet, and never again after")
  func emptiesTmpOnce() async throws {
    // Given - a leftover, and a recording that starts before the start's emptying runs
    let leftover = try tmpFile("voice.m4a")
    let store = store()
    let recording = try write(try store.newTmpFile())
    #expect(!exists(leftover), "the first file empties tmp")

    // When - the start's emptying comes late, and a second recording starts
    await store.emptyTmpAtStart()
    let second = try write(try store.newTmpFile())
    await store.emptyTmpAtStart()

    // Then - neither recording of this process goes
    #expect(isFile(recording))
    #expect(isFile(second))
  }

  @Test(
    "should give a transcode its own file under tmp, emptied first like a recording's, and emptied at the lock"
  )
  func transcodeFile() async throws {
    // Given - a leftover of a crashed transcode
    let leftover = try tmpFile("crashed.mp4")
    let store = store()

    // When
    let transcoding = try write(try store.newTmpVideoFile())
    let recording = try store.newTmpFile()

    // Then - a fresh MP4 name under tmp/, after the leftover went
    #expect(!exists(leftover))
    #expect(
      transcoding.deletingLastPathComponent().standardizedFileURL
        == tmpDirectory.standardizedFileURL)
    #expect(transcoding.lastPathComponent.hasSuffix(".mp4"))
    #expect(transcoding.lastPathComponent != recording.lastPathComponent)

    // When - the lock comes
    await store.emptyTmp()

    // Then
    #expect(!exists(transcoding))
    #expect(databaseReads == 0)
  }

  @Test("should leave a held file to its writer, also after the lock arms the sweep")
  func heldFile() async throws {
    // Given - a PIN's sweep, then a voice draft no row names yet, held, and an orphan
    let store = store()
    _ = try await store.sweepOrphanedFiles()
    store.hold("draft.nyxb")
    let draft = try attachmentFile("draft.nyxb")
    let draftPart = try attachmentFile("draft.nyxb.part")
    let orphan = try attachmentFile("orphan.nyxb")
    store.armNextSweep()

    // When
    let deleted = try await store.sweepOrphanedFiles()

    // Then
    #expect(deleted == 1)
    #expect(isFile(draft))
    #expect(isFile(draftPart))
    #expect(!exists(orphan))
  }

  @Test(
    "should leave a file whose row is stored and hold ended while the sweep reads the rows")
  func holdEndsDuringRead() async throws {
    // Given - a draft being sent: its row is stored too late for the sweep's read to see it,
    // and its hold ends during that read
    let late = OSAllocatedUnfairLock<AttachmentFileStore?>(initialState: nil)
    let store = store({
      late.withLock { $0 }?.release("draft.nyxb")
      return []
    })
    late.withLock { $0 = store }
    store.hold("draft.nyxb")
    let draft = try attachmentFile("draft.nyxb")

    // When
    let deleted = try await store.sweepOrphanedFiles()

    // Then - the holds were read before the rows, so it was still held
    #expect(deleted == 0)
    #expect(isFile(draft))
    late.withLock { $0 = nil }
  }

  @Test("should sweep a file once its hold is released")
  func releasedHold() async throws {
    // Given - a hold that ended while its file stayed
    let store = store()
    store.hold("draft.nyxb")
    let draft = try attachmentFile("draft.nyxb")
    store.release("draft.nyxb")

    // When
    let deleted = try await store.sweepOrphanedFiles()

    // Then
    #expect(deleted == 1)
    #expect(!exists(draft))
  }

  @Test("should sweep once per process")
  func sweepsOnce() async throws {
    // Given a store that has swept already
    let store = store()
    _ = try await store.sweepOrphanedFiles()

    // When a file appears that no row names yet, and the next PIN asks for a sweep again
    let draft = try attachmentFile("voice-draft.nyxb")
    let deleted = try await store.sweepOrphanedFiles()

    // Then the second call leaves it alone
    #expect(deleted == 0)
    #expect(isFile(draft))
  }

  @Test("should sweep again after the lock arms it, reading nothing at the lock")
  func armedSweep() async throws {
    // Given a store that swept at the PIN, then a voice draft the lock drops
    let store = store()
    _ = try await store.sweepOrphanedFiles()
    let draft = try attachmentFile("voice-draft.nyxb")
    _ = try attachmentFile("kept.nyxb")
    reference("kept.nyxb")
    let readsBefore = databaseReads

    // When - the lock arms the next sweep
    store.armNextSweep()

    // Then - nothing read, nothing deleted
    #expect(databaseReads == readsBefore)
    #expect(isFile(draft))

    // When - the next PIN
    let deleted = try await store.sweepOrphanedFiles()

    // Then - it sweeps, though this process swept before, and only once
    #expect(deleted == 1)
    #expect(!exists(draft))
    #expect(isFile(attachmentsDirectory.appending(path: "kept.nyxb")))
    _ = try attachmentFile("another-draft.nyxb")
    #expect(try await store.sweepOrphanedFiles() == 0)
  }

  @Test("should tell this device's own copy from a picked URI in an item's source")
  func localFileNames() {
    #expect(AttachmentFileStore.isLocalFileName("1f0c2b9e-7d3a-4e8b-9c11-2a6f4d5e8b70.nyxb"))
    for source in [
      "content://com.example.documents/document/42", "content:x", "a/b.nyxb", "", ".", "..",
    ] {
      #expect(!AttachmentFileStore.isLocalFileName(source), "\(source)")
    }
  }

  @Test("should say whether a file is there under its name only")
  func existsByName() async throws {
    // Given
    _ = try attachmentFile("kept.nyxb")
    let store = store()

    // When / Then
    #expect(await store.exists("kept.nyxb"))
    #expect(!(await store.exists("gone.nyxb")))
    #expect(!(await store.exists("../kept.nyxb")))
  }

  @Test("should not read the database when there is no attachment file")
  func noFilesNoRead() async throws {
    // When
    let deleted = try await store().sweepOrphanedFiles()

    // Then
    #expect(deleted == 0)
    #expect(databaseReads == 0)
  }

  @Test("should delete nothing and sweep again later when the database read fails")
  func failedRead() async throws {
    // Given a read that fails the first time
    let file = try attachmentFile("kept.nyxb")
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let store = store({
      let attempt = attempts.withLock { attempts in
        attempts += 1
        return attempts
      }
      if attempt == 1 { throw TestFailure("database unavailable") }
      return ["kept.nyxb"]
    })

    // When
    await #expect(throws: TestFailure.self) { try await store.sweepOrphanedFiles() }

    // Then nothing went, and the next call still sweeps
    #expect(isFile(file))
    #expect(try await store.sweepOrphanedFiles() == 0)
    #expect(attempts.withLock { $0 } == 2)
    #expect(isFile(file))
  }

  @Test("should delete nothing and sweep again later when the sweep is cancelled")
  func cancelledSweep() async throws {
    // Given a sweep whose database read is still running when the app locks
    let orphan = try attachmentFile("orphan.nyxb")
    let reading = TestGate()
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let store = store({
      let attempt = attempts.withLock { attempts in
        attempts += 1
        return attempts
      }
      if attempt == 1 {
        reading.open()
        try await awaitCancellation()
      }
      return []
    })
    let sweep = Task { try await store.sweepOrphanedFiles() }
    try await reading.wait()

    // When
    sweep.cancel()
    _ = await sweep.result

    // Then nothing went, and the next call still sweeps
    #expect(isFile(orphan))
    #expect(try await store.sweepOrphanedFiles() == 1)
    #expect(!exists(orphan))
  }

  @Test("should copy a finished file under a fresh held name, and refuse a missing file or a path")
  func copiesAFile() async throws {
    let source = try attachmentFile("a.nyxb")
    let store = store()

    let copy = try #require(await store.copyOf("a.nyxb"))

    #expect(copy != "a.nyxb")
    #expect(try Data(contentsOf: attachmentsDirectory.appending(path: copy)) == Data([1, 2, 3]))
    #expect(exists(source))
    // Held, so the orphan sweep leaves it to its caller until it is released
    _ = try await store.sweepOrphanedFiles()
    #expect(exists(attachmentsDirectory.appending(path: copy)))
    #expect(await store.copyOf("missing.nyxb") == nil)
    #expect(await store.copyOf("../a.nyxb") == nil)
  }

  @Test("should name files with a random local id and never reuse one")
  func localNames() throws {
    // When
    let store = store()
    let first = store.newLocalFileName()
    let second = store.newLocalFileName()

    // Then
    #expect(first.wholeMatch(of: /[0-9a-f-]{36}\.nyxb/) != nil, "\(first)")
    #expect(first != second)
    #expect(
      try store.fileFor(first).standardizedFileURL
        == attachmentsDirectory.appending(path: first).standardizedFileURL)
  }

  @Test("should refuse a name that leaves the attachments directory")
  func refusesEscapes() {
    let store = store()

    for name in ["../escape.nyxb", "a/b.nyxb", "", ".", ".."] {
      #expect(throws: LocalFileNameError.self, "\(name)") { try store.fileFor(name) }
    }
  }

  // MARK: - iOS: protection and backups

  @Test(
    "gives attachments/ until-first-unlock and tmp/ unless-open protection and excludes them from backups"
  )
  func protectsDirectories() throws {
    let fileManager = RecordingFileManager()
    let store = store(fileManager: fileManager)

    let localFile = try store.fileFor(store.newLocalFileName())
    _ = try store.fileFor(store.newLocalFileName())
    let recording = try store.newTmpFile()

    let attachments = directoryPath(localFile.deletingLastPathComponent())
    let tmp = directoryPath(recording.deletingLastPathComponent())
    #expect(
      fileManager.requests.map { directoryPath(URL(filePath: $0.path)) }
        == [attachments, attachments, tmp, tmp])
    #expect(
      fileManager.requests.map(\.protection) == [
        .completeUntilFirstUserAuthentication, .completeUntilFirstUserAuthentication,
        .completeUnlessOpen, .completeUnlessOpen,
      ])
    #expect(AttachmentFileStore.tmpProtection == .completeUnlessOpen)
    for directory in [attachmentsDirectory, tmpDirectory] {
      let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
      #expect(values.isExcludedFromBackup == true, "\(directory.lastPathComponent)")
    }
  }

  @Test("the deletes skip a name that is not a single path segment, and take the .part too")
  func deletesFiles() async throws {
    let kept = try attachmentFile("kept.nyxb")
    let gone = try attachmentFile("gone.nyxb")
    let gonePart = try attachmentFile("gone.nyxb.part")
    let outside = base.url.appending(path: "outside.nyxb")
    try Data([1]).write(to: outside)

    await store().deleteFiles(["gone.nyxb", "../outside.nyxb", ""])

    #expect(isFile(kept))
    #expect(!exists(gone))
    #expect(!exists(gonePart))
    #expect(isFile(outside))
  }
}
