import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `ExportDirectory` (`docs/protocols/attachments.md`, "On the device"): `tmp/exports/` holds each
/// copy under a random name, and a copy goes 10 minutes after it was handed out on the continuous
/// clock (its timer, which reads that clock again after a deep sleep, and
/// `ExportDirectory.expire()` for whatever a timer missed), when the other app returns
/// (`ExportDirectory.remove(_:)`), at the lock and the next PIN (`ExportDirectory.sweep()`), and at
/// the start of the next process (`ExportDirectory.emptyAtStart(_:)`). The share sheet serves only
/// a copy this process tracks within its 10 minutes (`ExportDirectory.isServable(_:)`). The port of
/// nyx-android's `ExportDirectoryTest`, case for case: a copy is handed out under its file URL,
/// where Android hands out a `content://` URI.
///
/// Time is a `TestClock` the timers wait on; the continuous clock is the test clock plus `slept`,
/// the deep sleep the timers' clock does not count.
@Suite("ExportDirectory", .timeLimit(.minutes(1)))
final class ExportDirectoryTests: Sendable {
  /// The wall clock the directory reads file times by.
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)
  /// The continuous clock at the start of a test.
  private static let boot = Duration.seconds(3_600)
  private static let randomName = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"

  private let folder = TemporaryFolder()
  private let clock = TestClock()
  private let slept = OSAllocatedUnfairLock(initialState: Duration.zero)

  /// `Application Support/tmp`'s stand-in.
  private var tmp: URL { folder.url.appending(path: "tmp", directoryHint: .isDirectory) }
  private var exportDir: URL { tmp.appending(path: "exports", directoryHint: .isDirectory) }

  private func directory(fileManager: FileManager = .default) -> ExportDirectory {
    let clock = clock
    let slept = slept
    return ExportDirectory(
      directory: exportDir, clock: clock, wallNow: { Self.now },
      elapsedRealtime: { Self.boot + clock.now.offset + slept.withLock { $0 } },
      fileManager: fileManager)
  }

  private func sleep(_ duration: Duration) {
    slept.withLock { $0 = duration }
  }

  private func written(_ directory: ExportDirectory, _ fileExtension: String?) throws -> URL {
    let file = try directory.newFile(fileExtension)
    try Data(repeating: 7, count: 16).write(to: file)
    return file
  }

  private func setWritten(_ file: URL, _ date: Date) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private func list(_ url: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
  }

  /// Whether `name` is a random id, then `suffix`.
  private func isRandom(_ name: String, _ suffix: String = "") -> Bool {
    guard let regex = try? Regex(Self.randomName + suffix) else { return false }
    return name.wholeMatch(of: regex) != nil
  }

  /// `file`'s name with an `x` after it, which names no copy.
  private func other(_ file: URL) -> URL {
    file.deletingLastPathComponent().appending(path: file.lastPathComponent + "x")
  }

  @Test("should name each copy at random under tmp exports, with the extension asked for")
  func names() throws {
    let directory = directory()

    let first = try directory.newFile("pdf")
    let second = try directory.newFile("pdf")
    let bare = try directory.newFile(nil)

    #expect(first.deletingLastPathComponent().standardizedFileURL == exportDir.standardizedFileURL)
    #expect(isRandom(first.lastPathComponent, "\\.pdf"))
    #expect(first.lastPathComponent != second.lastPathComponent)
    #expect(isRandom(bare.lastPathComponent))
  }

  @Test(
    "should delete a copy when the other app returns, and nothing for a URI it did not hand out")
  func removeOnReturn() throws {
    // Given
    let directory = directory()
    let file = try written(directory, "pdf")
    let other = try written(directory, "txt")
    directory.track(file, file)
    directory.track(other, other)

    // When
    let unknown = directory.remove(self.other(file))
    let removed = directory.remove(file)

    // Then
    #expect(!unknown)
    #expect(removed)
    #expect(!exists(file))
    #expect(exists(other))
    #expect(!directory.remove(file), "removed twice")
  }

  @Test("should delete a copy 10 minutes after it was written")
  func deletesAfterTtl() async throws {
    // Given
    let directory = directory()
    let file = try written(directory, "pdf")
    directory.track(file, file)
    #expect(await clock.waitForSleepers(1))

    // When - a moment before the 10 minutes
    clock.advance(by: ExportDirectory.ttl - .milliseconds(1))
    #expect(await clock.waitForSleepers(1))

    // Then
    #expect(exists(file))

    // When - the 10 minutes
    clock.advance(by: .milliseconds(2))

    // Then
    #expect(await waitUntil { !self.exists(file) })
    #expect(!directory.remove(file))
  }

  @Test(
    "should delete a copy within one recheck of waking, when the device slept past its 10 minutes")
  func deletesAfterDeepSleep() async throws {
    // Given - a copy handed out a minute ago
    let directory = directory()
    let file = try written(directory, "pdf")
    directory.track(file, file)
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(60))
    #expect(await clock.waitForSleepers(1))

    // When - the device sleeps 10 minutes, which the timers' clock does not count
    sleep(ExportDirectory.ttl)

    // Then - the timer has not run yet
    #expect(exists(file))

    // When - one recheck of awake time
    clock.advance(by: AppConstants.Security.appLockDeadlineRecheck)

    // Then - well before 10 minutes of awake time
    #expect(await waitUntil { !self.exists(file) })
    #expect(!directory.remove(file))
  }

  @Test("should serve a copy it handed out, and none it did not")
  func servesHandedOut() throws {
    // Given - one copy handed out, one written and never handed out, as an earlier process's
    let directory = directory()
    let handedOut = try written(directory, "pdf")
    directory.track(handedOut, handedOut)
    let untracked = try written(directory, "pdf")

    // Then
    #expect(directory.isServable(handedOut))
    #expect(!directory.isServable(untracked))
    #expect(!directory.isServable(other(handedOut)))
    #expect(exists(handedOut) && exists(untracked), "a check deletes nothing in its time")
  }

  @Test("should refuse a copy from its 10 minutes on, and delete it before its timer runs")
  func refusesAtTtl() throws {
    // Given
    let directory = directory()
    let file = try written(directory, "pdf")
    directory.track(file, file)

    // When - a moment before the 10 minutes, all of them asleep
    sleep(ExportDirectory.ttl - .milliseconds(1))

    // Then
    #expect(directory.isServable(file))

    // When - the 10 minutes
    sleep(ExportDirectory.ttl)

    // Then - refused and deleted at once, with no time for its timer
    #expect(!directory.isServable(file))
    #expect(!exists(file))
    #expect(!directory.remove(file), "its tracking stayed")
  }

  @Test("should serve no copy once the other app returned or the lock swept")
  func servesNoneAfterReturnOrSweep() throws {
    // Given
    let directory = directory()
    let finished = try written(directory, "pdf")
    directory.track(finished, finished)
    let swept = try written(directory, "txt")
    directory.track(swept, swept)

    // When
    directory.remove(finished)
    directory.sweep()

    // Then - nor a file that takes a deleted copy's name
    try Data([1]).write(to: finished)
    #expect(!directory.isServable(finished))
    #expect(!directory.isServable(swept))
  }

  @Test(
    "should expire a copy past its 10 minutes on the continuous clock, whatever its write time says"
  )
  func expiresByContinuousClock() async throws {
    // Given - copies whose write times are fresh, as after the wall clock was wound back
    let directory = directory()
    let first = try written(directory, "pdf")
    try setWritten(first, Self.now)
    directory.track(first, first)
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(60))
    let later = try written(directory, "txt")
    try setWritten(later, Self.now)
    directory.track(later, later)

    // When - 10 minutes since the first, asleep, and expire runs before any timer
    sleep(ExportDirectory.ttl - .seconds(60))
    directory.expire()

    // Then
    #expect(!exists(first))
    #expect(!directory.remove(first), "its tracking stayed")
    #expect(exists(later))
    #expect(directory.isServable(later))
  }

  @Test("should empty exports at the start of a process, and nothing outside it")
  func emptyAtStart() throws {
    // Given - what an earlier process left
    try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
    let leftover = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf")
    try Data([1]).write(to: leftover)
    let nested = exportDir.appending(path: "nested", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data([1]).write(to: nested.appending(path: "x"))
    let outside = tmp.appending(path: "image_cache")
    try Data([1]).write(to: outside)

    // When
    ExportDirectory.emptyAtStart(exportDir)

    // Then
    #expect(!exists(leftover))
    #expect(list(exportDir).isEmpty)
    #expect(exists(outside))
  }

  @Test("should empty a start's exports that were never created")
  func emptyAtStartNeverCreated() {
    ExportDirectory.emptyAtStart(exportDir)

    #expect(!exists(exportDir))
  }

  @Test("should stop a copy's timer once the other app returned")
  func stopsTimerOnReturn() async throws {
    // Given - a copy handed out and finished, and a new copy that happens to take its place
    let directory = directory()
    let file = try written(directory, "pdf")
    directory.track(file, file)
    directory.remove(file)
    try Data([1]).write(to: file)
    #expect(await waitUntil { self.clock.sleeperCount == 0 })

    // When
    clock.advance(by: ExportDirectory.ttl + .milliseconds(1))

    // Then - the finished copy's timer deleted nothing
    #expect(clock.sleeperCount == 0)
    #expect(exists(file))
  }

  @Test(
    "should expire every file written 10 minutes ago or longer, tracked or left by an earlier process"
  )
  func expiresByWriteTime() throws {
    // Given
    let directory = directory()
    let old = try written(directory, "pdf")
    try setWritten(old, Self.now.addingTimeInterval(-(10 * 60) - 1))
    directory.track(old, old)
    let leftover = try written(directory, "txt")
    try setWritten(leftover, Self.now.addingTimeInterval(-(10 * 60)))
    let fresh = try written(directory, "jpg")
    try setWritten(fresh, Self.now.addingTimeInterval(-(10 * 60) + 60))

    // When
    directory.expire()

    // Then
    #expect(!exists(old))
    #expect(!exists(leftover))
    #expect(exists(fresh))
    #expect(!directory.remove(old), "its tracking stayed")
  }

  @Test("should sweep everything in exports, tracked or not, and stop the timers")
  func sweep() async throws {
    // Given
    let directory = directory()
    let tracked = try written(directory, "pdf")
    directory.track(tracked, tracked)
    _ = try written(directory, "txt")
    let nested = exportDir.appending(path: "nested", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data([1]).write(to: nested.appending(path: "x"))
    let outside = tmp.appending(path: "image_cache")
    try Data([1]).write(to: outside)

    // When
    directory.sweep()

    // Then
    #expect(list(exportDir).isEmpty)
    #expect(exists(outside), "outside exports/")
    #expect(!directory.remove(tracked))

    // When - the timer's time comes
    try Data([1]).write(to: tracked)
    #expect(await waitUntil { self.clock.sleeperCount == 0 })
    clock.advance(by: ExportDirectory.ttl + .milliseconds(1))

    // Then - the swept copy's timer deleted nothing
    #expect(exists(tracked))
  }

  @Test("should empty exports off the caller's thread as sweep does")
  func empty() async throws {
    let directory = directory()
    let file = try written(directory, "pdf")

    await directory.empty()

    #expect(!exists(file))
  }

  @Test("should sweep a directory that was never created")
  func sweepNeverCreated() {
    directory().sweep()
    directory().expire()

    #expect(!exists(exportDir))
  }

  // MARK: - iOS

  @Test(
    "should create the folder and every file with complete protection, out of backups")
  func protection() throws {
    let recording = RecordingFileManager()
    let directory = directory(fileManager: recording)

    let copy = try directory.newFile("pdf")
    let document = try directory.newDocument(named: "report.pdf")

    let protections = recording.requests.map(\.protection)
    #expect(!protections.isEmpty)
    #expect(protections.allSatisfy { $0 == .complete })
    #expect(ExportDirectory.fileProtection == .complete)
    let paths = Set(recording.requests.map { URL(filePath: $0.path).standardizedFileURL.path })
    #expect(paths.contains(copy.standardizedFileURL.path))
    #expect(paths.contains(document.standardizedFileURL.path))
    #expect(paths.contains(document.deletingLastPathComponent().standardizedFileURL.path))
    let values = try exportDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  @Test("should make a document under its own name in a folder of its own, deleted with it")
  func documents() throws {
    let directory = directory()

    let first = try directory.newDocument(named: "report.pdf")
    let second = try directory.newDocument(named: "report.pdf")

    #expect(first.lastPathComponent == "report.pdf")
    #expect(first != second)
    let folder = first.deletingLastPathComponent()
    #expect(isRandom(folder.lastPathComponent))
    #expect(folder.deletingLastPathComponent().standardizedFileURL == exportDir.standardizedFileURL)

    directory.delete(first)

    #expect(!exists(folder))
    #expect(exists(second))
  }
}
