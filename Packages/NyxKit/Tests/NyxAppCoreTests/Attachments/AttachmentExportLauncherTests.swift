import Foundation
import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import Testing
import UIKit

@testable import NyxAppCore
@testable import NyxAttachments

/// The screens' export launcher (`ExportLauncher`, `docs/protocols/attachments.md`, "On the
/// device"), the composition root's adapter over the attachment layer's real share sheet and
/// document picker exports: it takes `ShareSheetExport.present(_:)` and
/// `DocumentPickerExport.save(attachmentId:as:)` as they are and only forwards. Against the shared
/// presenter fakes; its presenters wait for what is coming or going over the app before they
/// present (`PresentationSettle`).
@MainActor
@Suite("AttachmentExportLauncher", .timeLimit(.minutes(1)))
final class AttachmentExportLauncherTests {
  private let folder = TemporaryFolder()
  private let exports = FakeAttachmentExportRepository()
  private let sheet = FakeShareSheet()
  private let picker = FakeDocumentExportPicker()
  private let player = FakeVideoPlayer()

  init() throws {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    answerSave(.saved)
  }

  private var exportDir: URL {
    folder.url.appending(path: "tmp/exports", directoryHint: .isDirectory)
  }

  private var directory: ExportDirectory {
    ExportDirectory(
      directory: exportDir, clock: TestClock(), wallNow: { Date() }, elapsedRealtime: { .zero })
  }

  private func launcher() -> any AttachmentExportLauncher {
    ExportLauncher(
      shareSheet: ShareSheetExport(exports: exports, directory: directory, presenter: sheet),
      documentPicker: DocumentPickerExport(
        exports: exports, directory: directory, presenter: picker),
      videoPlayer: VideoPlayerExport(exports: exports, directory: directory, presenter: player))
  }

  /// Answers each save with `result`, writing its document first when it is saved, as the
  /// exporter does.
  private func answerSave(_ result: ExportAttachmentResult) {
    exports.stub { stubs in
      stubs.save = { _, documentUri in
        if result == .saved, let url = URL(string: documentUri) {
          try Data("saved".utf8).write(to: url)
        }
        return result
      }
    }
  }

  private var saves: [String] {
    exports.calls.compactMap { call in
      if case .save(let attachmentId, _) = call { attachmentId } else { nil }
    }
  }

  private var savedDocumentUris: [String] {
    exports.calls.compactMap { call in
      if case .save(_, let documentUri) = call { documentUri } else { nil }
    }
  }

  private var finishedHandoffs: [ExportHandoff] {
    exports.calls.compactMap { call in
      if case .finished(let ticket) = call { ticket } else { nil }
    }
  }

  @Test("should hand off through the share sheet and end the hand-off once it is gone")
  func handsOff() async throws {
    let url = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf")
    let ticket = ExportHandoff(
      action: .share, contentUri: url.absoluteString, mediaType: "application/pdf",
      displayName: "report.pdf")

    try await launcher().deliver(ticket)

    #expect(sheet.requests.map { $0.items.map(\.url) } == [[url]])
    #expect(sheet.requests.map { $0.items.map(\.claimedType) } == [["application/pdf"]])
    #expect(finishedHandoffs == [ticket])
  }

  @Test("should play a video's open with in the system player, not the share sheet, and end it")
  func playsAVideo() async throws {
    let url = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c12.mp4")
    let ticket = ExportHandoff(
      action: .openWith, contentUri: url.absoluteString, mediaType: "video/mp4",
      displayName: "clip.mp4")

    try await launcher().deliver(ticket)

    #expect(player.requests.count == 1)
    #expect(sheet.requests.isEmpty)
    #expect(finishedHandoffs == [ticket])
  }

  @Test("should share a video and open a document through the share sheet, never the player")
  func otherHandOffsKeepTheShareSheet() async throws {
    let video = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c12.mp4")
    let pdf = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf")
    let share = ExportHandoff(
      action: .share, contentUri: video.absoluteString, mediaType: "video/mp4",
      displayName: "clip.mp4")
    let open = ExportHandoff(
      action: .openWith, contentUri: pdf.absoluteString, mediaType: "application/pdf",
      displayName: "report.pdf")

    try await launcher().deliver(share)
    try await launcher().deliver(open)

    #expect(sheet.requests.count == 2)
    #expect(player.requests.isEmpty)
    #expect(finishedHandoffs == [share, open])
  }

  @Test("should throw for a save handed off, showing nothing")
  func handOffOfSaveThrows() async throws {
    let ticket = ExportHandoff(
      action: .save, contentUri: exportDir.appending(path: "a.pdf").absoluteString,
      mediaType: "application/pdf", displayName: "report.pdf")

    await #expect(throws: NotAHandOffError.self) { try await self.launcher().deliver(ticket) }
    #expect(sheet.requests.isEmpty && finishedHandoffs.isEmpty)
  }

