import CoreGraphics
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import Testing

@testable import FeatureAttachmentViewer

/// What nyx-android's `AttachmentViewerScreen` decides, which Android checks on a device only
/// (`docs/protocols/attachments.md`, "On the device"): the title by kind, what the body shows for
/// each state, the export menu only where the item offers an export, the playback time with the
/// item's own length until the player knows one, and the image's zoom, from 1 to 4, moving only
/// while zoomed in and put back by a double tap.
@MainActor
@Suite
struct AttachmentViewerContentTests {
  private typealias Fixture = AttachmentViewerFixture

  private func item(
    _ kind: AttachmentKind, _ state: TransferState = .available, senderId: String = Fixture.peerDid
  ) -> AttachmentUi {
    let mediaType = kind == .video ? "video/mp4" : "image/jpeg"
    return Fixture.attachment(kind, state, mediaType: mediaType).toAttachmentUi(
      messageId: "message-1", isOwn: senderId == Fixture.ownDid, messageStatus: .delivered,
      canExport: true)
  }

  private func header(_ state: AttachmentViewerUiState, shown: AttachmentUi? = nil)
    -> ViewerHeaderModel
  {
    ViewerHeaderModel(state: state, shown: shown ?? state.item)
  }

  private func album(_ kinds: [AttachmentKind]) -> [AttachmentUi] {
    kinds.enumerated().map { index, kind in
      var built = item(kind)
      built.id = "item-\(index + 1)"
      return built
    }
  }

  @Test("should title a photo, a video, a voice message and a file by name")
  func titles() {
    #expect(viewerTitle(item(.image)) == "Photo")
    #expect(viewerTitle(item(.video)) == "Video")
    #expect(viewerTitle(item(.voice)) == "Voice message")
    var file = item(.file)
    #expect(viewerTitle(file) == "File")
    file.name = "contract.pdf"
    #expect(viewerTitle(file) == "contract.pdf")
    #expect(header(AttachmentViewerUiState()).title == "")
    #expect(header(AttachmentViewerUiState(item: item(.video))).title == "Video")
  }

  @Test("should spin while loading, page over the message's items, and say a gone item can't open")
  func bodyByState() {
    #expect(ViewerBody(AttachmentViewerUiState()) == .loading)
    #expect(ViewerBody(AttachmentViewerUiState(item: item(.image), isLoading: false)) == .pager)
    #expect(ViewerBody(AttachmentViewerUiState(isLoading: false)) == .unopenable)
  }

  @Test("should show an image, the video on screen, a poster for the others, and nothing else")
  func pageByItem() {
    var image = item(.image)
    image.id = "item-0"
    let video = item(.video)
    #expect(ViewerPage(image, currentId: image.id) == .image(image))
    #expect(ViewerPage(video, currentId: video.id) == .video(video))
    // Only the page on screen owns the player
    #expect(ViewerPage(video, currentId: image.id) == .poster(video))
    #expect(ViewerPage(item(.voice), currentId: nil) == .unopenable)
    #expect(ViewerPage(item(.file), currentId: nil) == .unopenable)
  }

  @Test("should count the pages under the title, leading with the page a swipe is on")
  func counterSubtitle() {
    let items = album([.image, .video, .image])
    let state = AttachmentViewerUiState(item: items[1], isLoading: false, items: items, index: 1)

    #expect(header(state).subtitle == "2 / 3")
    #expect(header(state, shown: items[2]).subtitle == "3 / 3")
  }

  @Test("should title a lone item by its kind, with no counter")
  func loneTitle() {
    let model = header(AttachmentViewerUiState(item: item(.image), isLoading: false))

    #expect(model.title == "Photo")
    #expect(model.subtitle == nil)
  }

  @Test("should title an item by its sender, and by You when it is ours")
  func senderTitle() {
    var message = ViewerMessage(
      id: "message-1", sender: "Alice Johnson", isOwn: false, sentAt: 1_000, caption: nil,
      details: [:], canReply: true, canForward: true, canDelete: true,
      canReact: true, ownDid: nil, canDeleteForEveryone: false, isWhistle: false)
    let state = AttachmentViewerUiState(item: item(.image), isLoading: false, message: message)
    #expect(header(state).title == "Alice Johnson")

    message.isOwn = true
    let own = AttachmentViewerUiState(item: item(.image), isLoading: false, message: message)
    #expect(header(own).title == "You")
  }

