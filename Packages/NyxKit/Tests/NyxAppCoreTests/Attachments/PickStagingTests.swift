import FeatureChat
import Foundation
import NyxAttachments
import NyxDomain
import NyxTestSupport
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import NyxAppCore

/// The attach sheet's pick staging and the copies it keeps (`SystemPickStaging`, `PickedFiles`,
/// `docs/parity.md`, Chat pickers), through the app container's own instances: each pick kept as a
/// copy under a `nyx-pick://` URI the picked items' sources serve, and each copy deleted when the
/// view model hands it back, when the preparer releases it, at the app lock, at every start and at
/// a logout.
@MainActor
@Suite("PickStaging", .timeLimit(.minutes(1)))
final class PickStagingTests {
  private let harness: ContainerHarness
  private let folder = TemporaryFolder()

  init() throws {
    harness = try ContainerHarness()
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
  }

  private var container: AppContainer { harness.container }
  private var picks: PickedFiles { container.pickedFiles }

  /// A file the document picker copied for the app, as its Inbox holds one.
  private func pickerCopy(named name: String, bytes: Data = Data("picked".utf8)) throws -> URL {
    let inbox = folder.url.appending(
      path: "Inbox-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    let file = inbox.appending(path: name)
    try bytes.write(to: file)
    return file
  }

  /// The files the copies' directory holds.
  private var stagedFiles: [URL] {
    (try? FileManager.default.contentsOfDirectory(
      at: picks.directory, includingPropertiesForKeys: nil)) ?? []
  }

  private func read(_ uri: String) throws -> Data {
    let source = try container.attachmentSources.open(uri)
    var bytes = Data()
    var buffer = [UInt8](repeating: 0, count: 64)
    while true {
      let count = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
      if count <= 0 { break }
      bytes.append(contentsOf: buffer[0..<count])
    }
    return bytes
  }

  @Test("should keep the document picker's copies under the app's picks, in pick order")
  func keepsDocuments() async throws {
    let report = try pickerCopy(named: "report.pdf", bytes: Data("pdf".utf8))
    let notes = try pickerCopy(named: "notes.txt", bytes: Data("text".utf8))

    let uris = await container.pickStaging.stageDocuments([report, notes])

    try #require(uris.count == 2)
    #expect(uris.allSatisfy(PickedFiles.isPickUri))
    // The picker's copies were moved in
    #expect(!FileManager.default.fileExists(atPath: report.path(percentEncoded: false)))
    #expect(stagedFiles.count == 2)
    // The picked items' sources of the app serve them
    let sources = container.attachmentSources
    #expect(
      sources.describe(uris[0])
        == SourceDescription(displayName: "report.pdf", mediaType: "application/pdf", size: 3))
    #expect(
      sources.describe(uris[1])
        == SourceDescription(displayName: "notes.txt", mediaType: "text/plain", size: 4))
    #expect(uris.allSatisfy(sources.isGranted))
    #expect(try read(uris[0]) == Data("pdf".utf8))
    #expect(!sources.keepGrant(uris[0]))
    // No copy is named as the user's file was
    #expect(stagedFiles.allSatisfy { !["report.pdf", "notes.txt"].contains($0.lastPathComponent) })
  }

  @Test("should stage the photo picker's items as their image type, named as suggested")
  func stagesPhotos() async throws {
    let jpeg = try pickerCopy(named: "source.jpg", bytes: Data([0xFF, 0xD8, 0xFF, 0xE0]))
    let photo = try #require(NSItemProvider(contentsOf: jpeg))
    photo.suggestedName = "IMG_0001"
    let text = NSItemProvider(object: "not a photo" as NSString)

    let uris = await container.pickStaging.stage(providers: [photo, text])

    try #require(uris.count == 1)
    let description = container.attachmentSources.describe(uris[0])
    #expect(description.mediaType == "image/jpeg")
    // The suggested name has no extension: the copy's type gives it
    let copy = try #require(picks.fileURL(for: uris[0]))
    #expect(["jpg", "jpeg"].contains(copy.pathExtension.lowercased()))
    #expect(description.displayName == "IMG_0001." + copy.pathExtension)
    #expect(description.size == 4)
    #expect(try read(uris[0]) == Data([0xFF, 0xD8, 0xFF, 0xE0]))
    // Only the kept copy is left, no copy staged on the way
    #expect(stagedFiles.count == 1)
  }

  @Test("should name a photo by the picker's suggestion, adding the type's extension only")
  func photoNames() {
    let file = URL(filePath: "/tmp/ABC.heic")
    #expect(
      SystemPickStaging.displayName("IMG_1", pathExtension: "heic", file: file) == "IMG_1.heic")
    #expect(
      SystemPickStaging.displayName("IMG_1.HEIC", pathExtension: "heic", file: file)
        == "IMG_1.HEIC")
    #expect(SystemPickStaging.displayName(nil, pathExtension: "heic", file: file) == "ABC.heic")
    #expect(SystemPickStaging.displayName("", pathExtension: "heic", file: file) == "ABC.heic")
  }

  @Test("should delete a copy the view model hands back, and leave the others")
  func discards() async throws {
    let uris = await container.pickStaging.stageDocuments([
      try pickerCopy(named: "a.pdf"), try pickerCopy(named: "b.pdf"),
    ])
    try #require(uris.count == 2)

    container.pickStaging.discard(sourceUri: uris[0])
    container.pickStaging.discard(sourceUri: "nyx-pick://not-one-of-ours")

    #expect(!container.attachmentSources.isGranted(uris[0]))
    #expect(throws: SourceGoneError.self) { try self.container.attachmentSources.open(uris[0]) }
    #expect(container.attachmentSources.isGranted(uris[1]))
    #expect(stagedFiles.count == 1)
  }

  @Test("should delete a sent pick's copy when the preparer releases its source")
  func releasedByThePreparer() async throws {
    let uris = await container.pickStaging.stageDocuments([try pickerCopy(named: "a.pdf")])
    try #require(uris.count == 1)

    // The preparer gives the source back through the app's sources once the item is encrypted
    container.attachmentSources.releaseGrant(uris[0])

    #expect(!container.attachmentSources.isGranted(uris[0]))
    #expect(stagedFiles.isEmpty)
    #expect(picks.count == 0)
  }

  @Test("should empty the copies at the app lock")
  func emptiedAtLock() async throws {
    let uris = await container.pickStaging.stageDocuments([try pickerCopy(named: "a.pdf")])
    try #require(uris.count == 1)
    let cleanups = container.appLockCleanups.compactMap { $0 as? PickedFiles }
    try #require(cleanups.count == 1 && cleanups[0] === picks)

    try cleanups[0].onLocked()

    #expect(!container.attachmentSources.isGranted(uris[0]))
    #expect(stagedFiles.isEmpty)
  }

  @Test("should empty the copies an earlier process left, at the start")
  func emptiedAtStart() async throws {
    try FileManager.default.createDirectory(at: picks.directory, withIntermediateDirectories: true)
    let leftover = picks.directory.appending(path: "left-by-a-crash.jpg")
    try Data("old".utf8).write(to: leftover)

    container.startProcess()

    #expect(await waitUntil { self.stagedFiles.isEmpty })
  }

  @Test("should empty the copies at a logout, once the transfers stopped, even when that throws")
  func emptiedAtLogout() async throws {
    // The session manager's transfers are the app's, emptying the app's copies
    let wired = container.sessionAttachmentTransfers
    #expect(wired.picks === picks)
    #expect((wired.transfers as? TransferManager) === container.transferManager)

    let uris = await container.pickStaging.stageDocuments([try pickerCopy(named: "a.pdf")])
    try #require(uris.count == 1)
    let transfers = FakeAttachmentTransferRepository()
    let stillKeptWhenStopping = LockedBox(false)
    let picks = picks
    transfers.stub { stubs in
      stubs.stopAtLogout = {
        stillKeptWhenStopping.set(picks.isGranted(uris[0]))
        throw StopFailed()
      }
    }

    await #expect(throws: StopFailed.self) {
      try await LogoutEmptyingTransfers(
        transfers: transfers, picks: picks, pendingShare: PendingShareStore(), shareInbox: nil
      ).stopAtLogout()
    }

    #expect(transfers.calls == [.stopAtLogout])
    #expect(stillKeptWhenStopping.value)
    #expect(!picks.isGranted(uris[0]))
    #expect(stagedFiles.isEmpty)
  }

  @Test("should not keep a copy staged while the copies were emptied")
  func stagingAcrossAnEmptying() throws {
    let file = try pickerCopy(named: "a.pdf")
    let generation = picks.generation

    picks.empty()
    let uri = picks.keep(
      movingFrom: file, generation: generation, displayName: "a.pdf", mediaType: nil)

    #expect(uri == nil)
    #expect(stagedFiles.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
  }

  @Test("should give each copy unless-open protection, in a directory kept out of backups")
  func protection() throws {
    let manager = RecordingFileManager()
    let files = PickedFiles(baseDirectory: folder.url, fileManager: manager)
    let file = try pickerCopy(named: "a.pdf")

    let uri = try #require(
      files.keep(
        movingFrom: file, generation: files.generation, displayName: "a.pdf",
        mediaType: "application/pdf"))

    let kept = try #require(files.fileURL(for: uri)).path(percentEncoded: false)
    let asked = manager.requests
    #expect(
      asked.contains {
        URL(filePath: $0.path).lastPathComponent == PickedFiles.directoryName
          && $0.protection == .completeUnlessOpen
      })
    #expect(asked.contains { $0.path == kept && $0.protection == .completeUnlessOpen })
    let values = try files.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  @Test("should hand the video transcoder the file a pick names, and nothing for another URI")
  func transcoderResolvesPicks() async throws {
    let uris = await container.pickStaging.stageDocuments([try pickerCopy(named: "clip.mov")])
    try #require(uris.count == 1)
    #expect(picks.fileURL(for: uris[0]).map(\.pathExtension) == "mov")
    #expect(picks.fileURL(for: "nyx-pick://unknown") == nil)

    let asked = LockedBox([String]())
    let transcoder = AVFoundationVideoTranscoder(resolvePick: { uri in
      asked.update { $0.append(uri) }
      return nil
    })
    _ = await transcoder.probe(uris[0])
    _ = await transcoder.probe("file:///no/such/recording.mp4")

    // A camera recording's file:// URI never reaches the picks
    #expect(asked.value == [uris[0]])
  }

  private struct StopFailed: Error {}
}

