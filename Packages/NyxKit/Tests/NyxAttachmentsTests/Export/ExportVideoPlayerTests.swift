import AVKit
import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import UIKit
import os

@testable import NyxAttachments

/// The system player of a video's "Open with" (`docs/protocols/attachments.md`, "On the device"), the iOS counterpart of starting Android's `ACTION_VIEW` on a video: the copy is written
/// into the dedicated `tmp/exports` with `complete` protection, played from there, and deleted once
/// the player is dismissed, whichever way. Against stand-ins for the player and for UIKit's
/// presentation; the player controller itself is real.
@MainActor
@Suite("ExportVideoPlayer", .timeLimit(.minutes(1)))
final class ExportVideoPlayerTests {
  private static let mp4 = "video/mp4"

  private let folder = TemporaryFolder()
  private let exports = FakeExportRepository()
  private let player = FakeVideoPlayer()
  private let recording = RecordingFileManager()
  private let players = AttachmentPlayers()
  private let session = FakeAudioSession(category: .soloAmbient, mode: .default, options: [])

  private var exportDir: URL {
    folder.url.appending(path: "tmp/exports", directoryHint: .isDirectory)
  }

  private func directory(fileManager: FileManager = .default) -> ExportDirectory {
    ExportDirectory(
      directory: exportDir, clock: TestClock(), wallNow: { Date() },
      elapsedRealtime: { .zero }, fileManager: fileManager)
  }

  private func ticket(_ action: ExportAction = .openWith, _ url: URL, _ type: String = mp4)
    -> ExportHandoff
  {
    ExportHandoff(
      action: action, contentUri: url.absoluteString, mediaType: type, displayName: "clip.mp4")
  }

  /// A copy as the exporter hands one out: written in full, then tracked.
  private func copy(_ directory: ExportDirectory) throws -> URL {
    let file = try directory.newFile("mp4")
    try Data(repeating: 9, count: 64).write(to: file)
    directory.track(file, file)
    return file
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  // MARK: - What goes to the player

  @Test("should play a video's open with, and nothing else, in the system player")
  func playsOnlyAVideosOpenWith() {
    let url = exportDir.appending(path: "a.mp4")

    #expect(VideoPlayerExport.plays(ticket(.openWith, url)))
    #expect(!VideoPlayerExport.plays(ticket(.share, url)))
    #expect(!VideoPlayerExport.plays(ticket(.save, url)))
    #expect(!VideoPlayerExport.plays(ticket(.openWith, url, "application/pdf")))
    #expect(!VideoPlayerExport.plays(ticket(.openWith, url, "image/jpeg")))
  }

  @Test("should show the copy to the player and end the hand-off once the player is gone")
  func playsAndFinishes() async throws {
    let directory = directory()
    let file = try copy(directory)
    let export = VideoPlayerExport(exports: exports, directory: directory, presenter: player)
    let opened = ticket(.openWith, file)

    try await export.present(opened)

    #expect(player.played == [file])
    #expect(exports.finishedHandoffs == [opened])
  }

  @Test("should refuse a save or a share as a player's hand-off, showing nothing")
  func refusesOtherActions() async throws {
    let directory = directory()
    let file = try copy(directory)
    let export = VideoPlayerExport(exports: exports, directory: directory, presenter: player)

    await #expect(throws: NotAHandOffError.self) {
      try await export.present(self.ticket(.save, file))
    }
    await #expect(throws: NotAHandOffError.self) {
      try await export.present(self.ticket(.share, file))
    }

