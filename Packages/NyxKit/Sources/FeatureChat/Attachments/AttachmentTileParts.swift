import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI

/// What sits over a picture while it is not simply there: the ring while bytes move, the Download
/// control with the size for a remote item, the broken-picture glyph when the content could not be
/// decoded, and a scrim under the Download control so it reads over any thumbnail.
struct TileOverlay: View {
  let item: AttachmentUi
  let onBubble: NyxColor
  let failure: AttachmentStatus?
  let control: AttachmentTileModel.TileControl?
  let onAction: (AttachmentUi, AttachmentAction) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let scrim = theme.colorScheme.background.copy(alpha: AttachmentBubbleDefaults.scrimAlpha)
    if let failure {
      ZStack {
        scrim.color
        NyxIconView(
          icon: .photoOff, size: NyxDimensions.attachmentOverlayIconSize,
          label: L10n.string(attachmentStatusText(failure, kind: item.claimedKind))
        )
        .foregroundStyle(onBubble.copy(alpha: AttachmentBubbleDefaults.failedPictureAlpha))
      }
    } else if case .ring = control {
      TileControlView(control: control, item: item, onBubble: onBubble, onAction: onAction)
    } else if item.actions.contains(.download) {
      VStack(spacing: 0) {
        TileControlView(control: control, item: item, onBubble: onBubble, onAction: onAction)
        Text(formatShortFileSize(item.size))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(onBubble)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(scrim.color)
    }
  }
}

/// A tile's round control as `AttachmentTileModel` decides it: a glass button (Download, Play,
/// Pause), the transfer ring, or a voice note's dimmed glyph. A full touch target even though the
/// glyph is small.
struct TileControlView: View {
  let control: AttachmentTileModel.TileControl?
  let item: AttachmentUi
  let onBubble: NyxColor
  let onAction: (AttachmentUi, AttachmentAction) -> Void

  var body: some View {
    switch control {
    case .button(let glyph, let label, let action):
      TileControlButton(glyph: glyph, label: label, onBubble: onBubble) {
        onAction(item, action)
      }
    case .ring(let progress, let cancel):
      TransferRing(
        progress: progress, onBubble: onBubble,
        onCancel: cancel.map { action in { onAction(item, action) } })
    case .placeholder:
      NyxIconView(
        icon: .playerPlayFilled, size: NyxDimensions.iconSizeMedium,
        label: L10n.string(.attachmentContentDescVoice)
      )
      .foregroundStyle(onBubble.copy(alpha: AttachmentBubbleDefaults.metaAlpha))
      .frame(
        width: NyxDimensions.attachmentFileIconTile, height: NyxDimensions.attachmentFileIconTile
      )
      .background(onBubble.copy(alpha: AttachmentBubbleDefaults.placeholderAlpha), in: Circle())
      .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
    case nil:
      EmptyView()
    }
  }
}

/// The ring that shows how much of an upload or a download is done. With `onCancel`, the stop on a
/// download: the ring is the control, the close glyph sits in it, and VoiceOver hears "Cancel
/// download". The sender's ring has no stop: Cancel under the bubble takes the whole message
///.
private struct TransferRing: View {
  let progress: Float
  let onBubble: NyxColor
  let onCancel: (() -> Void)?

  var body: some View {
    let ring = ZStack {
      Circle()
        .stroke(
          onBubble.copy(alpha: AttachmentBubbleDefaults.trackAlpha).color,
          lineWidth: NyxDimensions.attachmentProgressStroke)
      Circle()
        .trim(from: 0, to: CGFloat(unitFraction(progress)))
        .stroke(
          onBubble.color,
          style: StrokeStyle(lineWidth: NyxDimensions.attachmentProgressStroke, lineCap: .butt)
        )
        .rotationEffect(.degrees(-90))
    }
    .padding(NyxDimensions.attachmentProgressStroke / 2)
    .frame(
      width: NyxDimensions.attachmentProgressSize, height: NyxDimensions.attachmentProgressSize)

    if let onCancel {
      Button(action: onCancel) {
        ZStack {
          ring
          NyxIconView(icon: .x, size: NyxDimensions.iconSizeSmall)
            .foregroundStyle(onBubble)
        }
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .contentShape(Circle())
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityLabel(L10n.string(.attachmentActionCancelDownload))
      .accessibilityValue(
        Text(unitFraction(progress), format: .percent.precision(.fractionLength(0))))
    } else {
      ring
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .accessibilityElement()
        .accessibilityValue(
          Text(unitFraction(progress), format: .percent.precision(.fractionLength(0))))
    }
  }
}

/// The waveform of a voice note as bars: each the loudest of its share of the note, the played part
/// in the bubble's content color and the rest in the track's. Filled from the start edge, so in a
/// right-to-left layout the bars run right to left with the time. Decorative: the time beside it
/// says where the note stands.
struct WaveformBars: View {
  let levels: [Int]
  let progress: Float
  let onBubble: NyxColor

  @Environment(\.layoutDirection) private var layoutDirection

