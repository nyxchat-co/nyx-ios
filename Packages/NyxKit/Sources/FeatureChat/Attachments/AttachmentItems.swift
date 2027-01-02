import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI

/// The items of one attachment message inside its bubble (`docs/protocols/attachments.md`, "On the
/// device"): one tile per item, in item order, each drawn by its kind. nyx-android's
/// `AttachmentItems`. The caption, when there is one, is the row's own text under them.
///
/// `onBubble` is the bubble's content color; every tile draws from it, so a tile on the accent
/// bubble and one on the glass bubble read as one language. `playback` is where the voice note that
/// is playing or paused stands, if it is one of these. `onAction` is a tap on a tile, or on the
/// control inside it.
///
/// `edgeToEdge` says the bubble holds nothing but these pictures and videos and has no padding, so
/// they run to its edge at its full width and the bubble's own shape rounds them. `meta` is the time
/// line drawn in the bottom corner of the pictures, for an edge-to-edge bubble with no caption
/// under them; nil when the time line is below.
struct AttachmentItems: View {
  let media: MediaSummary
  let onBubble: NyxColor
  var edgeToEdge = false
  var meta: MediaMeta?
  var inlineMeta: AnyView?
  let playback: PlaybackUi?
  let onAction: (AttachmentUi, AttachmentAction) -> Void
  var onSeek: (AttachmentUi, Float) -> Void = { _, _ in }
  var onSpeedCycle: () -> Void = {}

  var body: some View {
    // Two or more pictures and videos make one mosaic; voice notes and files keep their own rows
    let (album, rest) = AlbumModel.split(media.items)
    VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing) {
      if let album {
        AlbumGrid(items: album, onBubble: onBubble, edgeToEdge: edgeToEdge, meta: meta) {
          item, cell in
          switch item.kind {
          case .video:
            VideoTile(item: item, onBubble: onBubble, onAction: onAction, cell: cell)
          default:
            ImageTile(item: item, onBubble: onBubble, onAction: onAction, cell: cell)
          }
        }
      }
      ForEach(rest) { item in
        switch item.kind {
        case .image:
          ImageTile(
            item: item, onBubble: onBubble, onAction: onAction, edgeToEdge: edgeToEdge, meta: meta)
        case .video:
          VideoTile(
            item: item, onBubble: onBubble, onAction: onAction, edgeToEdge: edgeToEdge, meta: meta)
        case .voice:
          VoiceTile(
            item: item, onBubble: onBubble, inlineMeta: inlineMeta,
            playback: playback.flatMap { $0.attachmentId == item.id ? $0 : nil },
            onAction: onAction, onSeek: onSeek, onSpeedCycle: onSpeedCycle)
        case .file: FileTile(item: item, onBubble: onBubble, onAction: onAction)
        }
      }
    }
  }
}

/// A picture: the thumbnail blurred under it until the content decodes, then the content alone
/// (the attachments protocol: a thumbnail is not bound to the content, so it never stands in for
/// one that is here). A tap opens the viewer once the item is readable, and a long press selects
/// the message, or raises the export menu where it cannot be selected; a remote item carries the
/// Download control and its size as well. As a `cell` of an album it fills the slot the grid gives it, says its place in the
/// album, and has no line under it: a problem shows as a badge, and the album says it once.
struct ImageTile: View {
  let item: AttachmentUi
  let onBubble: NyxColor
  let onAction: (AttachmentUi, AttachmentAction) -> Void
  var cell: AlbumCell?
  var edgeToEdge = false
  var meta: MediaMeta?

  @State private var decoded = false
  @State private var failure: AttachmentStatus?
  @Environment(\.selectAttachment) private var selectAttachment
  @Environment(\.isSelectingMessages) private var isSelectingMessages

  var body: some View {
    let model = AttachmentTileModel.of(
      item, failure: failure, selects: selectAttachment != nil, selecting: isSelectingMessages)

    VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing) {
      PictureFrame(
        item: item, onBubble: onBubble, showPreview: !decoded && failure == nil,
        // A cell is told apart by its place in the album, which the picture alone does not say
        label: cell.map { AlbumModel.cellLabel(.image, $0) }
          ?? (item.contentRef != nil ? L10n.string(.attachmentContentDescPhoto) : nil),
        isCell: cell != nil, edgeToEdge: edgeToEdge, gestures: model.gestures, onAction: onAction
      ) {
        if let ref = item.contentRef {
          AttachmentPicture(
            ref: ref, animated: item.animated, label: nil,
            contentMode: mediaContentMode(isCell: cell != nil), onBubble: onBubble,
            onSuccess: {
              decoded = true
              cell?.onFailure(item.id, nil)
            },
            onError: {
              failure = imageFailure($0)
              cell?.onFailure(item.id, failure)
            })
        }
      } overlay: {
        TileOverlay(
          item: item, onBubble: onBubble,
          failure: cell == nil ? failure : AlbumModel.badge(item, decodeFailure: failure),
          control: model.control, onAction: onAction)
        if let meta { MediaTimeOverlay(meta: meta) }
      }
      if cell == nil {
        StatusLineView(line: model.status, onBubble: onBubble)
          .statusInset(edgeToEdge)
      }
    }
    .onChange(of: item.contentRef) {
      decoded = false
      failure = nil
    }
  }
}