/// The app's other attachment adapters: the inspector's video length check, the chat mic's grant,
/// and the chat's pickers and staging, one of each where the app has one.
@MainActor
@Suite("AttachmentWiring", .timeLimit(.minutes(1)))
struct AttachmentWiringTests {
  /// A transcoder whose probe answers `outcome`.
  private struct ProbeOnly: VideoTranscoder {
    let outcome: VideoProbeOutcome

    func probe(_ source: String) async -> VideoProbeOutcome { outcome }

    func transcode(
      _ source: String, into output: URL, video: VideoProbe, quality: MediaQuality,
      checkpoint: @escaping @Sendable () throws -> Void
    ) async throws -> TranscodeOutcome {
      .failed(.failed)
    }

    func firstFrame(_ video: URL) async -> CGImage? { nil }
  }

  @Test("should refuse a picked video only when the transcoder's probe finds it too long")
  func videoLength() async {
    let video = VideoProbe(width: 1920, height: 1080, rotationDegrees: 0, durationMs: 1_000)
    func isTooLong(_ outcome: VideoProbeOutcome) async -> Bool {
      await TranscoderVideoLength(transcoder: ProbeOnly(outcome: outcome)).isTooLong("a")
    }
    #expect(await isTooLong(.refused(.tooLong)))
    #expect(!(await isTooLong(.refused(.failed))))
    #expect(!(await isTooLong(.probed(video))))
  }

