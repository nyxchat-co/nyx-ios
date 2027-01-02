import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxLogicTestSupport
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The export of a received item from the chat or the viewer (`docs/protocols/attachments.md`, "On
/// the device"): the menu lists what the item offers, an "Open with" or a "Share" of a file asks
/// first and hands the item over only after Continue, the copy goes once its share sheet is gone, a
/// save is started with the name and the type the options give and says it is saved once the user
/// picked where it went, and each refusal or failure says its short line, a locked session none. A
/// copy or a save shows as preparing while it runs, and nothing starts in another app once the user
/// has left the screen: a copy ready by then is deleted at once. nyx-android's
/// `AttachmentExportControllerTest`, case for case.
///
/// Android's mocked `ExportAttachmentUseCase` is the real use case over a
/// `FakeAttachmentExportRepository`, so a request the controller makes is the repository call it
/// maps to; its `TestScope` is a `BaseViewModel`; a `CompletableDeferred` answer is a `TestGate`
/// the stub waits on, and `runCurrent()` waits until the stub was reached. Android's screen
/// reporting a launch and its result is `launch(with:)` over a `RecordingExportLauncher`, which
/// ends a hand-off and writes a save through the same repository, as the attachment layer's share
/// sheet and document picker do on iOS: the other app returning is the sheet going, and the
/// document the user created is the one the launcher writes before its picker shows.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class AttachmentExportControllerTests {
  private static let item = "item-1"
  private static let pdf = "application/pdf"
  private static let zip = "application/zip"

  /// What a save of `fileItem` creates when its bytes are a ZIP: not its own name or claimed type.
  private static let saved = SaveDocument(fileName: "report.zip", mediaType: zip)

  /// The save of `saved`, and the document the launcher writes it into.
  private static let saveRequest = ExportSaveRequest(
    attachmentId: item, mediaType: zip, fileName: "report.zip")
  private static let document = RecordingExportLauncher.document(for: saveRequest)

  private static let fileItem = AttachmentUi(
    id: item,
    messageId: "message-1",
    kind: .file,
    claimedKind: .file,
    mediaType: pdf,
    sniffedType: pdf,
    shownMediaType: pdf,
    typeMismatch: false,
    aspectRatio: nil,
    durationMs: nil,
    size: 184_000,
    name: "report.pdf",
    waveform: nil,
    state: .available,
    progress: nil,
    isOwn: false,
    previewRef: nil,
    contentRef: nil,
    actions: [.export],
    status: nil)

  private static let photoItem: AttachmentUi = {
    var photo = fileItem
    photo.kind = .image
    photo.claimedKind = .image
    photo.mediaType = "image/jpeg"
    photo.sniffedType = "image/jpeg"
    photo.shownMediaType = "image/jpeg"
    photo.name = nil
    photo.actions = [.open, .export]
    return photo
  }()

  private let exports = FakeAttachmentExportRepository()
  private let scope = BaseViewModel(logCategory: .attachments)
  private lazy var launcher = RecordingExportLauncher(exports: exports)
  private var messages: [L10nKey] = []

  // MARK: The menu

  @Test("should list what the item offers, the two hand-offs first and the save last")
  func listsInOrder() async {
    let export = controller()
    offers(
      ExportOptions(actions: [.save, .share, .openWith], warning: .otherApp, save: Self.saved))

    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))

    let menu = export.state.menu
    #expect(menu?.actions == [.openWith, .share, .save])
    #expect(menu?.warning == .otherApp)
    #expect(menu?.item == Self.fileItem)
    #expect(exports.calls == [.options(attachmentId: Self.item)])
  }

  @Test(
    "should raise no menu for an item that offers nothing, as one in a whistle or one not here")
  func noMenuForNothing() async {
    let export = controller()
    offers(.none)

    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))

    #expect(export.state == AttachmentExportUi())
    #expect(messages.isEmpty)
  }

  @Test("should raise no menu for a chosen action the item does not offer")
  func noMenuForAnUnofferedChoice() async {
    let export = controller()
    offers(ExportOptions(actions: [.share, .save], warning: .none, save: Self.saved))

    export.open(Self.photoItem, preselected: .openWith)
    #expect(await advanceUntilIdle(scope))

    #expect(export.state == AttachmentExportUi())
    #expect(messages.isEmpty)
  }

  @Test("should not even ask for an item whose tile offers no export")
  func noAskWithoutExport() async {
    let export = controller()
    var item = Self.fileItem
    item.actions = []

    export.open(item)
    #expect(await advanceUntilIdle(scope))

    #expect(exports.calls.isEmpty)
    #expect(export.state.menu == nil)
  }

  @Test("should drop the menu when it is dismissed, and an action it did not list")
  func dropsMenu() async {
    let export = controller()
    offers(ExportOptions(actions: [.save], warning: .none, save: Self.saved))
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))

    export.choose(.share)
    // An action not listed changes nothing
    #expect(export.state.menu != nil)

    export.dismissMenu()
    #expect(export.state == AttachmentExportUi())
    #expect(!exports.calls.contains(.deliver(attachmentId: Self.item, action: .share)))
  }

  // MARK: The selection's Save and Share

  @Test("should tell the selection what the menu would list, raising none")
  func offeredToTheSelection() async {
    let export = controller()
    offers(
      ExportOptions(actions: [.save, .share, .openWith], warning: .otherApp, save: Self.saved))

    #expect(await export.offered(Self.fileItem) == [.openWith, .share, .save])
    var unexportable = Self.fileItem
    unexportable.actions = []
    #expect(await export.offered(unexportable).isEmpty)
    #expect(export.state == AttachmentExportUi())
    #expect(exports.calls == [.options(attachmentId: Self.item)])
  }

  @Test(
    "should take the selection's Share through the confirmation of the menu, and leave selection")
  func shareFromTheSelection() async {
    let export = controller()
    offers(ExportOptions(actions: [.share, .save], warning: .otherApp, save: Self.saved))
    let selection = MessageSelectionViewModel(
      conversationId: "chat",
      deleteMessages: DeleteMessagesUseCase(
        repository: FakeMessageDeletionRepository(),
        flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository())))
    selection.start("message-1", attachmentId: Self.item)
    await selection.offerExports(of: Self.fileItem) { await export.offered($0) }
    #expect(selection.state.exports(of: Self.fileItem) == [.share, .save])

    selection.export(.share, of: Self.fileItem, through: export)
    #expect(await advanceUntilIdle(scope))

    #expect(!selection.state.isSelecting)
    #expect(export.state.menu == nil)
    #expect(
      export.state.confirmation
        == ExportConfirmationUi(attachmentId: Self.item, action: .share, warning: .otherApp))
  }

  // MARK: Open with and Share

  @Test(
    "should ask before a file goes to another app, then hand it off on Continue and delete the copy once its sheet is gone"
  )
  func asksThenHandsOff() async {
    let export = controller()
    offers(
      ExportOptions(
        actions: [.openWith, .share, .save], warning: .officeDocument, save: Self.saved))
    let ticket = ticket(.openWith)
    exports.stub { $0.deliver = { _, _ in .handedOff(ticket: ticket) } }
    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))

    // When Open with: the confirmation first, and nothing copied yet
    export.choose(.openWith)
    #expect(await advanceUntilIdle(scope))
    #expect(
      export.state.confirmation
        == ExportConfirmationUi(
          attachmentId: Self.item, action: .openWith, warning: .officeDocument))
    #expect(export.state.menu == nil)
    // The confirmation is a modal too, which the screen blurs behind.
    #expect(export.state.isModalVisible)
    #expect(!exports.calls.contains(.deliver(attachmentId: Self.item, action: .openWith)))

    // When Continue: the copy is made and the screen is to start it
    export.confirm()
    #expect(await advanceUntilIdle(scope))
    #expect(export.state.confirmation == nil)
    #expect(export.state.launch == .ticket(ticket))

    // When the screen started it, and its share sheet is up
    let sheet = TestGate()
    launcher.sheet = sheet
    export.launch(with: launcher)
    #expect(export.state.launch == nil)
    #expect(export.state.awaiting == .ticket(ticket))
    #expect(await waitUntil { self.launcher.launched == [.ticket(ticket)] })
    #expect(!exports.calls.contains(.finished(ticket: ticket)))

    // When the sheet goes, whatever the user did there
    sheet.open()
    #expect(await advanceUntilIdle(scope))

    // Then the copy goes, ended once, by the launcher, and the state is clear
    #expect(exports.calls.filter { $0 == .finished(ticket: ticket) }.count == 1)
    #expect(export.state == AttachmentExportUi())
    #expect(messages.isEmpty)
  }

  @Test("should send nothing when the confirmation is cancelled")
  func cancelledConfirmation() async {
    let export = controller()
    offers(ExportOptions(actions: [.share], warning: .otherApp))
    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))

    export.choose(.share)
    export.dismissConfirmation()
    #expect(await advanceUntilIdle(scope))

    #expect(export.state == AttachmentExportUi())
    #expect(!exports.calls.contains(.deliver(attachmentId: Self.item, action: .share)))
  }

  @Test("should hand off media that needs no confirmation at once")
  func handsOffAtOnce() async {
    let export = controller()
    offers(ExportOptions(actions: [.share, .save], warning: .none, save: Self.saved))
    let ticket = ticket(.share)
    exports.stub { $0.deliver = { _, _ in .handedOff(ticket: ticket) } }
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))

    export.choose(.share)
    #expect(await advanceUntilIdle(scope))

    #expect(export.state.confirmation == nil)
    #expect(export.state.launch == .ticket(ticket))
  }

  @Test("should say an open with failed, and a share failed, when the item is refused")
  func saysRefusals() async {
    let export = controller()
    offers(ExportOptions(actions: [.openWith, .share], warning: .none))
    exports.stub {
      $0.deliver = { _, action in
        .refused(reason: action == .openWith ? .failed : .notAvailable)
      }
    }

    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.openWith)
    #expect(await advanceUntilIdle(scope))
    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.share)
    #expect(await advanceUntilIdle(scope))

    #expect(messages == [.attachmentExportOpenFailed, .attachmentExportShareFailed])
    #expect(export.state.launch == nil)
  }

  @Test("should say nothing of a refusal while the session is locked")
  func lockedSaysNothing() async {
    let export = controller()
    offers(ExportOptions(actions: [.share], warning: .none))
    exports.stub { $0.deliver = { _, _ in .refused(reason: .locked) } }
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))

    export.choose(.share)
    #expect(await advanceUntilIdle(scope))

    #expect(messages.isEmpty)
    #expect(export.state == AttachmentExportUi())
  }

  @Test("should delete the copy and say so when no app opens the file")
  func noAppDeletesCopy() async {
    let export = controller()
    offers(ExportOptions(actions: [.openWith], warning: .none))
    let ticket = ticket(.openWith)
    exports.stub { $0.deliver = { _, _ in .handedOff(ticket: ticket) } }
    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.openWith)
    #expect(await advanceUntilIdle(scope))

    // When the screen has no launcher to start it with
    export.launch(with: nil)
    #expect(await advanceUntilIdle(scope))

    #expect(exports.calls.filter { $0 == .finished(ticket: ticket) }.count == 1)
    #expect(messages == [.attachmentExportNoApp])
    #expect(export.state == AttachmentExportUi())
  }

  @Test("should show the copy as preparing while it is made, and drop a tap meanwhile")
  func preparingDropsTap() async {
    let export = controller()
    offers(ExportOptions(actions: [.share], warning: .none))
    let ticket = ticket(.share)
    let copied = TestGate()
    exports.stub {
      $0.deliver = { _, _ in
        try await copied.wait()
        return .handedOff(ticket: ticket)
      }
    }
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))

    // When Share: the copy is being made
    export.choose(.share)
    #expect(await waitUntil { self.handOffAsked(.share) })
    #expect(export.state.preparing)
    #expect(export.state.launch == nil)

    // When a long press meanwhile: dropped, no second menu
    export.open(Self.photoItem)
    #expect(await waitUntil { self.scope.runningJobCount == 1 })
    #expect(export.state.menu == nil)
    #expect(exports.calls.filter { $0 == .options(attachmentId: Self.item) }.count == 1)

    // When the copy is ready
    copied.open()
    #expect(await advanceUntilIdle(scope))

    #expect(!export.state.preparing)
    #expect(export.state.launch == .ticket(ticket))
  }

  @Test("should delete a copy that is ready after the user left the screen, and start nothing")
  func copyAfterLeaving() async {
    let export = controller()
    offers(ExportOptions(actions: [.share], warning: .none))
    let ticket = ticket(.share)
    let copied = TestGate()
    exports.stub {
      $0.deliver = { _, _ in
        try await copied.wait()
        return .handedOff(ticket: ticket)
      }
    }
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.share)
    #expect(await waitUntil { self.handOffAsked(.share) })

    // When the user leaves for the viewer, then the copy is ready
    export.onScreenActive(false)
    copied.open()
    #expect(await advanceUntilIdle(scope))

    // Then the copy goes, and nothing waits to start when the user comes back
    #expect(exports.calls.contains(.finished(ticket: ticket)))
    export.onScreenActive(true)
    #expect(export.state == AttachmentExportUi())
    #expect(messages.isEmpty)
  }

  @Test("should drop what the screen had not started yet when it is left")
  func dropsUnstarted() async {
    let export = controller()
    offers(ExportOptions(actions: [.share, .save], warning: .none, save: Self.saved))
    let ticket = ticket(.share)
    exports.stub { $0.deliver = { _, _ in .handedOff(ticket: ticket) } }

    // When a hand-off is ready to start, and the screen is left before it starts it
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.share)
    #expect(await advanceUntilIdle(scope))
    export.onScreenActive(false)
    #expect(await advanceUntilIdle(scope))

    // Then its copy goes
    #expect(exports.calls.contains(.finished(ticket: ticket)))
    #expect(export.state.launch == nil)

    // When a save's picker is to start, and the screen is left before it starts it
    export.onScreenActive(true)
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.save)
    export.onScreenActive(false)

    // Then no picker is raised later, and nothing is said
    #expect(export.state == AttachmentExportUi())
    #expect(messages.isEmpty)
  }

  @Test("should leave a hand-off that was started alone when the other app takes the screen")
  func startedHandOffStays() async {
    let export = controller()
    offers(ExportOptions(actions: [.share], warning: .none))
    let ticket = ticket(.share)
    exports.stub { $0.deliver = { _, _ in .handedOff(ticket: ticket) } }
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.share)
    #expect(await advanceUntilIdle(scope))

    // When the share sheet comes up over the screen
    let sheet = TestGate()
    launcher.sheet = sheet
    export.launch(with: launcher)
    #expect(await waitUntil { self.launcher.launched == [.ticket(ticket)] })
    export.onScreenActive(false)
    // Only the sheet's own job is left
    #expect(await waitUntil { self.scope.runningJobCount == 1 })

    // Then the copy stays for the other app until the sheet goes
    #expect(!exports.calls.contains(.finished(ticket: ticket)))
    #expect(export.state.awaiting == .ticket(ticket))
    sheet.open()
    #expect(await advanceUntilIdle(scope))
    #expect(exports.calls.filter { $0 == .finished(ticket: ticket) }.count == 1)
    #expect(export.state.awaiting == nil)
  }

  @Test("should start nothing when nothing waits to be started")
  func ignoresStrayReturn() async {
    let export = controller()

    export.launch(with: launcher)
    export.launch(with: nil)
    #expect(await advanceUntilIdle(scope))

    #expect(launcher.launched.isEmpty)
    #expect(exports.calls.isEmpty)
    #expect(messages.isEmpty)
  }

  // MARK: Save to device

  @Test(
    "should start the save with the name and the type of what the bytes are, and say it is saved once the user picked where it went"
  )
  func savesIntoDocument() async {
    // Given "report.pdf", claimed as a PDF, whose bytes are a ZIP
    let export = controller()
    offers(ExportOptions(actions: [.save], warning: .otherApp, save: Self.saved))
    exports.stub { $0.save = { _, _ in .saved } }
    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))
    #expect(export.state.menu?.save == Self.saved)

    // When Save: no confirmation, a save stays on the device
    export.choose(.save)
    #expect(export.state.confirmation == nil)
    #expect(export.state.launch == .save(Self.saveRequest))

    export.launch(with: launcher)
    #expect(await advanceUntilIdle(scope))

    // Then the item is written once, by the launcher, and saved
    #expect(launcher.launched == [.save(Self.saveRequest)])
    #expect(saves() == [.save(attachmentId: Self.item, documentUri: Self.document)])
    #expect(messages == [.attachmentExportSaved])
    #expect(export.state == AttachmentExportUi())
  }

  @Test("should say the save failed when it is refused")
  func saveRefused() async {
    let export = controller()
    offers(ExportOptions(actions: [.save], warning: .none, save: Self.saved))
    exports.stub { $0.save = { _, _ in .refused(reason: .failed) } }
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.save)

    export.launch(with: launcher)
    #expect(await advanceUntilIdle(scope))

    #expect(saves().count == 1)
    #expect(messages == [.attachmentExportSaveFailed])
    #expect(export.state == AttachmentExportUi())
  }

  @Test("should show a save as preparing while it is written, and drop a tap meanwhile")
  func savePreparing() async {
    let export = controller()
    offers(ExportOptions(actions: [.save], warning: .none, save: Self.saved))
    let written = TestGate()
    exports.stub {
      $0.save = { _, _ in
        try await written.wait()
        return .saved
      }
    }
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.save)
    // The tap only asks the screen to start it
    #expect(!export.state.preparing)

    export.launch(with: launcher)
    #expect(await waitUntil { !self.saves().isEmpty })
    #expect(export.state.preparing)
    #expect(export.state.awaiting == .save(Self.saveRequest))

    // When a long press meanwhile: dropped, no second menu
    export.open(Self.photoItem)
    #expect(await waitUntil { self.scope.runningJobCount == 1 })
    #expect(export.state.menu == nil)
    #expect(exports.calls.filter { $0 == .options(attachmentId: Self.item) }.count == 1)

    written.open()
    #expect(await advanceUntilIdle(scope))
    #expect(!export.state.preparing)
    #expect(export.state.awaiting == nil)
    #expect(messages == [.attachmentExportSaved])
  }

  @Test("should say nothing when the user backs out of the picker")
  func backsOutOfPicker() async {
    let export = controller()
    offers(ExportOptions(actions: [.save], warning: .none, save: Self.saved))
    exports.stub { $0.save = { _, _ in .saved } }
    launcher.picks = false
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.save)

    export.launch(with: launcher)
    #expect(await advanceUntilIdle(scope))

    // The document the launcher wrote is its own to delete; nothing more is written
    #expect(saves().count == 1)
    #expect(messages.isEmpty)
    #expect(export.state == AttachmentExportUi())
  }

  @Test("should say the save failed when no document picker can be raised")
  func noDocumentApp() async {
    let export = controller()
    offers(ExportOptions(actions: [.save], warning: .none, save: Self.saved))
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.save)

    export.launch(with: nil)

    #expect(saves().isEmpty)
    #expect(messages == [.attachmentExportSaveFailed])
    #expect(export.state == AttachmentExportUi())
  }

  @Test("should say it could not be opened when the save fails unexpectedly (iOS's own)")
  func saveFailsUnexpectedly() async {
    let export = controller()
    offers(ExportOptions(actions: [.save], warning: .none, save: Self.saved))
    launcher.failure = TestFailure("no document")
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))
    export.choose(.save)

    export.launch(with: launcher)
    #expect(await advanceUntilIdle(scope))

    #expect(messages == [.attachmentStateUnopenable])
    #expect(export.state == AttachmentExportUi())
  }

  @Test("should say it could not be opened when the use case fails unexpectedly")
  func unexpectedFailure() async {
    let export = controller()
    exports.stub { $0.options = { _ in throw TestFailure("boom") } }

    export.open(Self.fileItem)
    #expect(await advanceUntilIdle(scope))

    #expect(messages == [.attachmentStateUnopenable])
    #expect(export.state.menu == nil)
  }

  @Test("should list no Save when the options carry no document for it")
  func noSaveWithoutDocument() async {
    // Given Save offered without the document it would create
    let export = controller()
    offers(ExportOptions(actions: [.share, .save], warning: .none))
    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))

    // Then the menu lists only what it can start
    #expect(export.state.menu?.actions == [.share])

    // When a save is asked for anyway
    export.choose(.save)

    // Then nothing starts
    #expect(export.state.launch == nil)
  }

  @Test("should raise no menu when Save without a document is all the item offers")
  func noMenuForBareSave() async {
    let export = controller()
    offers(ExportOptions(actions: [.save], warning: .none))

    export.open(Self.photoItem)
    #expect(await advanceUntilIdle(scope))

    #expect(export.state == AttachmentExportUi())
  }

  // MARK: Fixtures

  private func controller() -> AttachmentExportController {
    let export = AttachmentExportController(
      scope: scope,
      exportAttachment: ExportAttachmentUseCase(exports: exports),
      onMessage: { [unowned self] in messages.append($0) })
    export.onScreenActive(true)
    return export
  }

  private func offers(_ options: ExportOptions) {
    exports.stub { $0.options = { _ in options } }
  }

  private func ticket(_ action: ExportAction) -> ExportHandoff {
    ExportHandoff(
      action: action, contentUri: "content://com.nyx.nyxchat.export/abc", mediaType: Self.pdf,
      displayName: "report.pdf")
  }

  private func handOffAsked(_ action: ExportAction) -> Bool {
    exports.calls.contains(.deliver(attachmentId: Self.item, action: action))
  }

  /// The saves the repository was asked for, in order.
  private func saves() -> [FakeAttachmentExportRepository.Call] {
    exports.calls.filter { if case .save = $0 { true } else { false } }
  }
}