/// A video: its poster frame blurred, the play triangle over it and its length in the corner. A tap
/// opens the viewer, while the download is still running too; a long
/// press selects the message, or raises the export menu where it cannot be selected. As a `cell` of
/// an album
/// it fills its slot and says its place in the album, as `ImageTile` does.
struct VideoTile: View {
  let item: AttachmentUi
  let onBubble: NyxColor
  let onAction: (AttachmentUi, AttachmentAction) -> Void
  var cell: AlbumCell?
  var edgeToEdge = false
  var meta: MediaMeta?

  @Environment(\.nyxTheme) private var theme
  @Environment(\.selectAttachment) private var selectAttachment
  @Environment(\.isSelectingMessages) private var isSelectingMessages

  var body: some View {
    let model = AttachmentTileModel.of(
      item, selects: selectAttachment != nil, selecting: isSelectingMessages)

    VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing) {
      PictureFrame(
        item: item, onBubble: onBubble, showPreview: true,
        // The poster carries no label of its own, so the frame says what it is
        label: cell.map { AlbumModel.cellLabel(.video, $0) }
          ?? L10n.string(.attachmentContentDescVideo),
        isCell: cell != nil, edgeToEdge: edgeToEdge, gestures: model.gestures, onAction: onAction
      ) {
        EmptyView()
      } overlay: {
        TileOverlay(
          item: item, onBubble: onBubble,
          failure: cell == nil ? nil : AlbumModel.badge(item, decodeFailure: nil),
          control: model.control, onAction: onAction)
        if item.actions.contains(.open) && item.progress == nil {
          // The glyph alone: the frame is the control, so no second button is announced
          NyxIconView(icon: .playerPlayFilled, size: NyxDimensions.attachmentOverlayIconSize)
            .foregroundStyle(onBubble)
            .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
            .background(onBubble.copy(alpha: AttachmentBubbleDefaults.controlAlpha), in: Circle())
            .allowsHitTesting(false)
        }
        if let duration = item.durationMs {
          Text(formatPlaybackTime(duration))
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(onBubble)
            .padding(.horizontal, NyxDimensions.spacingSmall)
            .padding(.vertical, NyxDimensions.spacingXSmall)
            .background(
              theme.colorScheme.background.copy(alpha: AttachmentBubbleDefaults.scrimAlpha),
              in: AttachmentBubbleDefaults.tileShape
            )
            .padding(NyxDimensions.spacingSmall)
            // The time line, when it is on the picture, has the end corner
            .frame(
              maxWidth: .infinity, maxHeight: .infinity,
              alignment: meta == nil ? .bottomTrailing : .bottomLeading
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        if let meta { MediaTimeOverlay(meta: meta) }
      }
      if cell == nil {
        StatusLineView(line: model.status, onBubble: onBubble)
          .statusInset(edgeToEdge)
      }
    }
  }
}

/// A voice note: the play or pause control, the waveform the sender recorded with it, filled as
/// far as it has played, and the time. A tap or a drag on the track seeks, playing or paused;
/// while a finger is down the time follows it and the note moves when it lifts. Once the note is
/// open the speed chip sits at the end of the row. A remote one shows the Download control in the
/// same place; one still moving shows the ring, with the stop on it while it downloads. A long
/// press on the track selects the message, or raises the export menu where it cannot be selected.
private struct VoiceTile: View {
  let item: AttachmentUi
  let onBubble: NyxColor
  let inlineMeta: AnyView?
  let playback: PlaybackUi?
  let onAction: (AttachmentUi, AttachmentAction) -> Void
  let onSeek: (AttachmentUi, Float) -> Void
  let onSpeedCycle: () -> Void

  /// Where a finger holds the track, until it lifts; the played position is the player's again
  /// then.
  @State private var dragFraction: Float?
  @Environment(\.locale) private var locale
  @Environment(\.selectAttachment) private var selectAttachment
  @Environment(\.isSelectingMessages) private var isSelectingMessages