  @Test("should put Reply, Forward, Share, Save and Delete in the menu, each under its condition")
  func menuActions() {
    let message = ViewerMessage(
      id: "message-1", sender: nil, isOwn: false, sentAt: 1_000, caption: nil, details: [:],
      canReply: true, canForward: false, canDelete: true, canReact: true, ownDid: nil,
      canDeleteForEveryone: false, isWhistle: false)
    let own = item(.image, .uploaded, senderId: Fixture.ownDid)
    #expect(own.actions.contains(.export))
    let failed = item(.image, .failed, senderId: Fixture.ownDid)
    #expect(!failed.actions.contains(.export))

    let offered = ViewerMenuActions(message: message, item: item(.image))
    #expect(offered == ViewerMenuActions(message: message, item: own))
    #expect(
      [offered.reply, offered.forward, offered.export, offered.delete]
        == [true, false, true, true])
    #expect(ViewerMenuActions(message: message, item: failed).export == false)
    #expect(ViewerMenuActions(message: message, item: nil).export == false)
  }

  @Test("should show the playback time with the item's length until the player knows one")
  func playbackTimes() {
    #expect(playbackTime(playback: nil, itemDurationMs: 5_000) == "0:00 / 0:05")
    #expect(
      playbackTime(
        playback: PlaybackUi(
          attachmentId: "item-1", isPlaying: true, positionMs: 1_200, durationMs: 0),
        itemDurationMs: 5_000) == "0:01 / 0:05")
    #expect(
      playbackTime(
        playback: PlaybackUi(
          attachmentId: "item-1", isPlaying: true, positionMs: 61_000, durationMs: 125_000),
        itemDurationMs: 5_000) == "1:01 / 2:05")
    #expect(playbackTime(playback: nil, itemDurationMs: nil) == "0:00 / 0:00")
  }

  @Test("should zoom from 1 to 4 and move only while zoomed in")
  func zoomBounds() {
    var zoom = ImageZoom()

    zoom.apply(zoomChange: 0.5, panChange: CGSize(width: 30, height: 10))
    #expect(zoom == ImageZoom())

    zoom.apply(zoomChange: 2, panChange: CGSize(width: 30, height: 10))
    #expect(zoom.scale == 2)
    #expect(zoom.offset == CGSize(width: 30, height: 10))

    zoom.apply(zoomChange: 3, panChange: CGSize(width: -10, height: 5))
    #expect(zoom.scale == ImageZoom.maxZoom)
    #expect(zoom.offset == CGSize(width: 20, height: 15))

    zoom.apply(zoomChange: 0.1, panChange: CGSize(width: 5, height: 5))
    #expect(zoom.scale == 1)
    #expect(zoom.offset == .zero)
  }

  @Test("should let a drag move the picture only once it is zoomed in")
  func panOnlyWhenZoomed() {
    var zoom = ImageZoom()
    #expect(!zoom.canPan)

    zoom.apply(zoomChange: 2, panChange: .zero)
    #expect(zoom.canPan)

    zoom.reset()
    #expect(!zoom.canPan)
  }

  @Test("should hold the pager still while any picture below it is zoomed in")
  func zoomedPictureHoldsThePager() {
    var value = ImageZoomedKey.defaultValue
    #expect(!value)

    ImageZoomedKey.reduce(value: &value, nextValue: { false })
    #expect(!value)

    ImageZoomedKey.reduce(value: &value, nextValue: { true })
    #expect(value)

    // A page further along that is at rest does not undo it
    ImageZoomedKey.reduce(value: &value, nextValue: { false })
    #expect(value)
  }

  @Test("should report zoomed exactly while the picture can be panned, and not once reset")
  func zoomedFollowsPan() {
    var zoom = ImageZoom()
    zoom.apply(zoomChange: 2, panChange: .zero)
    #expect(zoom.canPan)

    zoom.apply(zoomChange: 0.5, panChange: .zero)
    #expect(!zoom.canPan, "pinched back to the fit it can no longer be panned")

    zoom.apply(zoomChange: 3, panChange: CGSize(width: 10, height: 0))
    zoom.reset()
    #expect(!zoom.canPan)
  }

  @Test("should put the image back on a double tap")
  func zoomReset() {
    var zoom = ImageZoom()
    zoom.apply(zoomChange: 3, panChange: CGSize(width: 40, height: -20))

    zoom.reset()

    #expect(zoom == ImageZoom())
  }
}
