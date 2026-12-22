import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import UIKit
import os

@testable import NyxAttachments

/// The share sheet's item (`docs/protocols/attachments.md`, "On the device"), the iOS counterpart
/// of the export provider: its copies live in `Application Support/tmp/exports/`, and it hands over
/// a copy only while this process tracks it within its 10 minutes, by every way the share sheet
/// asks for it, with the claimed type and no subject. The port of nyx-android's
/// `ExportFileProviderTest`; its authority case is not portable, as no URI authority exists on iOS
/// (docs/parity.md, Attachments).
@MainActor
@Suite("ExportItemSource")
final class ExportItemSourceTests {
  private static let content = Data((0..<1_000).map { UInt8($0 % 251) })

  private let folder = TemporaryFolder()
  private let clock = TestClock()
  private let slept = OSAllocatedUnfairLock(initialState: Duration.zero)
  /// Made by the first test that asks for it: building one can take seconds on a loaded
  /// simulator, and a test that never shows a share sheet should not spend its time limit on it.
  private lazy var controller = UIActivityViewController(
    activityItems: [], applicationActivities: nil)

  private var tmp: URL { folder.url.appending(path: "tmp", directoryHint: .isDirectory) }
  private var exportDir: URL { tmp.appending(path: "exports", directoryHint: .isDirectory) }

  private func directory() -> ExportDirectory {
    let clock = clock
    let slept = slept
    return ExportDirectory(
      directory: exportDir, clock: clock, wallNow: { Date() },
      elapsedRealtime: { clock.now.offset + slept.withLock { $0 } })
  }

  private func source(_ url: URL, _ directory: ExportDirectory, type: String = "application/pdf")
    -> ExportItemSource
  {
    ExportItemSource(url: url, claimedType: type, directory: directory)
  }

  /// A copy of `content` `directory` handed out, under its URL.
  private func handedOut(_ directory: ExportDirectory) throws -> URL {
    let copy = try directory.newFile("pdf")
    try Self.content.write(to: copy)
    directory.track(copy, copy)
    return copy
  }

  /// Every way the share sheet asks an item for its file, each read whole; nil for none.
  private func opens(_ source: ExportItemSource) -> [(String, Data?)] {
    let activities: [UIActivity.ActivityType?] = [nil, .airDrop, .mail, .message, .print]
    return [("item", source.item().flatMap { try? Data(contentsOf: $0) })]
      + activities.map { activity in
        let item = source.activityViewController(controller, itemForActivityType: activity)
        return (
          "\(activity?.rawValue ?? "none")", (item as? URL).flatMap { try? Data(contentsOf: $0) }
        )
      }
  }