  var body: some View {
    let played = onBubble.color
    let rest = onBubble.copy(alpha: AttachmentBubbleDefaults.trackAlpha).color
    let rtl = layoutDirection == .rightToLeft
    Canvas { context, size in
      guard !levels.isEmpty else { return }
      let pitch = size.width / CGFloat(levels.count)
      let bar = min(NyxDimensions.attachmentWaveformBarWidth, pitch)
      let playedCount = Int(CGFloat(unitFraction(progress)) * CGFloat(levels.count))
      for (index, level) in levels.enumerated() {
        let height = max(
          NyxDimensions.attachmentWaveformBarMinHeight,
          CGFloat(min(max(level, 0), AttachmentUi.maxLevel)) * size.height
            / CGFloat(AttachmentUi.maxLevel))
        let slot = rtl ? levels.count - 1 - index : index
        let rect = CGRect(
          x: CGFloat(slot) * pitch + (pitch - bar) / 2, y: (size.height - height) / 2, width: bar,
          height: height)
        context.fill(
          Path(roundedRect: rect, cornerRadius: bar / 2),
          with: .color(index < playedCount ? played : rest))
      }
    }
    // Drawn by slot, already mirrored for a right-to-left layout
    .environment(\.layoutDirection, .leftToRight)
    .frame(maxWidth: .infinity)
    .frame(height: NyxDimensions.attachmentWaveformHeight)
    .accessibilityHidden(true)
  }
}

/// The plain track of a voice note that came with no waveform, filled as far as it has played.
struct VoiceTrack: View {
  let progress: Float
  let onBubble: NyxColor

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(onBubble.copy(alpha: AttachmentBubbleDefaults.trackAlpha).color)
        Capsule()
          .fill(onBubble.color)
          .frame(width: proxy.size.width * CGFloat(unitFraction(progress)))
      }
    }
    .frame(maxWidth: .infinity)
    .frame(height: NyxDimensions.attachmentVoiceTrackHeight)
    .accessibilityHidden(true)
  }
}

/// The line under a tile that says where the item stands. Nothing when the tile already
/// shows it. Failures borrow the app's inline-error red, like the row's own "Not sent".
struct StatusLineView: View {
  @Environment(\.nyxTheme) private var theme
  let line: AttachmentTileModel.StatusLine?
  let onBubble: NyxColor

  var body: some View {
    if let line {
      Text(line.text)
        .nyxTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(
          line.isFailure
            ? theme.colors.errorText : onBubble.copy(alpha: AttachmentBubbleDefaults.metaAlpha))
    }
  }
}

/// The attachments protocol line for why a message failed to send, under its bubble beside Retry:
/// nyx-android's `sendFailureText`.
func sendFailureText(_ failure: AttachmentSendFailure) -> String {
  let key: L10nKey =
    switch failure {
    case .sourceGone: .attachmentErrorSourceGone
    case .tooLarge: .attachmentErrorTooLarge
    case .tooLong: .attachmentErrorTooLong
    case .prepareFailed: .attachmentErrorPrepare
    case .serverUnavailable: .attachmentErrorServerUnavailable
    case .dailyLimit: .attachmentErrorDailyLimit
    case .notAccepted: .attachmentErrorNotAccepted
    }
  return L10n.string(key)
}

/// The "Cancel" line under one of our own attachment messages whose descriptor has not left (the
/// attachments protocol, "Cancel"), beside the retry line a failed one shows: nyx-android's
/// `CancelAffordance`. A named control, like the retry affordance, so VoiceOver hears it and
/// nothing hides behind the picture.
struct CancelAffordance: View {
  let onCancelClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  /// The control's text: "Cancel".
  static var label: String { L10n.string(.attachmentActionCancel) }

  /// What VoiceOver says the control does, Android's click label: "Cancel sending this message".
  static var actionLabel: String { L10n.string(.attachmentActionCancelDescription) }

  var body: some View {
    let tint = theme.colorScheme.onSurface.copy(alpha: MessageItemDefaults.metaAlpha)
    Button(action: onCancelClick) {
      HStack(spacing: NyxDimensions.messageRowSpacing) {
        // The label beside it already names the action
        NyxIconView(icon: .x, size: NyxDimensions.statusIconSize)
        Text(Self.label)
          .nyxTextStyle(NyxTypography.bodySmall)
      }
      .foregroundStyle(tint)
      .padding(.horizontal, NyxDimensions.spacingXSmall)
      .frame(minWidth: NyxDimensions.minTouchTarget, minHeight: NyxDimensions.minTouchTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityHint(Self.actionLabel)
  }
}

#Preview("AttachmentItems") {
  let file = Attachment(
    id: "1", index: 0, kind: .file, mediaType: "application/pdf", sniffedType: nil,
    filename: "report.pdf", size: 184_000, width: nil, height: nil, durationMs: nil,
    transferState: .remote, transferredBytes: 0, peerFetchState: nil)
  let voice = Attachment(
    id: "2", index: 1, kind: .voice, mediaType: "audio/mp4", sniffedType: nil, filename: nil,
    size: 40_000, width: nil, height: nil, durationMs: 7_400, transferState: .available,
    transferredBytes: 40_000, peerFetchState: nil, waveform: Array(stride(from: 0, to: 255, by: 6)))
  let photo = Attachment(
    id: "3", index: 2, kind: .image, mediaType: "image/jpeg", sniffedType: nil, filename: nil,
    size: 2_000_000, width: 2048, height: 1536, durationMs: nil, transferState: .downloading,
    transferredBytes: 800_000, peerFetchState: nil)
  AttachmentItems(
    media: MediaSummary(
      items: [file, voice, photo].map {
        $0.toAttachmentUi(messageId: "m", isOwn: false, messageStatus: .delivered, canExport: true)
      }),
    onBubble: NyxPalette.dark.content, playback: nil, onAction: { _, _ in }
  )
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
