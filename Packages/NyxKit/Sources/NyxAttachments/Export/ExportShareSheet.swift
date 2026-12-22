import Foundation
import NyxDomain
import UIKit
import UniformTypeIdentifiers
import os

/// A copy in `ExportDirectory` as the share sheet offers it to another app
/// (`docs/protocols/attachments.md`, "On the device"): the iOS counterpart of nyx-android's
/// `ExportFileProvider` (`data/attachments/export/ExportFileProvider.kt`). It hands over the copy's
/// file only while this process's `ExportDirectory` tracks it and it is within its 10 minutes
/// (`ExportDirectory.isServable(_:)`), and nothing once the other app returned, the lock swept or
/// the 10 minutes passed. It carries the claimed type, which `ExportPolicy` allowed, never the
/// sniffed one, and no subject or text: the file is all that goes.
final class ExportItemSource: NSObject, UIActivityItemSource, Sendable {
  let url: URL
  let claimedType: String
  private let directory: ExportDirectory

  init(url: URL, claimedType: String, directory: ExportDirectory) {
    self.url = url
    self.claimedType = claimedType
    self.directory = directory
  }

  func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController)
    -> Any
  {
    url
  }

  func activityViewController(
    _ activityViewController: UIActivityViewController,
    itemForActivityType activityType: UIActivity.ActivityType?
  ) -> Any? {
    item()
  }

  func activityViewController(
    _ activityViewController: UIActivityViewController,
    dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?
  ) -> String {
    typeIdentifier
  }

  func activityViewController(
    _ activityViewController: UIActivityViewController,
    subjectForActivityType activityType: UIActivity.ActivityType?
  ) -> String {
    ""
  }

  /// The copy, while it is served; nil otherwise.
  func item() -> URL? {
    directory.isServable(url) ? url : nil
  }

  /// The claimed type as a type identifier; plain data for a type the system does not know, which
  /// it would otherwise name by a dynamic identifier.
  var typeIdentifier: String {
    guard let type = UTType(mimeType: claimedType), !type.isDynamic else {
      return UTType.data.identifier
    }
    return type.identifier
  }
}

/// What the share sheet of one hand-off shows: its one item, and the activities it leaves out.
@MainActor
public struct ShareSheetRequest {
  let items: [ExportItemSource]
  public let excludedActivityTypes: [UIActivity.ActivityType]

  /// The items, as `UIActivityViewController` takes them.
  public var activityItems: [Any] { items }
}

/// The share sheets that hand a copy from `ExportDirectory` to another app
/// (`docs/protocols/attachments.md`, "On the device"): the iOS counterpart of nyx-android's
/// `ExportIntents` and `ExportHandoffContract` (`data/attachments/export/ExportIntents.kt`).
/// - **"Open with"** offers the copy to apps only: the share sheet without the system's own
///   activities that keep or send a copy of it elsewhere (copy, print, save to Photos, Save to
///   Files, contacts, reading list, AirDrop, Mail, Messages and the social services, markup).
/// - **"Share"** offers it to every activity of the share sheet, as Android's chooser over
///   `ACTION_SEND` does.
///
/// Each carries the copy as its one item, of the claimed type, with no text, subject or title.
enum ExportShareSheet {
  /// The system's Save to Files activity, which keeps a copy in Files; UIKit has no public
  /// constant for it.
  static let saveToFiles = UIActivity.ActivityType(
    rawValue: "com.apple.DocumentManagerUICore.SaveToFiles")

  /// The system activities "Open with" leaves out: none of them opens the file in another app.
  static let notOpeningWithAnApp: [UIActivity.ActivityType] = [
    .copyToPasteboard, .print, .saveToCameraRoll, saveToFiles, .assignToContact,
    .addToReadingList, .airDrop, .mail, .message, .postToFacebook, .postToTwitter, .postToWeibo,
    .postToTencentWeibo, .postToVimeo, .postToFlickr, .markupAsPDF, .sharePlay,
    .collaborationInviteWithLink, .collaborationCopyLink,
  ]

  /// The share sheet of `ticket`, whose copy `directory` serves.
  ///
  /// - Throws: `NotAHandOffError` for `ExportAction.save`; `DocumentUnavailableError` for a
  ///   hand-off whose URL is not one.
  @MainActor
  static func request(for ticket: ExportHandoff, directory: ExportDirectory) throws
    -> ShareSheetRequest
  {
    guard let url = URL(string: ticket.contentUri) else { throw DocumentUnavailableError() }
    let item = ExportItemSource(url: url, claimedType: ticket.mediaType, directory: directory)
    switch ticket.action {
    case .openWith:
      return ShareSheetRequest(items: [item], excludedActivityTypes: notOpeningWithAnApp)
    case .share:
      return ShareSheetRequest(items: [item], excludedActivityTypes: [])
    case .save:
      throw NotAHandOffError()
    }
  }
}

/// Shows a share sheet: `ActivityShareSheetPresenter` outside tests.
@MainActor
public protocol ShareSheetPresenting: AnyObject {
  /// Shows the share sheet of `request` and returns once it is gone, whatever the user did there;
  /// at once, with nothing shown, when it cannot be shown.
  func present(_ request: ShareSheetRequest) async
}

/// "Open with" and "Share" of a hand-off (`docs/protocols/attachments.md`, "On the device"): its
/// copy offered through the share sheet, and the hand-off reported finished once the sheet is gone,
/// so the copy goes at once. The iOS counterpart of starting nyx-android's `ExportHandoffContract`.
@MainActor
public final class ShareSheetExport {
  private let exports: any AttachmentExportRepository
  private let directory: ExportDirectory
  private let presenter: any ShareSheetPresenting

