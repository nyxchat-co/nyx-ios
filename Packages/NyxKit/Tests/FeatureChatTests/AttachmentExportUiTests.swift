import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import Testing

@testable import FeatureChat

/// The export UI of a received item (`docs/protocols/attachments.md`, "On the device"): the menu
/// lists only what the item offers, each entry calling with its own action; the confirmation names
/// the action, shows the warning's lines and answers Cancel and Continue; and the tiles raise the
/// menu, a file card on a tap as well as on a long press, a picture and a voice note on a long
/// press beside their own tap. nyx-android's `AttachmentExportUiTest`, case for case, over the
/// menu's entries (`ExportMenuEntry`), the confirmation's texts and the tiles' gestures
/// (`AttachmentTileModel`).
@MainActor
@Suite
struct AttachmentExportUiTests {
  private static let otherAppLine =
    "The other app may connect to the internet and reveal your IP address and when you opened this file."
  private static let officeLine =
    "Office documents often load content from the internet when they open."

  private static let file = AttachmentUi(
    id: "item-1",
    messageId: "message-1",
    kind: .file,
    claimedKind: .file,
    mediaType: "application/pdf",
    sniffedType: "application/pdf",
    shownMediaType: "application/pdf",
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

  private static let photo: AttachmentUi = {
    var photo = file
    photo.kind = .image
    photo.claimedKind = .image
    photo.mediaType = "image/jpeg"
    photo.sniffedType = "image/jpeg"
    photo.shownMediaType = "image/jpeg"
    photo.aspectRatio = 4 / 3
    photo.name = nil
    photo.actions = [.open, .export]
    return photo
  }()

  private static let voice: AttachmentUi = {
    var voice = file
    voice.kind = .voice
    voice.claimedKind = .voice
    voice.mediaType = "audio/mp4"
    voice.sniffedType = "audio/mp4"
    voice.shownMediaType = "audio/mp4"
    voice.durationMs = 7_400
    voice.name = nil
    voice.actions = [.play, .export]
    return voice
  }()

  /// What a main actor closure records.
  @MainActor
  private final class Box {
    var ids: [String] = []
  }

  // MARK: The menu

  @Test("should list the offered actions, each calling with its own")
  func listsOffered() {
    let entries = [ExportAction.openWith, .share, .save].map(ExportMenuEntry.init)

    #expect(entries.map { L10n.string($0.label) } == ["Open with…", "Share…", "Save to device"])
    #expect(entries.map(\.action) == [.openWith, .share, .save])
  }

  @Test("should leave out what the item does not offer")
  func leavesOut() {
    let entries = [ExportAction.save].map(ExportMenuEntry.init)

    #expect(entries.map { L10n.string($0.label) } == ["Save to device"])
  }

  // MARK: The confirmation

  @Test(
    "should warn of the other app before a file is opened with it, and answer Cancel and Continue")
  func otherAppConfirmation() {
    #expect(L10n.string(exportConfirmationTitle(.openWith)) == "Open in another app?")
    let lines = exportConfirmationLines(.otherApp).map { L10n.string($0) }
    #expect(lines.contains(Self.otherAppLine))
    #expect(!lines.contains(Self.officeLine))
    #expect(L10n.string(.attachmentExportCancel) == "Cancel")
    #expect(L10n.string(.attachmentExportContinue) == "Continue")
  }

  @Test("should add the office line for an office document, and name a share as one")
  func officeConfirmation() {
    #expect(L10n.string(exportConfirmationTitle(.share)) == "Share with another app?")
    let lines = exportConfirmationLines(.officeDocument).map { L10n.string($0) }
    #expect(lines.contains(Self.otherAppLine))
    #expect(lines.contains(Self.officeLine))
  }

  // MARK: The tiles

  @Test("a received file card raises its menu on a tap and on a long press")
  func fileCardMenu() {
    let gestures = AttachmentTileModel.of(Self.file).gestures

    #expect(gestures.tapLabel == "More options")
    #expect(gestures.tap == .export)
    #expect(gestures.longPress == .export)
  }

  @Test("a file card that offers no export takes no tap")
  func fileCardNoExport() {
    var file = Self.file
    file.actions = []
    let gestures = AttachmentTileModel.of(file).gestures

    #expect(gestures.tap == nil)
    #expect(gestures.longPress == nil)
  }

  @Test("a received photo opens the viewer on a tap and raises its menu on a long press")
  func photoMenu() {
    let gestures = AttachmentTileModel.of(Self.photo).gestures

    #expect(gestures.tapLabel == "Open photo")
    #expect(gestures.longPressLabel == "More options")
    #expect(gestures.tap == .open)
    #expect(gestures.longPress == .export)
  }

  @Test(
    "a received voice note raises its menu on a long press of its track, and plays from its control"
  )
  func voiceMenu() {
    let tile = AttachmentTileModel.of(Self.voice)

    #expect(tile.gestures.longPressLabel == "More options")
    #expect(tile.gestures.longPress == .export)
    // The track's tap does nothing, so the long press never also starts the note
    #expect(tile.gestures.tap == nil)
    #expect(tile.control == .button(glyph: .playerPlayFilled, label: "Play", action: .play))
  }

  @Test("where its message can be selected, a long press selects it and the tap stays as it was")
  func longPressSelects() {
    var unexportable = Self.photo
    unexportable.actions = [.download]

    for item in [Self.photo, Self.voice, Self.file, unexportable] {
      let plain = AttachmentTileModel.of(item).gestures
      let gestures = AttachmentTileModel.of(item, selects: true).gestures
      #expect(gestures.longPress == .select, "\(item.kind)")
      #expect(gestures.tap == plain.tap, "\(item.kind)")
      let named = TileAccessibility(gestures).namedAction
      #expect(named == .init(label: "Select message", action: .select))
    }
    // While messages are picked the row takes every touch, and the tile offers no "Select"
    let picking = AttachmentTileModel.of(Self.photo, selects: true, selecting: true).gestures
    #expect(picking.longPress == .select)
    #expect(TileAccessibility(picking).namedAction == nil)
    // A file card's tap still raises the menu
    #expect(AttachmentTileModel.of(Self.file, selects: true).gestures.tap == .export)
    // A picture that did not decode is selected the same way
    let failed = AttachmentTileModel.of(Self.photo, failure: .unopenable, selects: true)
    #expect(failed.gestures.longPress == .select)
  }

  @Test("a long press that selects hands the item to the selection and does not raise the menu")
  func selectDoesNotExport() {
    let selected = Box()
    var actions: [AttachmentAction] = []

    TileLongPress.select.perform(
      on: Self.photo, onAction: { actions.append($1) }, onSelect: { selected.ids.append($0.id) })
    #expect(selected.ids == ["item-1"] && actions.isEmpty)

    TileLongPress.export.perform(on: Self.photo, onAction: { actions.append($1) }, onSelect: nil)
    #expect(actions == [.export])
  }

  @Test(
    "VoiceOver activates a tile only where a tap does something, as Android adds no click elsewhere"
  )
  func voiceOverActivation() {
    var unexportable = Self.file
    unexportable.actions = []
    var remoteFile = Self.file
    remoteFile.actions = [.download]

    for item in [Self.voice, unexportable, remoteFile] {
      let spoken = TileAccessibility(AttachmentTileModel.of(item).gestures)
      #expect(spoken.activation == nil, "\(item.kind)")
      #expect(!spoken.isButton && spoken.hint == nil, "\(item.kind)")
    }
    // The voice note's track keeps its menu as a named action, without an activation
    #expect(
      TileAccessibility(AttachmentTileModel.of(Self.voice).gestures).namedAction
        == .init(label: "More options", action: .export))
    #expect(TileAccessibility(AttachmentTileModel.of(unexportable).gestures).namedAction == nil)

    let photo = TileAccessibility(AttachmentTileModel.of(Self.photo).gestures)
    #expect(photo.activation == .open && photo.isButton && photo.hint == "Open photo")
    #expect(photo.namedAction == .init(label: "More options", action: .export))
    let file = TileAccessibility(AttachmentTileModel.of(Self.file).gestures)
    #expect(file.activation == .export && file.isButton && file.hint == "More options")
  }
}

/// `exportConfirmationLines` (`docs/protocols/attachments.md`, "On the device"): a file asks before
/// it goes to another app with the design's sentence word for word, an OOXML or ODF document adds
/// the office line after it, and images, video and voice notes ask nothing. nyx-android's
/// `ExportConfirmationLinesTest`, case for case.
@Suite
struct ExportConfirmationLinesTests {
  private static let otherApp =
    "The other app may connect to the internet and reveal your IP address and when you opened this file."
  private static let office =
    "Office documents often load content from the internet when they open."

  @Test("should ask the design's sentences, the office line after the other-app line")
  func designSentences() {
    #expect(exportConfirmationLines(.none).map { L10n.string($0) } == [])
    #expect(exportConfirmationLines(.otherApp).map { L10n.string($0) } == [Self.otherApp])
    #expect(
      exportConfirmationLines(.officeDocument).map { L10n.string($0) } == [
        Self.otherApp, Self.office,
      ])
  }

  @Test("should name the two attachment strings")
  func namesStrings() {
    #expect(
      exportConfirmationLines(.officeDocument) == [
        .attachmentExportWarningOtherApp, .attachmentExportWarningOffice,
      ])
  }
}