  @Test("should answer the mic's grant from the microphone access and ask it once requested")
  func microphone() async {
    let access = FakeMicrophoneAccess(granted: false, answer: true)
    let permission = SystemMicrophonePermission(access: access, openURL: { _ in true })

    #expect(!permission.isGranted)
    #expect(await permission.request())
    #expect(access.requests == 1)
    #expect(permission.isGranted)
  }

  @Test("should open Nyx's page in Settings, and say when it did not open")
  func microphoneSettings() {
    let opened = LockedBox([URL]())
    let permission = SystemMicrophonePermission(
      access: FakeMicrophoneAccess(granted: false),
      openURL: { url in
        opened.update { $0.append(url) }
        return false
      })

    #expect(!permission.openSettings())
    #expect(opened.value.map(\.absoluteString) == [UIApplication.openSettingsURLString])
  }

  @Test("should build one staging, one mic grant and one launcher, and pickers per chat entry")
  func oneOfEach() throws {
    let harness = try ContainerHarness()
    let container = harness.container
    let shell = AppShell(container: container)
    let chat = BackStackEntry(
      id: 7, route: "chat/c1", destination: .chat(conversationId: "c1", messageId: nil))
    let other = BackStackEntry(
      id: 8, route: "chat/c2", destination: .chat(conversationId: "c2", messageId: nil))

    #expect(container.pickStaging === container.pickStaging)
    #expect(shell.microphonePermission === container.microphonePermission)
    #expect(container.attachmentExportLauncher === container.attachmentExportLauncher)
    #expect(shell.attachmentPicking(chat) === shell.attachmentPicking(chat))
    #expect(shell.attachmentPicking(chat) !== shell.attachmentPicking(other))
  }
}

/// A value several tasks write and the test reads.
private final class LockedBox<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) {
    stored = value
  }

  var value: Value { lock.withLock { stored } }

  func set(_ value: Value) {
    lock.withLock { stored = value }
  }

  func update(_ change: (inout Value) -> Void) {
    lock.withLock { change(&stored) }
  }
}
