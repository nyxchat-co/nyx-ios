import NyxDesignSystem
import NyxDomain
import NyxProtocol
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// How a lone picture or video is sized in its bubble and when the bubble runs edge to edge:
/// nyx-android's `MediaFit` cases.
struct MediaFitTests {
  private static let full = AttachmentBubbleDefaults.mediaWidth(edgeToEdge: true)
  private static let maxHeight = NyxDimensions.attachmentMediaMaxHeight

  @Test("a landscape picture takes the full width and its height follows the ratio")
  func landscape() {
    let size = fitMediaSize(aspectRatio: 2, maxWidth: Self.full, maxHeight: Self.maxHeight)
    #expect(size.width == Self.full)
    #expect(abs(size.height - Self.full / 2) < 0.001)
  }

  @Test("a tall picture stops at the height bound and gets narrower at the same ratio")
  func tall() {
    let size = fitMediaSize(aspectRatio: 0.25, maxWidth: Self.full, maxHeight: Self.maxHeight)
    #expect(size.height == Self.maxHeight)
    #expect(abs(size.width - Self.maxHeight * 0.25) < 0.001)
    #expect(size.width < Self.full)
  }

  @Test("a missing, zero, negative or non-finite ratio falls back to the default")
  func unusableRatio() {
    let expected = fitMediaSize(
      aspectRatio: AttachmentBubbleDefaults.defaultAspectRatio, maxWidth: Self.full,
      maxHeight: Self.maxHeight)
    for ratio in [nil, 0, -1, Float.infinity, Float.nan] as [Float?] {
      #expect(
        fitMediaSize(aspectRatio: ratio, maxWidth: Self.full, maxHeight: Self.maxHeight)
          == expected)
    }
  }

  @Test("a narrow bubble scales the frame down at the same ratio")
  func narrow() {
    let size = fitMediaSize(aspectRatio: 1.5, maxWidth: 150, maxHeight: Self.maxHeight)
    #expect(size.width == 150)
    #expect(abs(size.height - 100) < 0.001)
  }

  @Test("the media frame never fills the bubble's padding width when edge to edge")
  func edgeWidth() {
    #expect(Self.full == NyxDimensions.messageBubbleMaxWidth)
    #expect(
      AttachmentBubbleDefaults.mediaWidth(edgeToEdge: false)
        == NyxDimensions.messageBubbleMaxWidth - 2 * NyxDimensions.messageBubblePadding)
  }

  // MARK: Edge to edge

  private static func item(
    _ kind: AttachmentKind, ratio: Float? = nil, id: String = "i"
  ) -> AttachmentUi {
    AttachmentUi(
      id: id, messageId: "m", kind: kind, claimedKind: kind, mediaType: "x/y", sniffedType: nil,
      shownMediaType: "x/y", typeMismatch: false, aspectRatio: ratio, durationMs: nil, size: 1,
      name: nil, waveform: nil, state: .available, progress: nil, isOwn: false, previewRef: nil,
      contentRef: nil, actions: [], status: nil)
  }

  @Test("a message of only pictures and videos runs edge to edge")
  func onlyPictures() {
    let media = MediaSummary(items: [Self.item(.image), Self.item(.video, id: "j")])
    #expect(isEdgeToEdgeMedia(media, quote: nil, preview: nil))
  }

  @Test("a file, a voice note, a quote or a preview keeps the bubble's padding")
  func notEdgeToEdge() {
    #expect(!isEdgeToEdgeMedia(MediaSummary(items: [Self.item(.file)]), quote: nil, preview: nil))
    #expect(!isEdgeToEdgeMedia(MediaSummary(items: [Self.item(.voice)]), quote: nil, preview: nil))
    #expect(
      !isEdgeToEdgeMedia(
        MediaSummary(items: [Self.item(.image), Self.item(.file, id: "f")]), quote: nil,
        preview: nil))
    #expect(!isEdgeToEdgeMedia(nil, quote: nil, preview: nil))
    #expect(!isEdgeToEdgeMedia(MediaSummary(items: []), quote: nil, preview: nil))
  }

  @Test("a text bubble leaves the opposite gutter on a phone and stops at the cap on a tablet")
  func textBubbleWidth() {
    let gutter = NyxDimensions.bubbleOppositeGutter
    #expect(textBubbleMaxWidth(rowWidth: 288) == 288 - gutter)
    #expect(textBubbleMaxWidth(rowWidth: 360) == 360 - gutter)
    #expect(textBubbleMaxWidth(rowWidth: 1000) == NyxDimensions.bubbleMaxWidthCap)
  }

  @MainActor
  @Test("a text bubble takes the row's width less the gutter, or the list's width when it is known")
  func textBubbleWidthIsApplied() {
    let words = String(repeating: "word ", count: 60)
    func width(listMax: CGFloat?) -> CGFloat {
      LayoutHost.fittingSize(
        of: Text(words)
          .bubbleWidth(edgeToEdge: false, media: nil, alignment: .leading)
          .environment(\.textBubbleListMaxWidth, listMax),
        proposal: CGSize(width: 300, height: 1_000)
      ).width
    }
    let uncapped = width(listMax: nil)
    #expect(uncapped <= 300 - NyxDimensions.bubbleOppositeGutter && uncapped > 200)
    // Wrapped text fills the proposal to its last whole word, so the width is under the cap
    let capped = width(listMax: 200)
    #expect(capped <= 200 && capped > 150)
  }

  @Test("the bubble is as wide as its one picture, and the whole width for an album")
  func bubbleWidth() {
    let tall = MediaSummary(items: [Self.item(.image, ratio: 0.25)])
    let expected = fitMediaSize(
      aspectRatio: 0.25, maxWidth: Self.full, maxHeight: Self.maxHeight
    ).width
    #expect(edgeBubbleMaxWidth(tall) == expected)
    #expect(bubbleMaxWidth(edgeToEdge: true, media: tall) == expected)

    let album = MediaSummary(items: [
      Self.item(.image, ratio: 0.25), Self.item(.image, ratio: 2, id: "j"),
    ])
    #expect(edgeBubbleMaxWidth(album) == Self.full)
    #expect(bubbleMaxWidth(edgeToEdge: false, media: tall) == NyxDimensions.messageBubbleMaxWidth)
  }

  @Test("a lone picture is shown whole and an album's cell fills its slot")
  func contentModes() {
    #expect(mediaContentMode(isCell: false) == .fit)
    #expect(mediaContentMode(isCell: true) == .fill)
  }

  @Test("a picture without a caption carries its time and its timer mark on the picture")
  func captionlessPictureCarriesTheTimerMark() {
    let meta = MediaMeta.onPicture(
      edgeToEdge: true, content: "  ", time: "12:30", timed: 3_600, failed: false)

    #expect(meta == MediaMeta(time: "12:30", timed: 3_600, failed: false))
    #expect(
      MediaMeta.onPicture(
        edgeToEdge: true, content: "", time: "12:30", timed: nil, failed: true)
        == MediaMeta(time: "12:30", timed: nil, failed: true))
  }

  @Test("a scheduled picture carries the time it goes in place of its own")
  func scheduledPictureCarriesItsTime() {
    let meta = MediaMeta.onPicture(
      edgeToEdge: true, content: "", time: "12:30", timed: nil, failed: false, scheduledAt: 5_000)

    #expect(meta?.scheduledAt == 5_000)
  }

  @Test("a picture with a caption, or not edge to edge, carries no meta on the picture")
  func captionedPictureCarriesNoMeta() {
    #expect(
      MediaMeta.onPicture(
        edgeToEdge: true, content: "look", time: "12:30", timed: 3_600, failed: false) == nil)
    #expect(
      MediaMeta.onPicture(
        edgeToEdge: false, content: "", time: "12:30", timed: 3_600, failed: false) == nil)
  }
}
