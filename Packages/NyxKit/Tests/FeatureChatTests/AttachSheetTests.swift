import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import Testing

@testable import FeatureChat

/// The composer's attach control (`docs/protocols/attachments.md`, "On the device"): it says what
/// it is to VoiceOver, enabled or not. nyx-android's `AttachButtonTest`.
@MainActor
@Suite
struct AttachButtonTests {
  @Test("should be named for VoiceOver, enabled or disabled")
  func named() {
    #expect(AttachButton(enabled: true, onClick: {}).label == "Attach a photo or file")
    #expect(AttachButton(enabled: false, onClick: {}).label == "Attach a photo or file")
  }
}

/// The attach sheet's three entries (`docs/protocols/attachments.md`, "On the device") and the
/// selection strip above the composer: each entry calls its own callback; each chip names its item
/// by file name and size, and its remove button removes that item alone; "Send as file" is a row
/// per picked photo, opened from that photo's chip and offered for no camera photo or file.
/// nyx-android's `AttachSheetTest`, case for case, over the sheet's entries
/// (`AttachSheetContent.entries`) and the strip's model (`SelectionStripModel`), whose chip taps go
/// through `SelectionStripModel.openAfterTap(_:open:)` as the strip's do.
@MainActor
@Suite
struct AttachSheetTests {
  @Test("should offer the camera, the photos and the files, each calling its own callback")
  func threeEntries() {
    var calls: [String] = []
    let sheet = AttachSheetContent(
      onCameraClick: { calls.append("camera") },
      onPhotosClick: { calls.append("photos") },
      onFilesClick: { calls.append("files") })

    #expect(sheet.entries.map { L10n.string($0.label) } == ["Camera", "Photos", "Files"])
    for entry in sheet.entries { entry.action() }

    #expect(calls == ["camera", "photos", "files"])
  }

  @Test("should name each chip by its file and size, and remove the tapped chip's own item")
  func chipsNameTheirItems() {
    let items = [
      PendingAttachment(
        sourceUri: "content://media/picker/1", kind: .image, origin: .photoPicker,
        displayName: "IMG_0001.jpg", size: 1_200_000),
      PendingAttachment(
        sourceUri: "content://docs/1", kind: .file, origin: .document,
        displayName: "contract_v1.pdf", size: 184_000),
      PendingAttachment(
        sourceUri: "content://docs/2", kind: .file, origin: .document,
        displayName: "contract_v2.pdf", size: 191_000),
    ]
    let model = SelectionStripModel(
      items: items, voiceNote: nil, offersSendAsFile: true, openSourceUri: nil)

    // A pick carries its file name and size
    #expect(model.chips.map(\.label) == ["IMG_0001.jpg", "contract_v1.pdf", "contract_v2.pdf"])
    #expect(model.chips[2].sizeText == formatShortFileSize(191_000))
    // The chip's glyph says what a named pick is, since its label no longer does
    #expect(model.chips[0].iconDescription == "Photo")

    // Each remove button names its own item, so two contracts read apart
    #expect(chip(model, removeLabel: "Remove contract_v2.pdf")?.item == items[2])
    #expect(chip(model, removeLabel: "Remove IMG_0001.jpg")?.item == items[0])
  }

  @Test("should open send-as-file for the tapped photo alone and toggle that photo")
  func sendAsFilePerPhoto() {
    let first = PendingAttachment(
      sourceUri: "content://media/picker/1", kind: .image, origin: .photoPicker,
      displayName: "a.jpg", size: 10_000)
    let second = PendingAttachment(
      sourceUri: "content://media/picker/2", kind: .image, origin: .photoPicker,
      displayName: "b.jpg", size: 20_000)
    var open: String?
    func model() -> SelectionStripModel {
      SelectionStripModel(
        items: [first, second], voiceNote: nil, offersSendAsFile: true, openSourceUri: open)
    }

    // Nothing is open until a photo's chip is tapped
    #expect(model().sendAsFileRow == nil)
    #expect(model().chips.allSatisfy { $0.isTappable })

    open = SelectionStripModel.openAfterTap(first.sourceUri, open: open)
    #expect(model().sendAsFileRow?.label == "Send a.jpg as file")
    #expect(
      model().sendAsFileRow?.supportingText
        == "Sends the original without resizing it. Anything stored inside it, such as the location, stays."
    )
    // The row's switch changes the open photo
    #expect(model().open == first)

    // Tapping the other photo moves the row to it; tapping the open one again closes it
    open = SelectionStripModel.openAfterTap(second.sourceUri, open: open)
    #expect(model().sendAsFileRow?.label == "Send b.jpg as file")
    open = SelectionStripModel.openAfterTap(second.sourceUri, open: open)
    #expect(model().sendAsFileRow == nil)
  }

  @Test("should show a photo sent as a file with a file's glyph, and its switch on")
  func photoAsFile() {
    let photo = PendingAttachment(
      sourceUri: "content://media/picker/1", kind: .image, origin: .photoPicker,
      displayName: "a.jpg", size: 10_000, sendAsFile: true)
    let closed = SelectionStripModel(
      items: [photo], voiceNote: nil, offersSendAsFile: true, openSourceUri: nil)

    #expect(closed.chips[0].iconDescription == "File")
    #expect(closed.chips[0].glyph == .chat(.fileDescription))

    let opened = SelectionStripModel(
      items: [photo], voiceNote: nil, offersSendAsFile: true,
      openSourceUri: SelectionStripModel.openAfterTap(photo.sourceUri, open: nil))
    #expect(opened.sendAsFileRow?.stateDescription == "On")
    #expect(opened.sendAsFileRow?.checked == true)
  }

  @Test("should offer no send-as-file for a camera photo, an animated picture or a file")
  func noSendAsFile() {
    let items = [
      PendingAttachment(sourceUri: "nyx-capture://1", kind: .image, origin: .camera),
      PendingAttachment(
        sourceUri: "content://media/picker/1", kind: .file, origin: .photoPicker,
        displayName: "dance.gif", size: 640_000),
      PendingAttachment(
        sourceUri: "content://docs/1", kind: .file, origin: .document,
        displayName: "contract.pdf", size: 184_000),
    ]
    let model = SelectionStripModel(
      items: items, voiceNote: nil, offersSendAsFile: true, openSourceUri: nil)

    // A camera frame has no name, so its chip and its remove button say what it is
    #expect(model.chips[0].label == "Camera photo")
    #expect(model.chips[0].removeLabel == "Remove Camera photo")

    // None of the chips takes a tap: their labels are plain text, not a button's
    for chip in model.chips {
      #expect(!chip.isTappable, "\(chip.label)")
      let tapped = SelectionStripModel(
        items: items, voiceNote: nil, offersSendAsFile: true,
        openSourceUri: SelectionStripModel.openAfterTap(chip.key, open: nil))
      #expect(tapped.sendAsFileRow == nil, "\(chip.label)")
    }
  }

  private func chip(_ model: SelectionStripModel, removeLabel: String) -> SelectionStripModel.Chip?
  {
    model.chips.first { $0.removeLabel == removeLabel }
  }
}