  var body: some View {
    let model = AttachmentTileModel.of(
      item, playback: playback, selects: selectAttachment != nil, selecting: isSelectingMessages)
    let voice = VoiceTileModel.of(
      item, playback: playback, dragFraction: dragFraction, locale: locale)
    let readout = voice.readout
    let meta = onBubble.copy(alpha: AttachmentBubbleDefaults.metaAlpha)

    VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing) {
      HStack(spacing: NyxDimensions.spacingSmall) {
        TileControlView(control: model.control, item: item, onBubble: onBubble, onAction: onAction)

        VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing) {
          SeekTrack(
            fraction: readout.fraction, enabled: voice.seekEnabled,
            description: L10n.string(.attachmentContentDescVoicePosition),
            stateText: readout.stateText,
            onPreview: { dragFraction = $0 },
            onSeek: { onSeek(item, $0) },
            onLongPress: model.gestures.longPress.map { press in
              { press.perform(on: item, onAction: onAction, onSelect: selectAttachment) }
            }
          ) {
            if let waveform = item.waveform {
              WaveformBars(levels: waveform, progress: readout.fraction, onBubble: onBubble)
            } else {
              // A note that came with no waveform keeps a plain track
              VoiceTrack(progress: readout.fraction, onBubble: onBubble)
            }
          }
          HStack {
            Text(readout.timeText)
              .nyxTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(meta)
            Spacer(minLength: 0)
            if item.actions.contains(.download) {
              Text(formatShortFileSize(item.size))
                .nyxTextStyle(NyxTypography.bodySmall)
                .foregroundStyle(meta)
            }
            if let inlineMeta {
              inlineMeta
            }
          }
          .accessibilityElement(children: .combine)
          .tileAccessibility(
            model.gestures, item: item, onAction: onAction, onSelect: selectAttachment)
        }
        .frame(maxWidth: .infinity)
        // The long press sits beside the play control, so it never also starts the note
        .tileTouches(
          model.gestures, item: item, onAction: onAction, onSelect: selectAttachment)

        // Its own slot at the end of the row, so the bubble keeps its width; only the track gives
        // way
        if let chip = voice.speedChip {
          SpeedChip(model: chip, onBubble: onBubble, onClick: onSpeedCycle)
        }
      }
      .frame(minWidth: NyxDimensions.attachmentVoiceMinWidth, maxWidth: .infinity)
      StatusLineView(line: model.status, onBubble: onBubble)
    }
    .onChange(of: item.id) { dragFraction = nil }
  }
}

/// A file: a card with the document glyph, the name and the size and type; the type is what the
/// bytes were recognised as when that is not what the sender claimed. Nothing renders documents in
/// the app, so a tap on a received card that is here raises its export menu; a long press selects
/// the message, or raises the menu too where it cannot be selected. A remote one carries the
/// Download control, one still coming the ring with the stop on it.
private struct FileTile: View {
  let item: AttachmentUi
  let onBubble: NyxColor
  let onAction: (AttachmentUi, AttachmentAction) -> Void

  @Environment(\.selectAttachment) private var selectAttachment
  @Environment(\.isSelectingMessages) private var isSelectingMessages

  var body: some View {
    let model = AttachmentTileModel.of(
      item, selects: selectAttachment != nil, selecting: isSelectingMessages)

    VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing) {
      HStack(spacing: NyxDimensions.spacingSmall) {
        HStack(spacing: NyxDimensions.spacingSmall) {
          NyxIconView(
            icon: .fileDescription, size: NyxDimensions.attachmentFileIconSize,
            label: L10n.string(.attachmentContentDescFile)
          )
          .foregroundStyle(onBubble)
          .frame(
            width: NyxDimensions.attachmentFileIconTile,
            height: NyxDimensions.attachmentFileIconTile
          )
          .background(
            onBubble.copy(alpha: AttachmentBubbleDefaults.placeholderAlpha),
            in: AttachmentBubbleDefaults.tileShape)

          VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
            Text(item.name ?? L10n.string(.attachmentPreviewFile))
              .nyxTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(onBubble)
              .lineLimit(2)
              .truncationMode(.tail)
            Text(fileMeta(item))
              .nyxTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(onBubble.copy(alpha: AttachmentBubbleDefaults.metaAlpha))
              .lineLimit(1)
              .truncationMode(.tail)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .tileGestures(
          model.gestures, item: item, onAction: onAction, onSelect: selectAttachment)

        TileControlView(control: model.control, item: item, onBubble: onBubble, onAction: onAction)
      }
      .padding(NyxDimensions.spacingSmall)
      .frame(minWidth: NyxDimensions.attachmentVoiceMinWidth, maxWidth: .infinity)
      .overlay {
        AttachmentBubbleDefaults.tileShape
          .strokeBorder(
            onBubble.copy(alpha: AttachmentBubbleDefaults.borderAlpha).color,
            lineWidth: NyxDimensions.borderWidthThin)
      }
      .clipShape(AttachmentBubbleDefaults.tileShape)
      StatusLineView(line: model.status, onBubble: onBubble)
    }
  }
}