  public init(
    exports: any AttachmentExportRepository, directory: ExportDirectory,
    presenter: any ShareSheetPresenting
  ) {
    self.exports = exports
    self.directory = directory
    self.presenter = presenter
  }

  /// Offers `ticket`'s copy through the share sheet, and ends the hand-off once it is gone.
  ///
  /// - Throws: `NotAHandOffError` for a save, before anything shows; what ending the hand-off
  ///   throws.
  public func present(_ ticket: ExportHandoff) async throws {
    let request = try ExportShareSheet.request(for: ticket, directory: directory)
    await presenter.present(request)
    try await exports.finished(ticket: ticket)
  }
}

/// The share sheet of UIKit, presented over the topmost view controller `host` gives. One shows at
/// a time: a request while one is up returns at once, as does one UIKit does not present.
@MainActor
public final class ActivityShareSheetPresenter: ShareSheetPresenting {
  private let host: () -> UIViewController?
  private let presentSheet: PresentSheet
  private var isPresenting = false

  public convenience init(host: @escaping () -> UIViewController?) {
    self.init(host: host, presentSheet: SheetPresentation.present)
  }

  /// A presenter that shows its share sheets through `presentSheet`.
  init(host: @escaping () -> UIViewController?, presentSheet: @escaping PresentSheet) {
    self.host = host
    self.presentSheet = presentSheet
  }

  public func present(_ request: ShareSheetRequest) async {
    guard !isPresenting, let host = host() else { return }
    isPresenting = true
    defer { isPresenting = false }
    let top = SheetPresentation.top(of: host)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let dismissed = ResumeOnce(continuation)
      let controller = Self.controller(for: request)
      if let popover = controller.popoverPresentationController {
        popover.sourceView = top.view
        popover.sourceRect = CGRect(
          x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        popover.permittedArrowDirections = []
      }
      controller.completionWithItemsHandler = Self.completion { dismissed.resume(()) }
      presentSheet(controller, top) { dismissed.resume(()) }
    }
  }

  /// The controller of `request`: its items, and the activities it leaves out.
  static func controller(for request: ShareSheetRequest) -> UIActivityViewController {
    let controller = UIActivityViewController(
      activityItems: request.activityItems, applicationActivities: nil)
    controller.excludedActivityTypes = request.excludedActivityTypes
    return controller
  }

  /// The share sheet's completion, which calls `dismissed` once the sheet is gone: after an
  /// activity that completed, or the sheet dismissed with none. An activity the user cancelled
  /// also completes, with its type, but leaves the sheet up to pick another.
  static func completion(_ dismissed: @escaping @Sendable () -> Void)
    -> UIActivityViewController.CompletionWithItemsHandler
  {
    { activityType, completed, _, _ in
      if completed || activityType == nil { dismissed() }
    }
  }
}

/// How a sheet is presented over a view controller, its last argument called once the sheet is
/// gone without its own callbacks: `SheetPresentation.present(_:over:gone:)` outside tests.
typealias PresentSheet =
  @MainActor (UIViewController, UIViewController, @escaping @Sendable () -> Void) -> Void

/// The share sheet and the document picker, presented over the app. Their own callbacks never come
/// when UIKit does not present them, as over a view controller that is presenting another one or
/// is out of its window, nor when they are dismissed in code, so each also reports when it is
/// gone without them.
@MainActor
enum SheetPresentation {
  /// The view controller to present over: the topmost one `host` presents that is not being
  /// dismissed.
  static func top(of host: UIViewController) -> UIViewController {
    var top = host
    while let presented = top.presentedViewController, !presented.isBeingDismissed {
      top = presented
    }
    return top
  }

  /// Presents `controller` over `host`, and calls `gone` at once when `host` cannot present it
  /// (it is out of a window, or already presents something), and once the controller is released,
  /// as after a dismissal in code. UIKit presents a remote view such as the document picker only
  /// when its service connects, so `presentingViewController` is nil right after `present` and
  /// says nothing; the release is what reports a picker that never comes up.
  static func present(
    _ controller: UIViewController, over host: UIViewController,
    gone: @escaping @Sendable () -> Void
  ) {
    whenReleased(controller, gone)
    guard host.viewIfLoaded?.window != nil, host.presentedViewController == nil else {
      return gone()
    }
    host.present(controller, animated: true)
  }

  /// Calls `released` once `controller` is released.
  static func whenReleased(
    _ controller: UIViewController, _ released: @escaping @Sendable () -> Void
  ) {
    objc_setAssociatedObject(
      controller, &releaseWatchKey, ReleaseWatch(released), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
  }
}

/// What `SheetPresentation.whenReleased(_:_:)` keeps on its view controller, released with it.
private final class ReleaseWatch {
  private let released: @Sendable () -> Void

  init(_ released: @escaping @Sendable () -> Void) {
    self.released = released
  }

  deinit {
    released()
  }
}

/// The key a `ReleaseWatch` is kept under on its view controller: only its address is read.
nonisolated(unsafe) private var releaseWatchKey: UInt8 = 0

/// A continuation resumed by the first of the calls that may come, and by no later one.
final class ResumeOnce<Value: Sendable>: Sendable {
  private let continuation: OSAllocatedUnfairLock<CheckedContinuation<Value, Never>?>

  init(_ continuation: CheckedContinuation<Value, Never>) {
    self.continuation = OSAllocatedUnfairLock(initialState: continuation)
  }

  func resume(_ value: Value) {
    continuation.withLock { pending in
      defer { pending = nil }
      return pending
    }?.resume(returning: value)
  }
}
