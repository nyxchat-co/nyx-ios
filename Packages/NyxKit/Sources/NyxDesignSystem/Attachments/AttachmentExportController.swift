import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// The export menu of one item: the actions it offers, in the order the menu lists them, the
/// confirmation an "Open with" or a "Share" of it asks for first (`docs/protocols/attachments.md`,
/// "On the device"), and the document a "Save to device" creates, named and typed by the data layer
/// from what the bytes are ; there whenever the menu lists the save. nyx-android's `ExportMenuUi`.
public struct ExportMenuUi: Sendable, Hashable {
  public var item: AttachmentUi
  public var actions: [ExportAction]
  public var warning: ExportWarning
  public var save: SaveDocument?

  public init(
    item: AttachmentUi, actions: [ExportAction], warning: ExportWarning, save: SaveDocument?
  ) {
    self.item = item
    self.actions = actions
    self.warning = warning
    self.save = save
  }
}

/// "Open with" or "Share" of `attachmentId`, waiting for the user to confirm `warning`.
public struct ExportConfirmationUi: Sendable, Hashable {
  public var attachmentId: String
  public var action: ExportAction
  public var warning: ExportWarning

  public init(attachmentId: String, action: ExportAction, warning: ExportWarning) {
    self.attachmentId = attachmentId
    self.action = action
    self.warning = warning
  }
}

/// "Save to device" of `attachmentId`: the document it is saved as, of `mediaType` (what the
/// item's bytes are, or `application/octet-stream`) and named `fileName` until the user renames
/// it, both from the item's `SaveDocument`. nyx-android's `ExportSaveRequest`. Its description
/// names the id only: the name and the type stay out of a log.
public struct ExportSaveRequest: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var attachmentId: String
  public var mediaType: String
  public var fileName: String

  public init(attachmentId: String, mediaType: String, fileName: String) {
    self.attachmentId = attachmentId
    self.mediaType = mediaType
    self.fileName = fileName
  }

  public var description: String { "ExportSaveRequest(attachmentId=\(attachmentId))" }
  public var debugDescription: String { description }
}

/// What the screen starts through its launcher: a hand-off to "Open with" or "Share" through the
/// share sheet, or a save through the document picker.
public enum ExportLaunch: Sendable, Hashable {
  case ticket(ExportHandoff)
  case save(ExportSaveRequest)
}

/// Where an export stands on a screen, held by its view model.
public struct AttachmentExportUi: Sendable, Hashable {
  /// The menu on screen, if any.
  public var menu: ExportMenuUi?
  /// The confirmation on screen, if any.
  public var confirmation: ExportConfirmationUi?
  /// What the screen is to start, once; nil once it started it or could not.
  public var launch: ExportLaunch?
  /// What the screen started and waits on: a hand-off until its share sheet is gone, a save until
  /// its document picker is.
  public var awaiting: ExportLaunch?
  /// A copy or a save is being prepared.
  public var preparing: Bool

  /// The menu or its confirmation is on screen, which the screen blurs its content behind.
  public var isModalVisible: Bool { menu != nil || confirmation != nil }

  public init(
    menu: ExportMenuUi? = nil,
    confirmation: ExportConfirmationUi? = nil,
    launch: ExportLaunch? = nil,
    awaiting: ExportLaunch? = nil,
    preparing: Bool = false
  ) {
    self.menu = menu
    self.confirmation = confirmation
    self.launch = launch
    self.awaiting = awaiting
    self.preparing = preparing
  }
}

/// Takes a received item out of the app at the user's tap (`docs/protocols/attachments.md`, "On the
/// device"), for the chat and for the viewer alike.
///
/// 1. `open(_:)` asks what the item offers and raises the menu with it.
/// 2. "Open with" and "Share" ask for the item's confirmation first, when it has one
///    (`confirm()`, `dismissConfirmation()`), then copy the item and have the screen start the
///    hand-off (`ExportLaunch.ticket`) through its launcher (`launch(with:)`), which offers the
///    copy through the share sheet and ends the hand-off once the sheet is gone, so the copy goes
///    then.
/// 3. "Save to device" has the screen start the save (`ExportLaunch.save`) through its launcher,
///    which writes the item into a document of its own and raises the document picker over it.
///
/// The use case checks every action again, whatever the menu showed. A refusal or a failure is
/// told through `onMessage` as a string key; nothing is told while the session is locked, since
/// the PIN screen says so. One export runs at a time: a tap while one is being prepared is dropped,
/// and `AttachmentExportUi.preparing` shows that one is.
///
/// Something starts in another app only while the screen is active (`onScreenActive(_:)`): a
/// hand-off whose copy is ready after the user left the screen is not started when they come
/// back, possibly after the copy has expired, but its copy is deleted at once.
///
/// Its jobs are jobs of `scope`, the screen's view model, as Android's run in `viewModelScope`.
@MainActor
@Observable
public final class AttachmentExportController {
  /// Where the export stands.
  public private(set) var state = AttachmentExportUi()