  @Test("should save the request's item as the document it names, through the picker")
  func saves() async throws {
    let request = ExportSaveRequest(
      attachmentId: "item-1", mediaType: "application/pdf", fileName: "report.pdf")

    let result = try await launcher().save(request)

    #expect(result == .saved)
    try #require(saves.count == 1 && picker.exported.count == 1)
    #expect(saves[0] == "item-1")
    #expect(picker.exported[0].file.lastPathComponent == "report.pdf")
    #expect(savedDocumentUris[0] == picker.exported[0].file.absoluteString)
  }

  @Test("should answer a refused save as refused, and a cancelled picker as nil")
  func refusedAndCancelled() async throws {
    let request = ExportSaveRequest(
      attachmentId: "item-1", mediaType: "image/jpeg", fileName: "photo.jpg")

    answerSave(.refused(reason: .locked))
    #expect(try await launcher().save(request) == .refused(reason: .locked))
    #expect(picker.exported.isEmpty)

    answerSave(.saved)
    picker.picked = false
    #expect(try await launcher().save(request) == nil)
    #expect(picker.exported.count == 1)
  }

  // MARK: - Waiting for the app's presentations to settle

  /// A settle that holds each presentation until the test lets it go.
  @MainActor
  private final class HeldSettle {
    private(set) var waiting = 0
    private var held: [CheckedContinuation<Void, Never>] = []

    func wait() async {
      waiting += 1
      await withCheckedContinuation { held.append($0) }
    }

    func release() {
      for continuation in held { continuation.resume() }
      held.removeAll()
    }
  }

  @Test("should show the share sheet only once what was over the app has settled")
  func shareSheetWaitsToSettle() async throws {
    let settle = HeldSettle()
    let presenter = SettledShareSheetPresenter(presenter: sheet, settle: { await settle.wait() })
    let request = try ExportShareSheet.request(
      for: ExportHandoff(
        action: .share,
        contentUri: exportDir.appending(path: "1b2c3d4e-0000-4000-8000-000000000001.pdf")
          .absoluteString,
        mediaType: "application/pdf", displayName: "report.pdf"),
      directory: directory)

    let presenting = Task { await presenter.present(request) }
    #expect(await waitUntil { settle.waiting == 1 })
    #expect(sheet.requests.isEmpty)

    settle.release()
    await presenting.value
    #expect(sheet.requests.count == 1)
  }

  @Test("should show the video player only once what was over the app has settled")
  func videoPlayerWaitsToSettle() async throws {
    let settle = HeldSettle()
    let presenter = SettledVideoPlayerPresenter(presenter: player, settle: { await settle.wait() })
    let file = exportDir.appending(path: "0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c12.mp4")
    let request = try ExportVideoPlayer.request(
      for: ExportHandoff(
        action: .openWith, contentUri: file.absoluteString, mediaType: "video/mp4",
        displayName: "clip.mp4"),
      directory: directory)

    let presenting = Task { await presenter.present(request) }
    #expect(await waitUntil { settle.waiting == 1 })
    #expect(player.requests.isEmpty)

    settle.release()
    await presenting.value
    #expect(player.requests.count == 1)
  }

  @Test("should take the video player down at the lock, through the settling presenter too")
  func closesVideoPlayerForLock() {
    let settled = SettledVideoPlayerPresenter(presenter: player, settle: {})

    settled.closeForLock()
    (launcher() as? ExportPlayerCleanup)?.closeForLock()

    #expect(player.closedForLock == 2)
  }

  @Test("should show the document picker only once what was over the app has settled")
  func documentPickerWaitsToSettle() async throws {
    let settle = HeldSettle()
    let presenter = SettledDocumentExportPresenter(
      presenter: picker, settle: { await settle.wait() })
    let file = folder.url.appending(path: "report.pdf")
    try Data("saved".utf8).write(to: file)

    let presenting = Task { await presenter.presentExport(of: file) }
    #expect(await waitUntil { settle.waiting == 1 })
    #expect(picker.exported.isEmpty)

    settle.release()
    #expect(await presenting.value)
    #expect(picker.exported.map(\.file) == [file])
  }

  @Test("should not wait when nothing is over the app, or there is no window")
  func settleReturnsWithNoTransition() async {
    let host = UIViewController()
    #expect(PresentationSettle.transition(over: host) == nil)

    await PresentationSettle.wait(over: { host })
    await PresentationSettle.wait(over: { nil })
  }
}
