import NyxAttachments
import NyxDesignSystem
import NyxDomain
import UIKit

/// The screens' export launcher (`AttachmentExportLauncher`, `docs/protocols/attachments.md`, "On
/// the device") over the attachment layer's share sheet and document picker exports, each launch
/// forwarded unchanged: "Open with" and "Share" through `ShareSheetExport.present(_:)`, "Save to
/// device" through `DocumentPickerExport.save(attachmentId:as:)`, and a video's "Open with" through
/// the system player (`VideoPlayerExport.present(_:)`), as Android's starts the device's default
/// player. The app lock closes that player (`ExportPlayerCleanup`).
///
/// The export's menu and confirmation are drawn over the screen and are gone before the export asks
/// for a launch (`AttachmentExportController.choose(_:)` and `confirm()` take them down first). The
/// app's presenters also wait for a view controller still coming or going over the app, such as a
/// picker's sheet being dismissed, before they present (`PresentationSettle`), so UIKit never
/// refuses the share sheet, the player or the document picker for it.
@MainActor
public final class ExportLauncher: AttachmentExportLauncher {
  private let shareSheet: ShareSheetExport
  private let documentPicker: DocumentPickerExport
  private let videoPlayer: VideoPlayerExport

  init(
    shareSheet: ShareSheetExport, documentPicker: DocumentPickerExport,
    videoPlayer: VideoPlayerExport
  ) {
    self.shareSheet = shareSheet
    self.documentPicker = documentPicker
    self.videoPlayer = videoPlayer
  }

  /// The app's launcher: the export's copies in `directory`, the sheets presented over `host`'s
  /// topmost view controller once nothing over it is coming or going, and the app's own `players`
  /// paused while the system player is up.
  convenience init(
    exports: any AttachmentExportRepository, directory: ExportDirectory,
    players: AttachmentPlayers, host: @escaping () -> UIViewController?
  ) {
    let settle: @MainActor () async -> Void = { await PresentationSettle.wait(over: host) }
    self.init(
      shareSheet: ShareSheetExport(
        exports: exports, directory: directory,
        presenter: SettledShareSheetPresenter(
          presenter: ActivityShareSheetPresenter(host: host), settle: settle)),
      documentPicker: DocumentPickerExport(
        exports: exports, directory: directory,
        presenter: SettledDocumentExportPresenter(
          presenter: DocumentPickerPresenter(host: host), settle: settle)),
      videoPlayer: VideoPlayerExport(
        exports: exports, directory: directory,
        presenter: SettledVideoPlayerPresenter(
          presenter: SystemVideoPlayerPresenter(host: host, players: players), settle: settle)))
  }

  public func deliver(_ ticket: ExportHandoff) async throws {
    if VideoPlayerExport.plays(ticket) {
      try await videoPlayer.present(ticket)
    } else {
      try await shareSheet.present(ticket)
    }
  }

  public func save(_ request: ExportSaveRequest) async throws -> ExportAttachmentResult? {
    try await documentPicker.save(
      attachmentId: request.attachmentId,
      as: SaveDocument(fileName: request.fileName, mediaType: request.mediaType))
  }
}

/// The app lock takes the system player of a video's "Open with" down.
extension ExportLauncher: ExportPlayerCleanup {
  public func closeForLock() {
    videoPlayer.closeForLock()
  }
}

/// A share sheet presenter that waits for `settle` before it presents.
@MainActor
final class SettledShareSheetPresenter: ShareSheetPresenting {
  private let presenter: any ShareSheetPresenting
  private let settle: @MainActor () async -> Void

  init(presenter: any ShareSheetPresenting, settle: @escaping @MainActor () async -> Void) {
    self.presenter = presenter
    self.settle = settle
  }

  func present(_ request: ShareSheetRequest) async {
    await settle()
    await presenter.present(request)
  }
}

/// A video player presenter that waits for `settle` before it presents.
@MainActor
final class SettledVideoPlayerPresenter: VideoPlayerPresenting {
  private let presenter: any VideoPlayerPresenting
  private let settle: @MainActor () async -> Void

  init(presenter: any VideoPlayerPresenting, settle: @escaping @MainActor () async -> Void) {
    self.presenter = presenter
    self.settle = settle
  }

  func present(_ request: VideoPlayerRequest) async {
    await settle()
    await presenter.present(request)
  }

  func closeForLock() {
    presenter.closeForLock()
  }
}

/// A document picker presenter that waits for `settle` before it presents.
@MainActor
final class SettledDocumentExportPresenter: DocumentExportPresenting {
  private let presenter: any DocumentExportPresenting
  private let settle: @MainActor () async -> Void

  init(presenter: any DocumentExportPresenting, settle: @escaping @MainActor () async -> Void) {
    self.presenter = presenter
    self.settle = settle
  }

  func presentExport(of file: URL) async -> Bool {
    await settle()
    return await presenter.presentExport(of: file)
  }
}

/// Waits for what is coming or going over the app to settle, so a presentation that follows is not
/// refused for it.
@MainActor
enum PresentationSettle {
  /// The most transitions waited for, one after the other, before presenting anyway.
  static let maxTransitions = 4

  /// Returns once no view controller from `host`'s up is in a transition, at once when none is, or
  /// after `maxTransitions` of them.
  static func wait(over host: () -> UIViewController?) async {
    for _ in 0..<maxTransitions {
      guard let root = host(), let coordinator = transition(over: root) else { return }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumed = ResumedFlag()
        let resume = {
          guard !resumed.value else { return }
          resumed.value = true
          continuation.resume()
        }
        // Not queued, as for a transition that is not animated: its completion may never come
        if !coordinator.animate(alongsideTransition: nil, completion: { _ in resume() }) {
          resume()
        }
      }
    }
  }

  /// The transition of `root` or of a view controller it presents, the nearest first; nil when
  /// none is in one.
  static func transition(over root: UIViewController) -> (
    any UIViewControllerTransitionCoordinator
  )? {
    var current: UIViewController? = root
    while let controller = current {
      if let coordinator = controller.transitionCoordinator { return coordinator }
      current = controller.presentedViewController
    }
    return nil
  }

  /// The topmost view controller of the key window of the app's foreground scene; nil without
  /// one.
  static func keyWindowRoot() -> UIViewController? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }?
      .keyWindow?.rootViewController
  }

  /// Whether a continuation was resumed, on the main actor.
  private final class ResumedFlag {
    var value = false
  }
}