  @ObservationIgnored private weak var scope: BaseViewModel?
  @ObservationIgnored private let exportAttachment:
    any UseCase<ExportAttachmentRequest, ExportAttachmentResult>
  @ObservationIgnored private let onMessage: @MainActor (L10nKey) -> Void
  @ObservationIgnored private let log = NyxLog(.attachments)

  /// The export in flight, from the moment it is launched until it ends: Android's
  /// `job?.isActive`.
  @ObservationIgnored private var isExporting = false

  /// The action `open` was asked to choose, taken up when the export that raised the menu ends,
  /// since a hand-off is an export of its own.
  @ObservationIgnored private var deferredChoice: ExportAction?

  /// Whether the screen is active, as it reports through `onScreenActive(_:)`.
  @ObservationIgnored private var screenActive = false

  /// The menu's order: the two that leave for another app, then the save.
  static let menuOrder: [ExportAction] = [.openWith, .share, .save]

  public init(
    scope: BaseViewModel,
    exportAttachment: any UseCase<ExportAttachmentRequest, ExportAttachmentResult>,
    onMessage: @escaping @MainActor (L10nKey) -> Void
  ) {
    self.scope = scope
    self.exportAttachment = exportAttachment
    self.onMessage = onMessage
  }

  /// Raises the menu of `item` with what it offers; nothing for an item that offers nothing. A
  /// save is listed only with the document it creates. A `preselected` action is chosen once the
  /// menu's export has ended, for a screen that has its own button for it; one the item does not
  /// offer is dropped.
  public func open(_ item: AttachmentUi, preselected: ExportAction? = nil) {
    guard item.actions.contains(.export) else { return }
    exportOnce { [weak self] in
      guard let self else { return }
      guard case .offered(let options) = try await exportAttachment(.options(attachmentId: item.id))
      else { return }
      let actions = Self.listed(options)
      if actions.isEmpty {
        log.debug("Nothing to export")
        return
      }
      // A screen with its own button never shows the menu: an action the item does not offer is dropped
      if let preselected, !actions.contains(preselected) { return }
      state.menu = ExportMenuUi(
        item: item, actions: actions, warning: options.warning, save: options.save)
      deferredChoice = preselected
    }
  }

  /// What the menu of `item` would list, for a screen that has its own buttons for those actions;
  /// empty for an item that offers nothing, and when it cannot be read.
  public func offered(_ item: AttachmentUi) async -> [ExportAction] {
    guard item.actions.contains(.export) else { return [] }
    do {
      guard case .offered(let options) = try await exportAttachment(.options(attachmentId: item.id))
      else { return [] }
      return Self.listed(options)
    } catch is CancellationError {
      return []
    } catch {
      log.warning("Export options not read: \(errorTypeName(error))")
      return []
    }
  }

  /// The actions of `options` in the menu's order; a save only with the document it creates.
  private static func listed(_ options: ExportOptions) -> [ExportAction] {
    menuOrder.filter {
      options.actions.contains($0) && ($0 != .save || options.save != nil)
    }
  }

  public func dismissMenu() {
    state.menu = nil
  }

  /// `action` from the menu: a save has the screen start it as the menu's document, and an "Open
  /// with" or a "Share" asks for the item's confirmation, or hands the item over at once when it
  /// has none.
  public func choose(_ action: ExportAction) {
    guard let menu = state.menu, menu.actions.contains(action) else { return }
    state.menu = nil
    let item = menu.item
    switch action {
    case .save:
      if let document = menu.save {
        state.launch = .save(
          ExportSaveRequest(
            attachmentId: item.id, mediaType: document.mediaType, fileName: document.fileName))
      }
    case .openWith, .share:
      if menu.warning == .none {
        deliver(attachmentId: item.id, action: action)
      } else {
        state.confirmation = ExportConfirmationUi(
          attachmentId: item.id, action: action, warning: menu.warning)
      }
    }
  }

  /// The user confirmed: the item is copied and handed over.
  public func confirm() {
    guard let confirmation = state.confirmation else { return }
    state.confirmation = nil
    deliver(attachmentId: confirmation.attachmentId, action: confirmation.action)
  }

  /// The user said no: nothing is copied and nothing leaves.
  public func dismissConfirmation() {
    state.confirmation = nil
  }

  /// The screen became active (`active` true) or stopped being. Leaving drops what the screen had
  /// not started yet, so it does not start later out of context: a hand-off's copy is deleted at
  /// once, and a save is not written. What the screen started goes on.
  public func onScreenActive(_ active: Bool) {
    screenActive = active
    guard !active, let launch = state.launch else { return }
    state.launch = nil
    log.debug("Screen left before the export started")
    if case .ticket(let ticket) = launch { finish(ticket) }
  }

