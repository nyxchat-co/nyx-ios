import Foundation
import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxShareCore

/// `ShareInbox` over a temporary directory and a clock that moves when told to: the staging and
/// the claim, the lifetime of a batch, and every rule the app holds a manifest to.
@Suite
struct ShareInboxTests {
  private let folder = TemporaryFolder("ShareInboxTests")
  private let clock = ManualClock(wallMillis: 1_800_000_000_000)
  private let inbox: ShareInbox

  init() {
    inbox = ShareInbox(baseDirectory: folder.url.appending(path: "base"), clock: clock)
  }

  // MARK: - Sources

  private var sources: URL { folder.url.appending(path: "sources", directoryHint: .isDirectory) }

  /// A file of `bytes` under the sources directory.
  @discardableResult
  private func source(_ name: String, _ bytes: Data = Data("bytes".utf8)) throws -> URL {
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    let url = sources.appending(path: name, directoryHint: .notDirectory)
    try bytes.write(to: url)
    return url
  }

  private func shareRoot() -> URL {
    folder.url.appending(path: "base/share", directoryHint: .isDirectory)
  }

  private func names(_ directory: String) -> [String] {
    let url = shareRoot().appending(path: directory, directoryHint: .isDirectory)
    return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
  }

  /// A batch of `directory` ("inbox", "staging", "claiming") made by hand, as another process
  /// could have left it.
  @discardableResult
  private func plant(
    in directory: String, age: Duration = .zero, manifest: Data? = nil,
    files: [String: Data] = [:]
  ) throws -> URL {
    let millis = clock.currentTimeMillis - age.wholeMilliseconds
    let batch = shareRoot().appending(path: directory, directoryHint: .isDirectory)
      .appending(path: "\(millis)-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
    for (name, data) in files { try data.write(to: batch.appending(path: name)) }
    if let manifest { try manifest.write(to: batch.appending(path: "manifest.json")) }
    return batch
  }

  private func manifestData(
    version: Int = 1, text: String? = nil, items: [[String: Any]] = []
  ) throws -> Data {
    var object: [String: Any] = ["version": version, "items": items]
    if let text { object["text"] = text }
    return try JSONSerialization.data(withJSONObject: object)
  }

  private func item(_ file: String, route: String = "document") -> [String: Any] {
    ["file": file, "route": route]
  }

  // MARK: - Staging and the claim

  @Test("a staged batch is claimed once, with its text, routes, names and bytes")
  func claimedOnce() throws {
    let photo = try source("photo.JPG", Data("photo".utf8))
    let report = try source("report.pdf", Data("report".utf8))

    try inbox.stage(
      text: "look",
      files: [
        .init(file: photo, route: .media, name: "Holiday.jpg", mediaType: "image/jpeg"),
        .init(file: report, route: .document, name: nil, mediaType: "application/pdf"),
      ])

    let share = try #require(inbox.claim())
    #expect(share.text == "look")
    #expect(share.items.map(\.route) == [.media, .document])
    #expect(share.items.map(\.name) == ["Holiday.jpg", nil])
    #expect(share.items.map(\.mediaType) == ["image/jpeg", "application/pdf"])
    #expect(share.items.map { $0.file.lastPathComponent } == ["0.jpg", "1.pdf"])
    #expect(try Data(contentsOf: share.items[0].file) == Data("photo".utf8))
    #expect(try Data(contentsOf: share.items[1].file) == Data("report".utf8))
    #expect(names("inbox").isEmpty, "the claim took the batch")
    #expect(inbox.claim() == nil, "a second claim finds nothing")

    inbox.finish(share)
    #expect(names("claiming").isEmpty)
    #expect(try Data(contentsOf: photo) == Data("photo".utf8), "the sender's file is left alone")
  }

  @Test("a share of text alone is a share")
  func textAlone() throws {
    try inbox.stage(text: "https://example.com", files: [])

    let share = try #require(inbox.claim())
    #expect(share.text == "https://example.com")
    #expect(share.items.isEmpty)
  }

  @Test("a batch with neither text nor file is not published")
  func emptyBatch() throws {
    let batch = try inbox.beginBatch()

    #expect(try batch.commit(text: nil) == false)

    #expect(names("inbox").isEmpty)
    #expect(names("staging").isEmpty)
  }

  @Test("a newer stage replaces the older batch")
  func newerReplaces() throws {
    try inbox.stage(text: "older", files: [])
    clock.advance(by: .seconds(5))
    try inbox.stage(text: "newer", files: [])

    #expect(names("inbox").count == 1)
    #expect(inbox.claim()?.text == "newer")
    #expect(inbox.claim() == nil)
  }

  @Test("a batch older than 600 seconds is not claimed and is deleted")
  func expiredIsNotClaimed() throws {
    try inbox.stage(text: "old", files: [])

    clock.advance(by: .seconds(601))

    #expect(inbox.claim() == nil)
    #expect(names("inbox").isEmpty)
  }

  @Test("a batch of exactly 600 seconds is still claimed")
  func theLastSecond() throws {
    try inbox.stage(text: "old", files: [])

    clock.advance(by: .seconds(600))

    #expect(inbox.claim()?.text == "old")
  }

  @Test("a batch dated more than a minute ahead is deleted, one a few seconds ahead is claimed")
  func futureBatches() throws {
    try inbox.stage(text: "ahead", files: [])
    clock.setWall(clock.wallNow.addingTimeInterval(-30))
    #expect(inbox.claim()?.text == "ahead", "within the allowance")

    try inbox.stage(text: "far ahead", files: [])
    clock.setWall(clock.wallNow.addingTimeInterval(-90))
    #expect(inbox.claim() == nil)
    #expect(names("inbox").isEmpty)
  }

  @Test("a batch without a manifest, still in staging, is never claimed")
  func halfWrittenIsNeverClaimed() throws {
    let batch = try inbox.beginBatch()
    try batch.add(file: source("a.pdf"), route: .document, name: nil, mediaType: nil)

    #expect(inbox.claim() == nil)
    #expect(names("staging").count == 1)

    try batch.commit(text: nil)
    #expect(inbox.claim()?.items.count == 1)
  }

  @Test("a batch in the inbox with no manifest is refused and deleted")
  func noManifest() throws {
    try plant(in: "inbox", files: ["0.pdf": Data("x".utf8)])

    #expect(inbox.claim() == nil)
    #expect(names("inbox").isEmpty)
    #expect(names("claiming").isEmpty)
  }

  @Test("the newest of several batches is claimed and the others are deleted")
  func newestWins() throws {
    try plant(in: "inbox", age: .seconds(30), manifest: manifestData(text: "older"))
    try plant(in: "inbox", age: .seconds(10), manifest: manifestData(text: "newest"))
    try plant(in: "inbox", age: .seconds(20), manifest: manifestData(text: "middle"))

    #expect(inbox.claim()?.text == "newest")
    #expect(names("inbox").isEmpty)
  }

  @Test("a stage leaves the app's claim alone and removes the other unfinished batches")
  func stageKeepsTheClaim() throws {
    let claimed = try plant(in: "claiming", manifest: manifestData(text: "being read"))
    try plant(in: "staging", age: .seconds(5))
    try plant(in: "inbox", age: .seconds(5), manifest: manifestData(text: "waiting"))

    try inbox.stage(text: "new", files: [])

    #expect(FileManager.default.fileExists(atPath: claimed.path))
    #expect(names("staging").isEmpty)
    #expect(names("inbox").count == 1)
  }

  // MARK: - The manifest

  @Test("a manifest the app does not accept is refused and its batch deleted")
  func refusedManifests() throws {
    let pdf = ["0.pdf": Data("x".utf8)]
    let tooMany = (0...ShareLimits.maxItems).map { item("\($0).pdf") }
    let tooManyFiles = Dictionary(
      uniqueKeysWithValues: (0...ShareLimits.maxItems).map { ("\($0).pdf", Data("x".utf8)) })
    let cases: [(String, Data, [String: Data])] = [
      ("unknown version", try manifestData(version: 2, items: [item("0.pdf")]), pdf),
      ("more than ten items", try manifestData(items: tooMany), tooManyFiles),
      ("a separator in a name", try manifestData(items: [item("a/0.pdf")]), pdf),
      ("two dots", try manifestData(items: [item("..")]), pdf),
      ("a hidden name", try manifestData(items: [item(".0.pdf")]), pdf),
      ("a backslash", try manifestData(items: [item("a\\0.pdf")]), pdf),
      ("the manifest itself", try manifestData(items: [item("manifest.json")]), pdf),
      ("a missing file", try manifestData(items: [item("1.pdf")]), pdf),
      ("no text and no item", try manifestData(), [:]),
      (
        "a text over the limit",
        try manifestData(text: String(repeating: "x", count: ShareLimits.maxTextCharacters + 1)),
        [:]
      ),
      (
        "a name over the limit",
        try manifestData(items: [
          [
            "file": "0.pdf", "route": "document",
            "name": String(repeating: "n", count: ShareLimits.maxNameCharacters + 1),
          ]
        ]), pdf
      ),
      ("an unknown route", try manifestData(items: [item("0.pdf", route: "script")]), pdf),
      ("not JSON", Data("{".utf8), pdf),
      ("over the size cap", Data(count: ShareLimits.maxManifestBytes + 1), pdf),
    ]
    for (reason, manifest, files) in cases {
      try plant(in: "inbox", manifest: manifest, files: files)

      #expect(inbox.claim() == nil, "\(reason)")
      #expect(names("inbox").isEmpty, "\(reason): deleted from the inbox")
      #expect(names("claiming").isEmpty, "\(reason): deleted from claiming")
    }
  }

  @Test("a manifest that names a link is refused, and the target is not followed")
  func symlinkIsRefused() throws {
    let secret = try source("secret.txt", Data("secret".utf8))
    let batch = try plant(in: "inbox", manifest: manifestData(items: [item("0.txt")]))
    try FileManager.default.createSymbolicLink(
      at: batch.appending(path: "0.txt"), withDestinationURL: secret)

    #expect(inbox.claim() == nil)
    #expect(names("claiming").isEmpty)
    #expect(try Data(contentsOf: secret) == Data("secret".utf8))
  }

  @Test("a manifest that names a directory is refused")
  func directoryIsRefused() throws {
    let batch = try plant(in: "inbox", manifest: manifestData(items: [item("0")]))
    try FileManager.default.createDirectory(
      at: batch.appending(path: "0"), withIntermediateDirectories: false)

    #expect(inbox.claim() == nil)
  }

  @Test("a file over its route's cap in the manifest is refused")
  func oversizeInManifest() throws {
    let batch = try plant(in: "inbox", manifest: manifestData(items: [item("0.pdf")]))
    let handle = try FileHandle(
      forWritingTo: { () -> URL in
        let file = batch.appending(path: "0.pdf")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        return file
      }())
    try handle.truncate(atOffset: UInt64(ShareLimits.maxDocumentBytes) + 1)
    try handle.close()

    #expect(inbox.claim() == nil)
  }

  @Test("a media file may be larger than a document, up to its own cap")
  func mediaCapIsItsOwn() throws {
    let batch = try plant(
      in: "inbox", manifest: manifestData(items: [item("0.mov", route: "media")]))
    let file = batch.appending(path: "0.mov")
    FileManager.default.createFile(atPath: file.path, contents: nil)
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: UInt64(ShareLimits.maxDocumentBytes) + 1)
    try handle.close()

    #expect(inbox.claim()?.items.count == 1)
  }

