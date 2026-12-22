import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import UIKit
import os

@testable import NyxAttachments

/// `ExportShareSheet` and `ShareSheetExport` (`docs/protocols/attachments.md`, "On the device"),
/// the iOS counterpart of `ExportIntents` and `ExportHandoffContract`: "Open with" offers the copy
/// to apps only, "Share" to every activity of the share sheet, each with the copy as its one item
/// of the claimed type and no text or subject, and the hand-off ends once the sheet is gone. The
/// port of nyx-android's `ExportIntentsTest`, case for case, against a stand-in for the share
/// sheet; iOS adds when `ActivityShareSheetPresenter` takes the sheet for gone, and that it shows
/// one at a time.
@MainActor
@Suite("ExportShareSheet", .timeLimit(.minutes(1)))
final class ExportShareSheetTests {
  private static let pdf = "application/pdf"
  private static let jpeg = "image/jpeg"

  private let folder = TemporaryFolder()
  private let exports = FakeExportRepository()
  private let sheet = FakeShareSheet()

  private var directory: ExportDirectory {
    ExportDirectory(
      directory: folder.url.appending(path: "tmp/exports", directoryHint: .isDirectory),
      clock: TestClock(), wallNow: { Date() }, elapsedRealtime: { .zero })
  }

  private var url: URL {
    folder.url.appending(path: "tmp/exports/0e5b7a52-0d3c-4a43-a0a6-6b5f7d0a3c11.pdf")
  }

  private func ticket(_ action: ExportAction, _ type: String) -> ExportHandoff {
    ExportHandoff(
      action: action, contentUri: url.absoluteString, mediaType: type, displayName: "report.pdf")
  }

  @Test("should open with an ACTION_VIEW of the URI and the claimed type, granting read only")
  func openWith() throws {
    let request = try ExportShareSheet.request(
      for: ticket(.openWith, Self.pdf), directory: directory)

    try #require(request.items.count == 1)
    #expect(request.items[0].url == url)
    #expect(request.items[0].claimedType == Self.pdf)
    #expect(request.activityItems.count == 1)
    #expect(request.excludedActivityTypes == ExportShareSheet.notOpeningWithAnApp)
    let leftOut: [UIActivity.ActivityType] = [
      .copyToPasteboard, .print, .saveToCameraRoll, .assignToContact, .airDrop, .mail, .message,
      UIActivity.ActivityType(rawValue: "com.apple.DocumentManagerUICore.SaveToFiles"),
    ]
    for activity in leftOut {
      #expect(request.excludedActivityTypes.contains(activity), "\(activity)")
    }
  }

  @Test(
    "should share an ACTION_SEND carrying the URI as its stream and nothing else, granting read only"
  )
  func share() throws {
    let request = try ExportShareSheet.request(
      for: ticket(.share, Self.jpeg), directory: directory)

    try #require(request.items.count == 1)
    #expect(request.items[0].url == url)
    #expect(request.items[0].claimedType == Self.jpeg)
    #expect(request.excludedActivityTypes.isEmpty)
  }

  @Test("should start open with as itself and share through the chooser, the grant carried over")
  func startsHandOff() async throws {
    let export = ShareSheetExport(exports: exports, directory: directory, presenter: sheet)
    let openWith = ticket(.openWith, Self.pdf)
    let share = ticket(.share, Self.jpeg)

    try await export.present(openWith)
    try await export.present(share)

    #expect(sheet.requests.map(\.excludedActivityTypes.isEmpty) == [false, true])
    #expect(sheet.requests.map { $0.items.map(\.url) } == [[url], [url]])
    #expect(exports.finishedHandoffs == [openWith, share])
    let controller = ActivityShareSheetPresenter.controller(for: try #require(sheet.requests.first))
    #expect(controller.excludedActivityTypes == ExportShareSheet.notOpeningWithAnApp)
  }

  @Test("should start no save as a hand-off")
  func noSave() async throws {
    let export = ShareSheetExport(exports: exports, directory: directory, presenter: sheet)

    await #expect(throws: NotAHandOffError.self) {
      try await export.present(self.ticket(.save, Self.pdf))
    }
    #expect(sheet.requests.isEmpty)
    #expect(exports.finishedHandoffs.isEmpty)
  }

  // MARK: - The share sheet of UIKit (iOS only)

  @Test(
    "should take the sheet for gone once an activity completed or it was dismissed, not when the user cancelled an activity"
  )
  func sheetGone() {
    let gone = OSAllocatedUnfairLock(initialState: 0)
    let completion = ActivityShareSheetPresenter.completion { gone.withLock { $0 += 1 } }

    completion(.mail, false, nil, nil)
    completion(.message, false, nil, TestFailure("not sent"))
    #expect(gone.withLock { $0 } == 0)
    completion(.copyToPasteboard, true, nil, nil)
    #expect(gone.withLock { $0 } == 1)
    completion(nil, false, nil, nil)
    #expect(gone.withLock { $0 } == 2)
  }

  @Test(
    "should show one share sheet at a time, over the topmost view controller, until its completion or until it is gone in code"
  )
  func oneSheetAtATime() async throws {
    let sheets = FakeSheetPresentation()
    let host = UIViewController()
    let presenter = ActivityShareSheetPresenter(host: { host }, presentSheet: sheets.present)
    let request = try ExportShareSheet.request(
      for: ticket(.share, Self.jpeg), directory: directory)

    let first = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 1 })
    await presenter.present(request)
    #expect(sheets.shown.count == 1, "no second sheet while one is up")
    let controller = try #require(sheets.shown[0].sheet as? UIActivityViewController)
    #expect(sheets.shown[0].host === host)
    controller.completionWithItemsHandler?(nil, false, nil, nil)
    await first.value

    let second = Task { await presenter.present(request) }
    #expect(await waitUntil { sheets.shown.count == 2 })
    sheets.shown[1].gone()
    await second.value
  }

  @Test("should end the hand-off of a share sheet UIKit does not present, at once")
  func notPresented() async throws {
    // A view controller out of any window, which UIKit presents nothing over
    let presenter = ActivityShareSheetPresenter(host: { UIViewController() })
    let export = ShareSheetExport(exports: exports, directory: directory, presenter: presenter)
    let share = ticket(.share, Self.jpeg)

    try await export.present(share)

    #expect(exports.finishedHandoffs == [share])
  }

  @Test("should take a sheet released without its callbacks for gone")
  func released() async {
    let released = OSAllocatedUnfairLock(initialState: false)
    do {
      let controller = UIViewController()
      SheetPresentation.whenReleased(controller) { released.withLock { $0 = true } }
    }

    #expect(await waitUntil { released.withLock { $0 } })
  }
}
