import NyxDesignSystem
import NyxDomain
import SwiftUI

/// The size of a picture or video in a bubble: the whole of it, with no crop, inside `maxWidth` by
/// `maxHeight`. It takes the full width when its shape allows, and gets narrower, keeping its
/// ratio, when the height cap is reached first.
///
/// `aspectRatio` is width over height as `AttachmentUi.aspectRatio` holds it (the stored size, else
/// the thumbnail's); a missing or unusable one falls back to
/// `AttachmentBubbleDefaults.defaultAspectRatio`.
func fitMediaSize(aspectRatio: Float?, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
  let usable = aspectRatio.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
  let ratio = CGFloat(usable ?? AttachmentBubbleDefaults.defaultAspectRatio)
  let heightAtFullWidth = maxWidth / ratio
  if heightAtFullWidth <= maxHeight {
    return CGSize(width: maxWidth, height: heightAtFullWidth)
  }
  return CGSize(width: maxHeight * ratio, height: maxHeight)
}

/// How a picture is drawn into its frame: a lone photo or video is shown whole (`.fit`), so a
/// ratio the frame had to hold to a range, or one that was not known, letterboxes on the
/// placeholder fill instead of cutting the picture; a cell of an album fills its slot (`.fill`).
func mediaContentMode(isCell: Bool) -> ContentMode { isCell ? .fill : .fit }

/// The widest an edge-to-edge bubble of `media` grows: the width of its one picture or video, so a
/// long caption wraps under it and leaves no bare strip of bubble beside it; the full bubble for an
/// album, which fills it.
func edgeBubbleMaxWidth(_ media: MediaSummary) -> CGFloat {
  let visual = media.items.filter(\.isVisual)
  let full = AttachmentBubbleDefaults.mediaWidth(edgeToEdge: true)
  guard visual.count == 1, let single = visual.first else { return full }
  return fitMediaSize(
    aspectRatio: single.aspectRatio, maxWidth: full,
    maxHeight: NyxDimensions.attachmentMediaMaxHeight
  ).width
}

/// Whether a bubble is nothing but pictures and videos: no quote above them and no preview card.
/// Such a bubble drops its padding and the pictures run to its edge; a caption under them keeps
/// the padding of its own: nyx-android's `isEdgeToEdgeMedia`, less the deleted and view-once
/// placeholders this app has none of.
func isEdgeToEdgeMedia(_ media: MediaSummary?, quote: QuoteUi?, preview: LinkPreviewUi?) -> Bool {
  guard let media, !media.items.isEmpty else { return false }
  return media.items.allSatisfy(\.isVisual) && quote == nil && preview == nil
}

/// The widest a bubble with media grows: the fixed width, or, edge to edge, the width of its one
/// picture.
func bubbleMaxWidth(edgeToEdge: Bool, media: MediaSummary?) -> CGFloat {
  if edgeToEdge, let media { return edgeBubbleMaxWidth(media) }
  return NyxDimensions.messageBubbleMaxWidth
}

/// The widest a text bubble grows in a row `rowWidth` wide: the row less the opposite gutter,
/// capped for tablets and landscape.
func textBubbleMaxWidth(rowWidth: CGFloat) -> CGFloat {
  min(max(rowWidth - NyxDimensions.bubbleOppositeGutter, 0), NyxDimensions.bubbleMaxWidthCap)
}

/// The widest a text bubble grows in this list, worked out once from the list's width so that a row
/// the selection mode shifts sideways keeps the width of the rest. Nil outside a list, where the
/// bubble takes it from the row it stands in.
private struct TextBubbleListMaxWidthKey: EnvironmentKey {
  static var defaultValue: CGFloat? { nil }
}

extension EnvironmentValues {
  var textBubbleListMaxWidth: CGFloat? {
    get { self[TextBubbleListMaxWidthKey.self] }
    set { self[TextBubbleListMaxWidthKey.self] = newValue }
  }
}