  private func expectRefused(_ source: ExportItemSource) {
    for (how, read) in opens(source) { #expect(read == nil, "\(how)") }
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  // MARK: - Where the copies live

  @Test("should hold one root, tmp exports under Application Support")
  func oneRoot() {
    #expect(
      ExportDirectory.defaultDirectory.standardizedFileURL
        == URL.applicationSupportDirectory.appending(
          path: "tmp/exports", directoryHint: .isDirectory
        )
        .standardizedFileURL)
  }

  @Test("should make a URL for a copy in exports, by its random name")
  func urlByRandomName() throws {
    let directory = directory()
    let copy = try handedOut(directory)

    let placeholder = source(copy, directory).activityViewControllerPlaceholderItem(controller)

    #expect(placeholder as? URL == copy)
    #expect(copy.deletingLastPathComponent().standardizedFileURL == exportDir.standardizedFileURL)
    #expect(copy.lastPathComponent.count == 36 + ".pdf".count)
  }

  @Test("should make no URL for any other file of the app")
  func noOtherFile() throws {
    let directory = directory()
    _ = try handedOut(directory)
    let others = [
      tmp.appending(path: "image_cache/a.jpg"),
      tmp.appending(path: "exports.pdf"),
      exportDir.appending(path: "../escape.pdf"),
      folder.url.appending(path: "no_backup/attachments/a.nyxb"),
      folder.url.appending(path: "no_backup/tmp/recording.mp4"),
      folder.url.appending(path: "db/nyx.db"),
    ]
    for other in others {
      try FileManager.default.createDirectory(
        at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Self.content.write(to: other)

      expectRefused(source(other, directory))
    }
  }

  // MARK: - The copies' lifetime

  @Test("should serve nothing a process that ended handed out, once a new one starts")
  func nothingFromEarlierProcess() throws {
    // Given - a copy the old process handed out, within its 10 minutes when that process ended
    let copy = try handedOut(directory())

    // When - a new process starts and empties exports before it serves anything
    ExportDirectory.emptyAtStart(exportDir)
    let directory = directory()

    // Then
    #expect(!exists(copy), "the start left the copy")
    expectRefused(source(copy, directory))
  }

  @Test("should empty exports at the start of a process, and nothing outside it")
  func emptiedAtStart() throws {
    // Given - what an earlier process left
    let nested = exportDir.appending(path: "nested", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let leftover = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf")
    try Self.content.write(to: leftover)
    try Self.content.write(to: nested.appending(path: "x"))
    let outside = tmp.appending(path: "image_cache")
    try Self.content.write(to: outside)

    // When
    ExportDirectory.emptyAtStart(exportDir)

    // Then
    #expect(!exists(leftover))
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: exportDir.path)) ?? []).isEmpty)
    #expect(exists(outside), "outside exports/")
  }

  @Test("should serve a copy this process handed out, by every way of opening it")
  func servesHandedOut() throws {
    let directory = directory()
    let copy = try handedOut(directory)

    for (how, read) in opens(source(copy, directory)) { #expect(read == Self.content, "\(how)") }
  }

  @Test("should refuse a file this process did not hand out")
  func refusesUntracked() throws {
    // Given - a file in exports/ after the start, which no copy of this process is
    let directory = directory()
    try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
    let file = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf")
    try Self.content.write(to: file)

    expectRefused(source(file, directory))
  }

  @Test(
    "should refuse a copy from its 10 minutes on, though the device slept through them and its timer has not run",
    .timeLimit(.minutes(1))
  )
  func refusesAfterTtl() async throws {
    // Given - the copy's timer asleep on the clock, so it cannot run its own deletion while the
    // item's check runs
    let directory = directory()
    let copy = try handedOut(directory)
    #expect(await clock.waitForSleepers(1))

    // When
    slept.withLock { $0 = ExportDirectory.ttl }

    // Then
    expectRefused(source(copy, directory))
    #expect(!exists(copy))
  }

  @Test("should refuse a copy once its app returned or the lock swept, even under the same name")
  func refusesAfterReturnOrSweep() throws {
    // Given
    let directory = directory()
    let finished = try handedOut(directory)
    let swept = try handedOut(directory)

    // When - and files take the deleted copies' names, so only the item's check refuses them
    directory.remove(finished)
    directory.sweep()
    try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
    try Self.content.write(to: finished)
    try Self.content.write(to: swept)

    // Then
    expectRefused(source(finished, directory))
    expectRefused(source(swept, directory))
  }

  // MARK: - iOS

  @Test("should carry the claimed type as its type identifier, and no subject")
  func typeAndSubject() throws {
    let directory = directory()
    let copy = try handedOut(directory)
    let pdf = source(copy, directory)
    let unknown = source(copy, directory, type: "application/x-nyx-unknown")

    #expect(
      pdf.activityViewController(controller, dataTypeIdentifierForActivityType: nil)
        == "com.adobe.pdf")
    #expect(
      unknown.activityViewController(controller, dataTypeIdentifierForActivityType: .airDrop)
        == "public.data")
    #expect(pdf.activityViewController(controller, subjectForActivityType: .mail) == "")
  }
}