/// The separator of a file card's meta line: nyx-android's `META_SEPARATOR`, a literal as there.
let fileMetaSeparator = "·"

/// "1.2 MB · application/pdf": the size, and the type the card prints
/// (`AttachmentUi.shownMediaType`): what the bytes were recognised as when the data layer found
/// they are not what the descriptor claims, so a "PDF" that is an app or a page says so, and the
/// claim otherwise.
func fileMeta(_ item: AttachmentUi) -> String {
  "\(formatShortFileSize(item.size)) \(fileMetaSeparator) \(item.shownMediaType)"
}

/// The frame of a picture tile: one square of the bubble's width, the placeholder fill, and the
/// thumbnail blurred over it while `showPreview`; the whole picture is drawn in its own shape. The
/// picture carries the tile's gestures and its spoken label; the overlay sits above it. A cell of
/// an album (`isCell`) fills the slot the grid gives it instead, and leaves the rounding to the
/// grid's outer edge. An `edgeToEdge` picture is cut by the bubble's own shape, not by a second one
/// inside it.
private struct PictureFrame<Content: View, Overlay: View>: View {
  let item: AttachmentUi
  let onBubble: NyxColor
  let showPreview: Bool
  let label: String?
  var isCell = false
  var edgeToEdge = false
  let gestures: TileGestures
  let onAction: (AttachmentUi, AttachmentAction) -> Void
  @ViewBuilder let content: () -> Content
  @ViewBuilder let overlay: () -> Overlay

  @Environment(\.selectAttachment) private var selectAttachment

  var body: some View {
    ZStack {
      ZStack {
        onBubble.copy(alpha: AttachmentBubbleDefaults.placeholderAlpha).color
        if showPreview, let ref = item.previewRef {
          // The content image, or the tile itself, carries the spoken label
          AttachmentImage(ref: ref, label: nil)
            .blur(radius: NyxDimensions.attachmentThumbnailBlur)
        }
        content()
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label ?? "")
      .accessibilityHidden(label == nil && gestures.tap == nil && gestures.longPress == nil)
      .tileAccessibility(
        gestures, item: item, onAction: onAction, onSelect: selectAttachment)
      overlay()
    }
    .modifier(PictureSizing(item: item, isCell: isCell, edgeToEdge: edgeToEdge))
    // The whole frame takes the touches, the overlay too; its controls keep their own taps
    .tileTouches(gestures, item: item, onAction: onAction, onSelect: selectAttachment)
  }
}

/// The size of a picture frame: the whole picture in its own shape, as wide as the bubble allows
/// and no taller than `NyxDimensions.attachmentMediaMaxHeight` (`fitMediaSize`), cut to the tile's
/// corner unless the bubble cuts it; or all the slot of an album's cell, clipped to it.
private struct PictureSizing: ViewModifier {
  let item: AttachmentUi
  let isCell: Bool
  let edgeToEdge: Bool

  func body(content: Content) -> some View {
    if isCell {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    } else {
      let size = fitMediaSize(
        aspectRatio: item.aspectRatio,
        maxWidth: AttachmentBubbleDefaults.mediaWidth(edgeToEdge: edgeToEdge),
        maxHeight: NyxDimensions.attachmentMediaMaxHeight)
      // The size is the most the frame takes: a bubble narrower than it narrows the frame at the
      // same ratio instead of squeezing its width alone
      content
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .frame(maxWidth: size.width, maxHeight: size.height)
        .clipped()
        .clipShapeUnless(edgeToEdge, AttachmentBubbleDefaults.tileShape)
    }
  }
}

extension View {
  /// The line under an edge-to-edge picture sits in the bubble's padding, not against its edge.
  @ViewBuilder
  fileprivate func statusInset(_ edgeToEdge: Bool) -> some View {
    if edgeToEdge { padding(NyxDimensions.messageBubblePadding) } else { self }
  }

  @ViewBuilder
  func clipShapeUnless(_ skip: Bool, _ shape: some Shape) -> some View {
    if skip { self } else { clipShape(shape) }
  }
}