/// Proposes a text bubble `listMax`, or `textBubbleMaxWidth` of the width its row offers when the
/// list's is not known.
private struct TextBubbleWidth: Layout {
  let listMax: CGFloat?

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews[0].sizeThatFits(capped(proposal))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews[0].place(at: bounds.origin, proposal: capped(proposal))
  }

  private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
    let width: CGFloat
    if let listMax {
      width = min(proposal.width ?? listMax, listMax)
    } else {
      width =
        proposal.width.map { textBubbleMaxWidth(rowWidth: $0) } ?? NyxDimensions.bubbleMaxWidthCap
    }
    return ProposedViewSize(width: width, height: proposal.height)
  }
}

private struct BubbleWidth: ViewModifier {
  let edgeToEdge: Bool
  let media: MediaSummary?
  let alignment: Alignment
  @Environment(\.textBubbleListMaxWidth) private var listMax

  @ViewBuilder
  func body(content: Content) -> some View {
    if media == nil {
      TextBubbleWidth(listMax: listMax) { content }
    } else {
      content.frame(
        maxWidth: bubbleMaxWidth(edgeToEdge: edgeToEdge, media: media), alignment: alignment)
    }
  }
}

extension View {
  /// Limits a bubble's width: a text bubble to the row less the opposite gutter, one with media to
  /// its fixed width.
  func bubbleWidth(edgeToEdge: Bool, media: MediaSummary?, alignment: Alignment) -> some View {
    modifier(BubbleWidth(edgeToEdge: edgeToEdge, media: media, alignment: alignment))
  }
}

/// What a picture bubble without a caption says on the picture itself: its time, the timer mark
/// when the message disappears, and the failed mark when it was not sent.
struct MediaMeta: Equatable {
  let time: String
  let timed: Int?
  let failed: Bool
  /// When the message is to be sent, said in place of its time.
  var scheduledAt: Int64?

  /// The meta of an edge-to-edge bubble whose text is blank, which carries it on the picture; nil
  /// for any other bubble, which carries it on a line of its own under the text.
  static func onPicture(
    edgeToEdge: Bool, content: String, time: String, timed: Int?, failed: Bool,
    scheduledAt: Int64? = nil
  ) -> MediaMeta? {
    guard edgeToEdge && KotlinText.isBlank(content) else { return nil }
    return MediaMeta(time: time, timed: timed, failed: failed, scheduledAt: scheduledAt)
  }
}

/// The time line of a picture bubble without a caption: the same marks as the line under a text,
/// in the bottom corner of the picture on a dark scrim and in white, so it reads over any photo,
/// a white one included (the palette's `mediaScrim` at `AttachmentBubbleDefaults.metaScrimAlpha`). The failed mark sits on a
/// white disc, since its red would vanish on the scrim: nyx-android's `MediaTimeOverlay`, less the
/// edited mark this app has none of.
struct MediaTimeOverlay: View {
  @Environment(\.nyxTheme) private var theme
  let meta: MediaMeta
  var alignment: Alignment = .bottomTrailing

  var body: some View {
    let ink = theme.colors.onMedia
    HStack(spacing: NyxDimensions.messageRowSpacing) {
      if let timed = meta.timed { TimedMark(secs: timed, tint: ink) }
      if let scheduledAt = meta.scheduledAt {
        ScheduledMeta(at: scheduledAt, tint: ink)
      } else {
        Text(meta.time)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(ink)
      }
      if meta.failed {
        MessageStatusIcon(status: .failed)
          .background(ink.color, in: Circle())
      }
    }
    .padding(.horizontal, NyxDimensions.spacingSmall)
    .padding(.vertical, NyxDimensions.spacingXSmall)
    .background(
      theme.colors.mediaScrim.copy(alpha: AttachmentBubbleDefaults.metaScrimAlpha).color,
      in: AttachmentBubbleDefaults.tileShape
    )
    .padding(NyxDimensions.spacingSmall)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    .allowsHitTesting(false)
  }
}

extension MediaSummary {
  /// Whether the message is one voice note, which carries its time on the line of its duration
  /// rather than on a line of its own.
  var carriesInlineMeta: Bool { items.count == 1 && items[0].kind == .voice }
}