  // MARK: - What the extension refuses to stage

  @Test("a source inside the inbox's own directory is not staged")
  func insideTheInbox() throws {
    try inbox.stage(text: "first", files: [])
    let inside = shareRoot().appending(path: "inbox").appending(path: "leak.bin")
    try Data("x".utf8).write(to: inside)

    let batch = try inbox.beginBatch()
    #expect(throws: ShareInboxError.insideInbox) {
      try batch.add(file: inside, route: .document, name: nil, mediaType: nil)
    }
    // A link into it counts as inside it
    let link = sources.appending(path: "link.bin")
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inside)
    #expect(throws: ShareInboxError.notAFile) {
      try batch.add(file: link, route: .document, name: nil, mediaType: nil)
    }
  }

  @Test("a directory and a missing file are not staged")
  func notAFile() throws {
    let directory = sources.appending(path: "folder", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let batch = try inbox.beginBatch()

    #expect(throws: ShareInboxError.notAFile) {
      try batch.add(file: directory, route: .document, name: nil, mediaType: nil)
    }
    #expect(throws: ShareInboxError.notAFile) {
      try batch.add(
        file: sources.appending(path: "missing.pdf"), route: .document, name: nil, mediaType: nil)
    }
    #expect(throws: ShareInboxError.notAFile) {
      try batch.add(
        file: URL(string: "https://example.com/a.pdf")!, route: .document, name: nil, mediaType: nil
      )
    }
  }

  @Test("a file over its cap is not staged, and the batch stays usable")
  func overTheCap() throws {
    let big = sources.appending(path: "big.pdf")
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: big.path, contents: nil)
    let handle = try FileHandle(forWritingTo: big)
    try handle.truncate(atOffset: UInt64(ShareLimits.maxDocumentBytes) + 1)
    try handle.close()
    let small = try source("small.pdf")
    let batch = try inbox.beginBatch()

    #expect(throws: ShareInboxError.tooLarge) {
      try batch.add(file: big, route: .document, name: nil, mediaType: nil)
    }
    try batch.add(file: small, route: .document, name: nil, mediaType: nil)
    try batch.commit(text: nil)

    #expect(inbox.claim()?.items.count == 1)
  }

  @Test("a batch takes no more than ten files")
  func tenFiles() throws {
    let file = try source("a.pdf")
    let batch = try inbox.beginBatch()
    for _ in 0..<ShareLimits.maxItems {
      try batch.add(file: file, route: .document, name: nil, mediaType: nil)
    }

    #expect(throws: ShareInboxError.tooMany) {
      try batch.add(file: file, route: .document, name: nil, mediaType: nil)
    }
    try batch.commit(text: nil)
    #expect(inbox.claim()?.items.count == ShareLimits.maxItems)
  }

  @Test("a file's name in the batch is made up here, whatever its source is called")
  func namesAreMadeUp() throws {
    let odd = try source("..a b.T-X_T")
    let batch = try inbox.beginBatch()

    try batch.add(file: odd, route: .document, name: "..a b.T-X_T", mediaType: nil)
    try batch.commit(text: nil)

    let share = try #require(inbox.claim())
    #expect(share.items[0].file.lastPathComponent == "0.txt")
    #expect(share.items[0].name == "..a b.T-X_T", "the display name is text and nothing else")
  }

  @Test("an aborted batch leaves nothing")
  func abortLeavesNothing() throws {
    let batch = try inbox.beginBatch()
    try batch.add(file: source("a.pdf"), route: .document, name: nil, mediaType: nil)

    batch.abort()

    #expect(names("staging").isEmpty)
    #expect(names("inbox").isEmpty)
  }

  // MARK: - Lifetime

  @Test("purgeExpired keeps a fresh batch and removes old staging and claiming leftovers")
  func purgeKeepsTheFresh() throws {
    try plant(in: "inbox", age: .seconds(10), manifest: manifestData(text: "fresh"))
    let freshStaging = try plant(in: "staging", age: .seconds(10))
    try plant(in: "inbox", age: .seconds(700), manifest: manifestData(text: "old"))
    try plant(in: "staging", age: .seconds(700))
    try plant(in: "claiming", age: .seconds(1), manifest: manifestData(text: "left over"))
    let stray = shareRoot().appending(path: "inbox/not-a-batch")
    try Data("x".utf8).write(to: stray)

    inbox.purgeExpired()

    #expect(names("inbox").count == 1, "the fresh batch only")
    #expect(FileManager.default.fileExists(atPath: freshStaging.path))
    #expect(names("staging").count == 1)
    #expect(names("claiming").isEmpty)
    #expect(inbox.claim()?.text == "fresh")
  }

  @Test("purgeExpired and discardAll read no file")
  func purgeReadsNoFile() throws {
    // A batch whose manifest cannot be read at all is removed without being opened
    let batch = try plant(in: "inbox", age: .seconds(700), manifest: Data("x".utf8))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: batch.appending(path: "manifest.json").path)

    inbox.purgeExpired()

    #expect(names("inbox").isEmpty)
  }

  @Test("discardAll empties everything")
  func discardAllEmpties() throws {
    try inbox.stage(text: "a", files: [])
    try plant(in: "claiming", manifest: manifestData(text: "b"))
    _ = try inbox.beginBatch()

    inbox.discardAll()

    #expect(names("inbox").isEmpty)
    #expect(names("staging").isEmpty)
    #expect(names("claiming").isEmpty)
    #expect(inbox.claim() == nil)
  }

  @Test("the claim removes the leftovers of an earlier claim")
  func claimRemovesLeftovers() throws {
    let leftover = try plant(in: "claiming", manifest: manifestData(text: "old claim"))
    try inbox.stage(text: "new", files: [])

    #expect(inbox.claim()?.text == "new")
    #expect(!FileManager.default.fileExists(atPath: leftover.path))
  }

  // MARK: - Protection

  @Test("the share directory is excluded from backups")
  func excludedFromBackups() throws {
    try inbox.stage(text: "a", files: [])

    let values = try shareRoot().resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  @Test(
    "every directory and file of the share asks for complete protection",
    .enabled(if: runsOnIOS, "macOS has no file protection to ask for"))
  func completeProtection() throws {
    let recording = RecordingFileManager()
    let recorded = ShareInbox(
      baseDirectory: folder.url.appending(path: "recorded"), clock: clock, fileManager: recording)

    try recorded.stage(
      text: "a", files: [.init(file: source("a.pdf"), route: .document, name: nil, mediaType: nil)])

    let own = recording.requests.filter { $0.path.contains("/recorded/share") }
    #expect(own.count >= 5, "the directories, the file and the manifest")
    #expect(own.allSatisfy { $0.protection == .complete })
    #expect(own.contains { $0.path.hasSuffix("manifest.json") })
    #expect(own.contains { $0.path.hasSuffix("0.pdf") })
    #expect(ShareInbox.fileProtection == .complete)
  }

  @Test(
    "the base directory is the push state's too, so it is made with no protection of its own",
    .enabled(if: runsOnIOS, "macOS has no file protection to ask for"))
  func baseDirectoryKeepsTheDefault() throws {
    let recording = RecordingFileManager()
    // A base that does not exist yet, as in an app group no one has written to
    let recorded = ShareInbox(
      baseDirectory: folder.url.appending(path: "fresh/Library/Application Support"),
      clock: clock, fileManager: recording)

    _ = try recorded.beginBatch()

    let outside = recording.requests.filter { !$0.path.contains("/Application Support/share") }
    #expect(!outside.isEmpty)
    #expect(outside.allSatisfy { $0.protection == nil }, "\(outside)")
    #expect(
      recording.requests.contains {
        $0.path.trimmingCharacters(in: ["/"]).hasSuffix("/share") && $0.protection == .complete
      })
  }

  @Test("a released batch is claimed again with its age and its files")
  func releasedBatchIsClaimedAgain() throws {
    try inbox.stage(
      text: "look",
      files: [.init(file: try source("a.pdf"), route: .document, name: "a.pdf", mediaType: nil)])
    let claimed = try #require(inbox.claim())
    #expect(names("inbox").isEmpty)

    inbox.release(claimed)

    #expect(names("claiming").isEmpty)
    #expect(names("inbox").count == 1)
    let again = try #require(inbox.claim())
    #expect(again.text == "look")
    #expect(again.items.count == 1)
    #expect(try Data(contentsOf: again.items[0].file) == Data("bytes".utf8))
  }

  @Test("a released batch that has expired meanwhile is not claimed")
  func releasedBatchExpires() throws {
    try inbox.stage(text: "late", files: [])
    let claimed = try #require(inbox.claim())
    inbox.release(claimed)

    clock.advance(by: ShareInbox.timeToLive + .seconds(1))

    #expect(inbox.claim() == nil)
    #expect(names("inbox").isEmpty)
  }

  @Test("a batch emptied by discardAll stays gone when it is released")
  func releaseAfterDiscardAll() throws {
    try inbox.stage(text: "x", files: [])
    let claimed = try #require(inbox.claim())

    inbox.discardAll()
    inbox.release(claimed)

    #expect(!FileManager.default.fileExists(atPath: shareRoot().path))
    #expect(inbox.claim() == nil)
  }

  @Test("the lifetime and the future allowance are the ones the design states")
  func constants() {
    #expect(ShareInbox.timeToLive == .seconds(600))
    #expect(ShareInbox.futureAllowance == .seconds(60))
  }
}