  /// Starts `AttachmentExportUi.launch` through `launcher`, the screen's, once; nothing when there
  /// is nothing to start. With no launcher nothing takes it, Android's `ActivityNotFoundException`:
  /// a hand-off's copy is deleted at once, and the action's failure is said.
  ///
  /// A hand-off waits in `AttachmentExportUi.awaiting` until the launcher returns, its share sheet
  /// gone and the hand-off ended by the launcher. One the launcher throws on may not have ended, so
  /// it is ended here, and fails as when no app takes it.
  ///
  /// A save waits there until the launcher returns too, and runs as the one export in flight,
  /// shown as preparing from the moment the item is written until the document picker is gone,
  /// which covers the screen meanwhile: "Saved" once the user picked where it went, the save's
  /// failure on a refusal, and nothing when they cancelled the picker.
  public func launch(with launcher: (any AttachmentExportLauncher)?) {
    guard let launch = state.launch else { return }
    state.launch = nil
    guard let launcher else {
      log.debug("No app takes the export")
      launchFailed(launch)
      return
    }
    switch launch {
    case .ticket(let ticket): present(ticket, with: launcher)
    case .save(let request): save(request, with: launcher)
    }
  }

  /// Nothing took `launch`: a hand-off's copy is deleted at once.
  private func launchFailed(_ launch: ExportLaunch) {
    switch launch {
    case .ticket(let ticket):
      finish(ticket)
      onMessage(ticket.action == .openWith ? .attachmentExportNoApp : .attachmentExportShareFailed)
    case .save:
      onMessage(.attachmentExportSaveFailed)
    }
  }

  /// Offers `ticket`'s copy through `launcher`, which ends the hand-off once its share sheet is
  /// gone.
  private func present(_ ticket: ExportHandoff, with launcher: any AttachmentExportLauncher) {
    guard let scope else { return }
    state.awaiting = .ticket(ticket)
    scope.launchWithErrorHandling { [weak self] in
      defer { self?.returned(.ticket(ticket)) }
      do {
        try await launcher.deliver(ticket)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The type only: the copy's URL and name stay out of the log
        self?.log.debug("No app takes the export: \(errorTypeName(error))")
        self?.launchFailed(.ticket(ticket))
      }
    }
  }

  /// Saves `request` through `launcher`, which writes it and raises the document picker over it.
  private func save(_ request: ExportSaveRequest, with launcher: any AttachmentExportLauncher) {
    exportOnce(preparing: true) { [weak self] in
      self?.state.awaiting = .save(request)
      defer { self?.returned(.save(request)) }
      let result = try await launcher.save(request)
      guard let self else { return }
      switch result {
      case .saved: onMessage(.attachmentExportSaved)
      case .refused(let reason): refused(reason, message: .attachmentExportSaveFailed)
      // nil: the user cancelled the picker, which saves nothing and says nothing
      default: break
      }
    }
  }

  /// The launcher returned from `launch`: nothing waits on it any more.
  private func returned(_ launch: ExportLaunch) {
    if state.awaiting == launch { state.awaiting = nil }
  }

  /// Copies the item for `action` and has the screen start the hand-off, or, when the user left
  /// the screen while it was being copied, deletes the copy at once.
  private func deliver(attachmentId: String, action: ExportAction) {
    exportOnce(preparing: true) { [weak self] in
      guard let self else { return }
      switch try await exportAttachment(.deliver(attachmentId: attachmentId, action: action)) {
      case .handedOff(let ticket):
        if screenActive {
          state.launch = .ticket(ticket)
        } else {
          log.debug("Screen left before the hand-off was ready")
          finish(ticket)
        }
      case .refused(let reason):
        refused(
          reason,
          message: action == .openWith ? .attachmentExportOpenFailed : .attachmentExportShareFailed)
      default: break
      }
    }
  }

  /// The copy of `ticket` goes; this runs even while another export is being prepared.
  private func finish(_ ticket: ExportHandoff) {
    let exportAttachment = exportAttachment
    let log = log
    scope?.launchWithErrorHandling {
      do {
        _ = try await exportAttachment(.finished(ticket: ticket))
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The type only: the copy still goes at its 10 minutes and at the lock
        log.warning("Export copy not deleted: \(errorTypeName(error))")
      }
    }
  }

  private func refused(_ reason: ExportRefusal, message: L10nKey) {
    log.debug("Export refused: \(reason.rawValue)")
    // The PIN screen tells a locked session; anything else gets the action's short line
    if reason != .locked { onMessage(message) }
  }

  /// Runs `block` as the one export in flight; a second while one runs is dropped. A `preparing`
  /// one, a copy or a save, is shown as `AttachmentExportUi.preparing` while it runs.
  private func exportOnce(
    preparing: Bool = false, _ block: @escaping @MainActor () async throws -> Void
  ) {
    guard !isExporting, let scope else { return }
    isExporting = true
    if preparing { state.preparing = true }
    scope.launchWithErrorHandling { [weak self] in
      defer {
        self?.isExporting = false
        if preparing { self?.state.preparing = false }
        if let action = self?.deferredChoice {
          self?.deferredChoice = nil
          self?.choose(action)
        }
      }
      do {
        try await block()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        self?.log.warning("Export failed: \(errorTypeName(error))")
        self?.onMessage(.attachmentStateUnopenable)
      }
    }
  }
}
