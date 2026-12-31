import Foundation
import NyxData
import NyxDomain
import NyxSecurity
import NyxTestSupport
import Testing
import os

@testable import FeatureLock
@testable import NyxAppCore
@testable import NyxAttachments

/// What the composition root adds to the backup: the archive that opens the database first, the
/// recovery that does, the document the archive is written into, the file a restore reads, and
/// the hooks that keep a transfer in the foreground. nyx-android's Hilt modules have no tests of
/// their own, so these are iOS's.
@MainActor
@Suite("Backup wiring", .timeLimit(.minutes(1)))
struct BackupWiringTests {
  private struct OpenFailure: Error {}

  /// Counts what happened to it, in order, so a test reads the order of the calls.
  private final class Timeline: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String]())
    func add(_ event: String) { lock.withLock { $0.append(event) } }
    var events: [String] { lock.withLock { $0 } }
  }

  private final class CancellableSink: ArchiveByteSink {
    let timeline: Timeline
    init(_ timeline: Timeline) { self.timeline = timeline }
    func write(_ bytes: UnsafeRawBufferPointer) throws {}
    func close() throws {}
    func cancel() { timeline.add("sink cancelled") }
  }

  private final class CancellableSource: ArchiveByteSource {
    let timeline: Timeline
    init(_ timeline: Timeline) { self.timeline = timeline }
    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int { 0 }
    func cancel() { timeline.add("source cancelled") }
  }

  private final class RecordingRecovery: RestoreRecovery {
    let timeline: Timeline
    let pending: Bool
    init(_ timeline: Timeline, pending: Bool = true) {
      self.timeline = timeline
      self.pending = pending
    }
    func isPending() -> Bool { pending }
    func recover() async throws { timeline.add("recovered") }
  }

  // MARK: - The archive and the recovery open the database first

  @Test("a restore opens the database before the archive reads, and answers what the archive does")
  func restoreOpensTheDatabaseFirst() async {
    let timeline = Timeline()
    let archive = TestBackupArchive()
    archive.onCall = { timeline.add("archive") }
    let wrapped = DatabaseOpeningBackupArchive(
      archive: archive, openDatabase: { timeline.add("open") })

    let result = await wrapped.restore(
      input: CancellableSource(timeline), source: .passphrase("correct horse battery"),
      progress: { _ in })

    #expect(timeline.events == ["open", "archive"])
    #expect(result == .success(TestBackupArchive.summary))
    #expect(archive.passphrase == "correct horse battery")
  }

  @Test("a backup opens the database before the archive writes")
  func createOpensTheDatabaseFirst() async {
    let timeline = Timeline()
    let archive = TestBackupArchive()
    archive.onCall = { timeline.add("archive") }
    let wrapped = DatabaseOpeningBackupArchive(
      archive: archive, openDatabase: { timeline.add("open") })

    let result = await wrapped.create(
      output: CancellableSink(timeline), source: .passphrase("correct horse battery"),
      includeMedia: false, progress: { _ in })

    #expect(timeline.events == ["open", "archive"])
    #expect(result == .success(TestBackupArchive.summary))
    #expect(archive.includeMedia == false)
  }

  @Test("a database that does not open fails the restore as an io failure and closes the file")
  func restoreWithADatabaseThatDoesNotOpen() async {
    let timeline = Timeline()
    let archive = TestBackupArchive()
    let wrapped = DatabaseOpeningBackupArchive(
      archive: archive, openDatabase: { throw OpenFailure() })

    let result = await wrapped.restore(
      input: CancellableSource(timeline), source: .passphrase("correct horse battery"),
      progress: { _ in })

    #expect(result == .failed(.io(cause: "OpenFailure")))
    #expect(archive.calls == 0, "the archive was never asked")
    #expect(timeline.events == ["source cancelled"])
  }

  @Test("a database that does not open fails the backup as an io failure and closes the file")
  func createWithADatabaseThatDoesNotOpen() async {
    let timeline = Timeline()
    let archive = TestBackupArchive()
    let wrapped = DatabaseOpeningBackupArchive(
      archive: archive, openDatabase: { throw OpenFailure() })

    let result = await wrapped.create(
      output: CancellableSink(timeline), source: .passphrase("correct horse battery"),
      includeMedia: true, progress: { _ in })

    #expect(result == .failed(.io(cause: "OpenFailure")))
    #expect(archive.calls == 0)
    #expect(timeline.events == ["sink cancelled"])
  }

  @Test("the recovery opens the database, then undoes the restore")
  func recoveryOpensTheDatabaseFirst() async throws {
    let timeline = Timeline()
    let wrapped = DatabaseOpeningRestoreRecovery(
      recovery: RecordingRecovery(timeline), openDatabase: { timeline.add("open") })

    try await wrapped.recover()

    #expect(timeline.events == ["open", "recovered"])
  }

  @Test("a database that does not open leaves the restore pending for the next unlock")
  func recoveryWithADatabaseThatDoesNotOpen() async {
    let timeline = Timeline()
    let wrapped = DatabaseOpeningRestoreRecovery(
      recovery: RecordingRecovery(timeline), openDatabase: { throw OpenFailure() })

    await #expect(throws: OpenFailure.self) { try await wrapped.recover() }

    #expect(timeline.events.isEmpty)
    #expect(wrapped.isPending(), "the flag is the archive's, and it is still set")
  }

  @Test("the recovery reports the archive's pending flag without opening anything")
  func recoveryAsksThePendingFlag() {
    let timeline = Timeline()
    let idle = DatabaseOpeningRestoreRecovery(
      recovery: RecordingRecovery(timeline, pending: false),
      openDatabase: { timeline.add("open") })

    #expect(!idle.isPending())
    #expect(timeline.events.isEmpty)
  }

  // MARK: - The document a backup is written into

  /// The app's export directory in a folder of its own.
  private final class Exports {
    let folder = TemporaryFolder()
    let directory: ExportDirectory

    init() {
      directory = ExportDirectory(
        directory: folder.url.appending(path: "tmp/exports", directoryHint: .isDirectory),
        clock: TestClock(), wallNow: { Date() }, elapsedRealtime: { .zero })
    }
  }

  private func output(
    _ exports: Exports, present: @escaping @MainActor @Sendable (URL) async -> Bool = { _ in true }
  ) -> ExportedBackupOutput {
    ExportedBackupOutput(
      directory: exports.directory, fileName: "nyx-backup-2026-11-23.nyxb", present: present)
  }

  @Test("the archive is written to a document of the export directory under the offered name")
  func writesADocument() throws {
    let exports = Exports()
    let output = output(exports)

    let sink = try #require(output.open())
    try sink.write(UnsafeRawBufferPointer(start: nil, count: 0))
    let bytes = Array("NYXARCH1".utf8)
    try bytes.withUnsafeBytes { try sink.write($0) }
    try sink.close()

    let document = try #require(
      FileManager.default.enumerator(at: exports.folder.url, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.first { $0.lastPathComponent == "nyx-backup-2026-11-23.nyxb" })
    #expect(try Data(contentsOf: document) == Data(bytes))
  }

  @Test("the picker gets the finished document, and the document is deleted when it is done")
  func deliversThenDeletes() async throws {
    let exports = Exports()
    let seen = OSAllocatedUnfairLock<URL?>(initialState: nil)
    let output = output(exports) { url in
      seen.withLock { $0 = url }
      return FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }
    _ = try #require(output.open())

    let delivered = await output.deliver()

    let document = try #require(seen.withLock { $0 })
    #expect(delivered, "the document existed while the picker was up")
    #expect(document.lastPathComponent == "nyx-backup-2026-11-23.nyxb")
    #expect(!FileManager.default.fileExists(atPath: document.path(percentEncoded: false)))
  }

  @Test("a picker the user cancels answers false and still deletes the document")
  func cancelledPickerDeletes() async throws {
    let exports = Exports()
    let seen = OSAllocatedUnfairLock<URL?>(initialState: nil)
    let output = output(exports) { url in
      seen.withLock { $0 = url }
      return false
    }
    _ = try #require(output.open())

    #expect(await output.deliver() == false)

    let document = try #require(seen.withLock { $0 })
    #expect(!FileManager.default.fileExists(atPath: document.path(percentEncoded: false)))
  }

  @Test("discarding deletes the document, and a document never made delivers nothing")
  func discardDeletes() async throws {
    let exports = Exports()
    let presented = OSAllocatedUnfairLock(initialState: 0)
    let output = output(exports) { _ in
      presented.withLock { $0 += 1 }
      return true
    }
    #expect(await output.deliver() == false, "nothing was opened")

    let sink = try #require(output.open())
    try sink.close()
    output.discard()
    output.discard()

    #expect(await output.deliver() == false, "the document is gone")
    #expect(presented.withLock { $0 } == 0)
    let left = FileManager.default.enumerator(
      at: exports.folder.url, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "nyxb" }
    #expect(left?.isEmpty != false)
  }

  // MARK: - The file a restore reads

  private func file(_ folder: TemporaryFolder, _ bytes: [UInt8]) throws -> URL {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let url = folder.url.appending(path: "picked.nyxb", directoryHint: .notDirectory)
    try Data(bytes).write(to: url)
    return url
  }

  @Test("a file that starts with the archive's magic opens for reading")
  func openAnArchive() throws {
    let folder = TemporaryFolder()
    let url = try file(folder, Array("NYXARCH1".utf8) + [1, 2, 3])

    guard case .opened(let source) = FileBackupInput(url: url).open() else {
      Issue.record("not opened")
      return
    }
    var head = [UInt8](repeating: 0, count: 8)
    let count = try head.withUnsafeMutableBytes { try source.read(into: $0) }
    source.cancel()

    #expect(count == 8 && head == Array("NYXARCH1".utf8))
  }

  @Test("a file that is no archive is refused as one")
  func openANonArchive() throws {
    let folder = TemporaryFolder()
    let url = try file(folder, Array("not an archive at all".utf8))

    guard case .notAnArchive = FileBackupInput(url: url).open() else {
      Issue.record("opened or unavailable")
      return
    }
  }

  @Test("a file that is gone is unavailable")
  func openAMissingFile() {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "nyx-missing-\(UUID().uuidString).nyxb", directoryHint: .notDirectory)

    guard case .unavailable = FileBackupInput(url: url).open() else {
      Issue.record("opened or refused as no archive")
      return
    }
  }

  // MARK: - The hooks and the routing

  @Test("a transfer session holds the foreground from the moment it is made until it ends")
  func sessionsHoldTheForeground() async {
    let foreground = RecordingForeground()
    let sessions = AppContainer.transferSessions(foreground: foreground)

    let sender = sessions.newSender()
    let receiver = sessions.newReceiver()
    #expect(foreground.calls == ["start sending=true", "start sending=false"])

    sender.cancel()
    receiver.cancel()
    #expect(await waitUntil { foreground.calls.filter { $0 == "stop" }.count == 2 })
  }

  @Test("the erased phone is routed to Welcome with the stack cleared")
  func routesToWelcome() async {
    let handler = NavigationHandlerImpl()

    WelcomeRouting(navigationHandler: handler).routeToWelcome()

    var events = handler.navigationEvents.makeAsyncIterator()
    #expect(await events.next() == .navigateAndClearStack(route: Destinations.welcome))
  }

  // MARK: - The container's members

  @Test("the work hold the lock observer reads is the one the screens take")
  func oneWorkHold() throws {
    let container = try ContainerHarness().container

    #expect(container.backupWorkHold === container.backupWorkHold)
    #expect(
      container.appLockObserver.workHold === container.backupWorkHold,
      "the observer defers the lock for the hold the screens take")
    #expect(container.appLockObserver.answeredCallHold === container.answeredCallHold)
    #expect(container.restoreFlowStore === container.restoreFlowStore)
    #expect(container.transferForeground === container.transferForeground)
  }

  @Test("the history a restore records lives in the app's preferences, where a wipe takes it")
  func restoredHistoryIsInTheAppsPreferences() throws {
    // The Keychain of an unsigned test host refuses every item, so the preferences are over a store
    // of memory
    let keychain = MemoryKeychain()
    let container = try ContainerHarness().container
    _ = container.singles.value("securePreferences") { SecurePreferences(keychain: keychain) }

    try container.restoredHistory.set(1_700_000_000_000)

    #expect(
      try UserRestoredHistory(preferences: SecurePreferences(keychain: keychain)).get()
        == 1_700_000_000_000)
    try SecurePreferences(keychain: keychain).clearUserData()
    #expect(try container.restoredHistory.get() == nil)
  }

  @Test("the wipe empties the stores' folders and keeps the note outside them")
  func wipedFolders() throws {
    let harness = try ContainerHarness()
    let names = harness.container.wipedDirectories.map(\.lastPathComponent)
    let root = harness.platform.applicationSupportDirectory

    #expect(names == ["attachments", "tmp", "picks", "directory", "backup_staging"])
    #expect(
      harness.container.wipedDirectories.allSatisfy { $0.deletingLastPathComponent() == root })
    #expect(!names.contains(ErasedNoticeStoreImpl.fileName))
  }

  @Test("closing the stores of a phone that never opened them builds and opens nothing")
  func closingUnopenedStores() async throws {
    let container = try ContainerHarness().container

    await container.closeSessionStores()

    #expect(!container.isSessionOpened, "the database was not even made to be closed")
    #expect(!(await container.naviaManager.isInitialized()))
    for site in KeyGate.Site.allCases {
      #expect(container.keyGate.checkCount(site) == 0, "\(site) asked for a key")
    }
  }

  @Test("the build number is the bundle's CFBundleVersion, and zero when it is not a number")
  func buildNumber() {
    #expect(AppContainer.appVersionCode(from: "412") == 412)
    #expect(AppContainer.appVersionCode(from: "4.1.2") == 0)
    #expect(AppContainer.appVersionCode(from: 412) == 0)
    #expect(AppContainer.appVersionCode(from: nil) == 0)
  }
}