    #expect(player.requests.isEmpty)
    #expect(exports.finishedHandoffs.isEmpty)
  }

  @Test("should not offer a copy the directory no longer serves")
  func servesOnlyTrackedCopies() throws {
    let directory = directory()
    let file = try copy(directory)
    let untracked = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.mp4")

    let request = try ExportVideoPlayer.request(for: ticket(.openWith, file), directory: directory)
    let other = try ExportVideoPlayer.request(
      for: ticket(.openWith, untracked), directory: directory)
    #expect(request.url == file)
    #expect(other.url == nil)
    directory.remove(file)
    #expect(request.url == nil)
  }

  // MARK: - The copy: protected, and gone once the player is dismissed

  @Test("should write the copy with complete protection, play it, and delete it once dismissed")
  func copyLifecycle() async throws {
    // Given - the copy through the real directory, over a file manager that records protection
    let directory = directory(fileManager: recording)
    let file = try copy(directory)
    let repository = AttachmentExportRepositoryImpl(exporting: DirectoryExporter(directory))
    let export = VideoPlayerExport(exports: repository, directory: directory, presenter: player)
    #expect(
      recording.requests.map { URL(filePath: $0.path).standardizedFileURL.path }.contains(
        file.standardizedFileURL.path))
    #expect(recording.requests.map(\.protection).allSatisfy { $0 == .complete })
    player.whileUp = { [self] in
      // While the player is up, the copy is there for it
      #expect(exists(file))
    }

    // When
    try await export.present(ticket(.openWith, file))

    // Then - gone with the player, and not served any more
    #expect(!exists(file))
    #expect(!directory.isServable(file))
    #expect(player.played == [file])
  }

  @Test("should delete the copy when the app launches again, whatever an earlier process left")
  func sweptAtLaunch() throws {
    let file = try copy(directory())
    #expect(exists(file))

    ExportDirectory.emptyAtStart(exportDir)

    #expect(!exists(file))
  }

  // MARK: - UIKit's player

  private func presenter(_ sheets: FakeSheetPresentation, host: UIViewController)
    -> SystemVideoPlayerPresenter
  {
    SystemVideoPlayerPresenter(
      host: { host }, players: players, audioSession: session, presentSheet: sheets.present)
  }

  @Test("should build a player of the copy that plays here only, with no picture in picture")
  func playerController() throws {
    let file = try copy(directory())

    let controller = ExportPlayerController(url: file) {}

    let item = try #require(controller.player?.currentItem?.asset as? AVURLAsset)
    #expect(item.url == file)
    #expect(controller.player?.allowsExternalPlayback == false)
    #expect(!controller.allowsPictureInPicturePlayback)
    #expect(!controller.updatesNowPlayingInfoCenter)
    #expect(controller.modalPresentationStyle == .fullScreen)
  }

  @Test("should let go of the file and report once, however often it is finished")
  func finishesOnce() throws {
    let file = try copy(directory())
    let gone = OSAllocatedUnfairLock(initialState: 0)
    let controller = ExportPlayerController(url: file) { gone.withLock { $0 += 1 } }

    controller.finish()
    controller.finish()

    #expect(controller.player == nil)
    #expect(gone.withLock { $0 } == 1)
  }

  @Test("should show one player at a time, over the topmost view controller, until it is gone")
  func onePlayerAtATime() async throws {
    let directory = directory()
    let file = try copy(directory)
    let sheets = FakeSheetPresentation()
    let host = UIViewController()
    let presenter = presenter(sheets, host: host)
    let request = try ExportVideoPlayer.request(for: ticket(.openWith, file), directory: directory)

    let first = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 1 })
    await presenter.present(request)
    #expect(sheets.shown.count == 1, "no second player while one is up")
    let controller = try #require(sheets.shown[0].sheet as? ExportPlayerController)
    #expect(sheets.shown[0].host === host)
    controller.finish()
    await first.value

    let second = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 2 })
    sheets.shown[1].gone()
    await second.value
  }

  @Test("should show no player for a copy that is not served, nor without a window")
  func nothingToShow() async throws {
    let directory = directory()
    let file = try copy(directory)
    let sheets = FakeSheetPresentation()
    let request = try ExportVideoPlayer.request(for: ticket(.openWith, file), directory: directory)
    directory.remove(file)

    await presenter(sheets, host: UIViewController()).present(request)
    let live = try copy(directory)
    let liveRequest = try ExportVideoPlayer.request(
      for: ticket(.openWith, live), directory: directory)
    await SystemVideoPlayerPresenter(
      host: { nil }, players: players, audioSession: session, presentSheet: sheets.present
    ).present(liveRequest)

    #expect(sheets.shown.isEmpty)
  }

  @Test("should end the hand-off of a player UIKit does not present, at once, deleting the copy")
  func notPresented() async throws {
    // A view controller out of any window, which UIKit presents nothing over
    let directory = directory()
    let file = try copy(directory)
    let repository = AttachmentExportRepositoryImpl(exporting: DirectoryExporter(directory))
    let export = VideoPlayerExport(
      exports: repository, directory: directory,
      presenter: SystemVideoPlayerPresenter(host: { UIViewController() }, players: players))

    try await export.present(ticket(.openWith, file))

    #expect(!exists(file))
  }

  @Test("should take a player released without its callbacks for gone, deleting the copy")
  func releasedWithoutCallbacks() async throws {
    let directory = directory()
    let file = try copy(directory)
    let sheets = FakeSheetPresentation()
    let repository = AttachmentExportRepositoryImpl(exporting: DirectoryExporter(directory))
    let export = VideoPlayerExport(
      exports: repository, directory: directory,
      presenter: presenter(sheets, host: UIViewController()))

    let presenting = Task { try await export.present(self.ticket(.openWith, file)) }
    #expect(await waitUntil { sheets.shown.count == 1 })
    sheets.shown[0].gone()
    try await presenting.value

    #expect(!exists(file))
  }

  // MARK: - The app lock

  @Test("should take the player down at the lock, ending the hand-off and deleting the copy")
  func closedByTheLock() async throws {
    // Given - the player up over a copy
    let directory = directory()
    let file = try copy(directory)
    let sheets = FakeSheetPresentation()
    let repository = AttachmentExportRepositoryImpl(exporting: DirectoryExporter(directory))
    let export = VideoPlayerExport(
      exports: repository, directory: directory,
      presenter: presenter(sheets, host: UIViewController()))
    let presenting = Task { try await export.present(self.ticket(.openWith, file)) }
    #expect(await waitUntil { sheets.shown.count == 1 })
    let controller = try #require(sheets.shown[0].sheet as? ExportPlayerController)
    #expect(controller.player != nil)

    // When - the lock deadline passes
    export.closeForLock()
    try await presenting.value

    // Then - the player let go of the file, the hand-off ended and the copy is gone
    #expect(controller.player == nil)
    #expect(!exists(file))
  }

  @Test("should show a new player after the lock took the last one down")
  func playsAgainAfterTheLock() async throws {
    let directory = directory()
    let file = try copy(directory)
    let sheets = FakeSheetPresentation()
    let presenter = presenter(sheets, host: UIViewController())
    let request = try ExportVideoPlayer.request(for: ticket(.openWith, file), directory: directory)
    let first = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 1 })

    presenter.closeForLock()
    await first.value
    presenter.closeForLock()

    let second = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 2 })
    sheets.shown[1].gone()
    await second.value
  }

  @Test("should do nothing at the lock when no player is up")
  func lockWithoutPlayer() async throws {
    let sheets = FakeSheetPresentation()
    let presenter = presenter(sheets, host: UIViewController())

    presenter.closeForLock()

    #expect(sheets.shown.isEmpty)
  }

  // MARK: - The app's own players

  @Test("should pause the app's own players while the system player is up, keeping them held")
  func pausesOwnPlayers() async throws {
    // Given - a video playing in the viewer, held by the registry
    let directory = directory()
    let file = try copy(directory)
    let own = AVPlayer(playerItem: AVPlayerItem(url: file))
    players.register(own)
    own.play()
    #expect(own.rate != 0)
    let sheets = FakeSheetPresentation()
    let presenter = presenter(sheets, host: UIViewController())
    let request = try ExportVideoPlayer.request(for: ticket(.openWith, file), directory: directory)

    // When
    let presenting = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 1 })

    // Then - paused, not released, so the viewer still has it after the player's Done
    #expect(own.rate == 0)
    #expect(own.currentItem != nil)
    #expect(players.count == 1)
    sheets.shown[0].gone()
    await presenting.value
    players.releaseAll()
  }

  @Test("should let go of the audio session after the player only when no own player is held")
  func letsGoOfSessionOnlyWhenNoneHeld() async throws {
    // Given - a player held, and the session active under it
    let directory = directory()
    let file = try copy(directory)
    let own = AVPlayer(playerItem: AVPlayerItem(url: file))
    players.register(own)
    try session.setActive(true, options: [])
    let sheets = FakeSheetPresentation()
    let presenter = presenter(sheets, host: UIViewController())
    let request = try ExportVideoPlayer.request(for: ticket(.openWith, file), directory: directory)

    // When - the player comes and goes
    let first = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 1 })
    #expect(session.setting == FakeAudioSession.Setting(.playback, .moviePlayback, []))
    sheets.shown[0].gone()
    await first.value

    // Then - the held player keeps its session
    #expect(session.isActive)

    // When - none is held, and the player comes and goes again
    players.releaseAll()
    let second = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 2 })
    sheets.shown[1].gone()
    await second.value

    // Then - the session is let go of, so other apps' audio resumes
    #expect(!session.isActive)
  }
}

/// `AttachmentExporting` over a directory alone: a hand-off ended deletes its copy, as
/// `AttachmentExporter.finished(_:)` does.
private struct DirectoryExporter: AttachmentExporting {
  let directory: ExportDirectory

  init(_ directory: ExportDirectory) { self.directory = directory }

  func options(_ attachmentId: String) async throws -> ExportOptions { .none }

  func export(_ attachmentId: String, action: ExportAction) async throws -> ExportedFile? { nil }

  func writeTo(_ attachmentId: String, document: URL) async throws -> Bool { false }

  func finished(_ url: URL) {
    directory.remove(url)
    directory.expire()
  }
}
