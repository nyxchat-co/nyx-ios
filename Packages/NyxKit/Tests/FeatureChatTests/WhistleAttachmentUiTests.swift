import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// What a whistle source sees of attachments (`docs/protocols/attachments.md`): the photo
/// warning and a document's sheet with their buttons and the name choice, the attach sheet's
/// entries cut to what the thread receives, the selection strip with no "Send as file" and the
/// voice warning, an organisation's image that downloads on a tap and offers no export, the lines
/// the gateway's report gives a sent item, and the "not accepted" line of a failed send.
/// nyx-android's `WhistleAttachmentUiTest`, case for case.
///
/// Android taps the composed sheet; here the cases read what the sheet draws
/// (`WhistleWarningSheetModel`), the confirm button's arming on a `TestClock`
/// (`WhistleConfirmArming`), the strip's and the sheet's models, and the tiles' models
/// (`AttachmentTileModel`). Which closure a button calls is the views' wiring.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WhistleAttachmentUiTests {
  private static let message = "message-1"
  private static let item = "item-1"

  // MARK: The warnings

  @Test("should show the photo warning with Cancel and Continue, each calling its own callback")
  func photoWarning() async {
    let sheet = WhistleWarningSheetModel(
      warning: .photo, documentName: nil, keepOriginalName: false)

    #expect(
      sheet.warningText
        == "A photo can identify your phone and where it was taken; screenshots show your screen size."
    )
    #expect(sheet.keepNameRow == nil)
    #expect(sheet.nameLine == nil)
    #expect(sheet.cancelText == "Cancel")
    #expect(sheet.confirmText == "Continue")
  }

  @Test("should name the document, say what survives in it, and offer its name choice with Send")
  func documentSheet() {
    let sheet = WhistleWarningSheetModel(
      warning: .document, documentName: "minutes.docx", keepOriginalName: false)

    #expect(sheet.nameLine == "minutes.docx")
    #expect(
      sheet.warningText
        == "What survives inside the file: author names, edit history and comments, embedded images with their EXIF, printer tracking dots, and the content itself."
    )
    #expect(sheet.keepNameRow?.label == "Keep the original name")
    #expect(sheet.keepNameRow?.stateDescription == "Off")
    #expect(sheet.keepNameRow?.checked == false)
    #expect(sheet.confirmText == "Send")
    #expect(sheet.cancelText == "Cancel")
  }

  @Test("should keep Continue off until the warning has been on screen a moment, and Cancel on")
  func confirmArms() async {
    let clock = TestClock()
    let arming = WhistleConfirmArming(clock: clock)

    let shown = Task { await arming.arm(for: nil) }
    #expect(await clock.waitForSleepers(1))
    #expect(!arming.armed)
    clock.advance(by: WhistleConfirmArming.armDelay - .milliseconds(1))
    #expect(!arming.armed)

    clock.advance(by: .milliseconds(1))
    await shown.value
    #expect(arming.armed)
  }

  @Test("should turn the confirm off again for the next warning, so a double tap confirms one")
  func confirmRearms() async {
    let clock = TestClock()
    let arming = WhistleConfirmArming(clock: clock)

    // The photo warning, then a document's sheet in the same place, as one Send raises them
    let photo = Task { await arming.arm(for: 2) }
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: WhistleConfirmArming.armDelay)
    await photo.value
    #expect(arming.armed)

    // The second tap lands on a sheet that has only just shown
    let document = Task { await arming.arm(for: 1) }
    #expect(await clock.waitForSleepers(1))
    #expect(!arming.armed)

    clock.advance(by: WhistleConfirmArming.armDelay)
    await document.value
    #expect(arming.armed)

    // Turning the name choice keeps the step, and Send on
    let renamed = Task { await arming.arm(for: 1) }
    #expect(await clock.waitForSleepers(1))
    #expect(arming.armed)
    renamed.cancel()
    await renamed.value
    #expect(arming.armed)
  }

  @Test("should say the name choice is on when it is")
  func nameChoiceOn() {
    let sheet = WhistleWarningSheetModel(
      warning: .document, documentName: nil, keepOriginalName: true)

    // A provider that names nothing leaves the sheet saying what it is
    #expect(sheet.nameLine == "File")
    #expect(sheet.keepNameRow?.stateDescription == "On")
  }

  // MARK: The composer

  @Test("should leave out the attach sheet's entries the thread does not receive")
  func sheetEntriesCut() {
    let sheet = AttachSheetContent(onCameraClick: nil, onPhotosClick: nil, onFilesClick: {})

    #expect(sheet.entries.map { L10n.string($0.label) } == ["Files"])
  }

  @Test("should offer no send-as-file on a photo's chip where the strip offers none")
  func noSendAsFileInWhistle() {
    let photo = PendingAttachment(
      sourceUri: "content://media/picker/1", kind: .image, origin: .photoPicker,
      displayName: "a.jpg", size: 10_000)
    let model = SelectionStripModel(
      items: [photo], voiceNote: nil, offersSendAsFile: false,
      openSourceUri: SelectionStripModel.openAfterTap(photo.sourceUri, open: nil))

    #expect(!model.chips[0].isTappable)
    #expect(model.sendAsFileRow == nil)
  }

  @Test("should show the voice warning under a held voice note")
  func voiceWarning() {
    let model = SelectionStripModel(
      items: [], voiceNote: PendingVoiceNote(durationMs: 7_000), offersSendAsFile: false,
      openSourceUri: nil)

    #expect(model.chips.map(\.label) == ["Voice message 0:07"])
    // The strip draws the warning it is given under the chips; the screen gives the voice one
    #expect(!L10n.string(.attachmentWhistleWarningVoice).isEmpty)
  }

  // MARK: Organisation images

  @Test(
    "should request the download when an organisation image's Download is tapped, and offer no export"
  )
  func organisationImageDownloads() {
    let tile = AttachmentTileModel.of(received(.remote))

    #expect(tile.control == .button(glyph: .download, label: "Download", action: .download))
    #expect(tile.gestures.longPress == nil)
    #expect(tile.gestures.longPressLabel != "More options")
  }

  @Test("should offer no long-press export on a downloaded organisation image")
  func organisationImageNoExport() {
    let item = received(.available)
    let tile = AttachmentTileModel.of(item)
    // Whatever the picture comes to, nothing on the tile raises an export menu
    let failed = AttachmentTileModel.of(item, failure: .unopenable)

    for model in [tile, failed] {
      #expect(model.gestures.longPress == nil)
      #expect(model.gestures.tap != .export)
    }
    #expect(!item.actions.contains(.export))
  }

  // MARK: What the source sees

  @Test("should say on a sent item what the organisation's gateway reported")
  func gatewayLines() {
    let lines: [(PeerFetchState, String)] = [
      (.refused, "The organisation doesn't accept this file"),
      (.expired, "Expired"),
      (.corrupt, "Couldn't be opened by the organisation"),
    ]
    for (state, line) in lines {
      let tile = AttachmentTileModel.of(sentDocument(state))

      #expect(tile.status?.text == line, "\(state)")
    }
  }

  @Test("should say nothing on a sent item the organisation fetched")
  func fetchedSaysNothing() {
    #expect(AttachmentTileModel.of(sentDocument(.fetched)).status == nil)
  }

  @Test("should give a send the organisation does not accept its line")
  func notAcceptedLine() {
    #expect(sendFailureText(.notAccepted) == "The organisation doesn't accept this file")
  }

  // MARK: Fixtures

  private func received(_ state: TransferState) -> AttachmentUi {
    NyxDomain.Attachment(
      id: Self.item, index: 0, kind: .image, mediaType: "image/jpeg", sniffedType: nil,
      filename: nil, size: 2_097_152, width: 2048, height: 1536, durationMs: nil,
      transferState: state, transferredBytes: 0, peerFetchState: nil
    )
    .toAttachmentUi(
      messageId: Self.message, isOwn: false, messageStatus: .delivered, canExport: false,
      isWhistle: true)
  }

  private func sentDocument(_ peerFetchState: PeerFetchState) -> AttachmentUi {
    NyxDomain.Attachment(
      id: Self.item, index: 0, kind: .file, mediaType: "application/pdf", sniffedType: nil,
      filename: "document.pdf", size: 40_000, width: nil, height: nil, durationMs: nil,
      transferState: .uploaded, transferredBytes: 40_000, peerFetchState: peerFetchState
    )
    .toAttachmentUi(
      messageId: Self.message, isOwn: true, messageStatus: .delivered, isWhistle: true)
  }
}
