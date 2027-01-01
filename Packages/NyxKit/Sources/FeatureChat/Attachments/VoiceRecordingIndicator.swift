import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The strip that stands in the composer's field while a voice note is recorded
/// (`docs/protocols/attachments.md`, "On the device"), from the moment the recording starts: a
/// pulsing red dot in the theme's error colour, the time so far as m:ss, how loud it has been and,
/// while the mic is held, the cue to slide towards the start edge to cancel. The cue fades as the
/// finger slides (`slideProgress`, 0 to 1), so the cancel can be seen coming. Once `locked` the cue
/// is gone and the hand is free: the bin, which deletes the recording, stands first. Held, VoiceOver
/// cancels through the mic's own action (`VoiceRecordButton`). nyx-android's `RecordingStrip`, as
/// its desktop draws it. At the accessibility text sizes the cue takes a line of its own, where it
/// is read whole.
///
/// It alone reads `meter`, so a sample redraws the strip and nothing around it.
struct VoiceRecordingIndicator: View {
  let meter: VoiceMeter
  var slideProgress: Float = 0
  var locked = false
  var onDiscard: () -> Void = {}

  @Environment(\.nyxTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var textSize

  /// The time so far, as m:ss.
  var timeText: String { formatPlaybackTime(meter.reading.elapsedMs) }

  /// Whether the cue stands at the end: only while a finger holds the mic.
  var showsSlideCue: Bool { !locked }

  /// Whether the bin stands first: only once the recording goes on by itself.
  var showsBin: Bool { locked }

  /// VoiceOver's value of the time: a locked recording goes on by itself, which is said.
  var lockedValue: String { locked ? L10n.string(.attachmentVoiceLocked) : "" }

  /// The dot's alpha `phase` (0 to 1) into its one-second loop: up over the first fifth, full until
  /// three fifths, down by four fifths, dark for the rest.
  static func dotAlpha(at phase: Double) -> Double {
    switch phase {
    case ..<0.2: phase / 0.2
    case ..<0.6: 1
    case ..<0.8: (0.8 - phase) / 0.2
    default: 0
    }
  }

  var body: some View {
    VStack(alignment: .trailing, spacing: 0) {
      line

      if showsSlideCue && textSize.isAccessibilitySize {
        slideCue
      }
    }
  }

  /// The bin, the dot, the time and the waveform, with the cue at the end where it fits beside them.
  private var line: some View {
    let scheme = theme.colorScheme

    return HStack(spacing: .ui(10)) {
      if showsBin {
        Button(action: onDiscard) {
          NyxIconView(icon: .trash, size: NyxDimensions.iconSizeSmall)
            .foregroundStyle(theme.colors.content)
            .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(NyxPressStyle())
        .accessibilityLabel(L10n.string(.attachmentVoiceRecordCancel))
      }

      TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
        Circle()
          .fill(scheme.error.color)
          .opacity(reduceMotion ? 1 : Self.dotAlpha(at: phase))
      }
      .frame(
        width: NyxDimensions.composerRecordingDotSize,
        height: NyxDimensions.composerRecordingDotSize
      )
      .accessibilityHidden(true)

      Text(timeText)
        .monospacedDigit()
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(scheme.onBackground)
        .lineLimit(1)
        .fixedSize()
        .accessibilityValue(lockedValue)

      VoiceLiveWaveform(levels: meter.reading.levels)

      if showsSlideCue && !textSize.isAccessibilitySize {
        slideCue
      }
    }
  }

  /// At the end edge. Where large text or a narrow phone leaves too little room it shrinks, and then
  /// is cut, rather than pushing the time out.
  private var slideCue: some View {
    let supporting = theme.colorScheme.onBackground.copy(alpha: AttachmentDefaults.supportingAlpha)
    return HStack(spacing: 0) {
      NyxIconView(icon: .chevronLeft, size: NyxDimensions.iconSizeSmall)
        .foregroundStyle(supporting)
      Text(L10n.string(.attachmentVoiceSlideToCancel))
        .nyxTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(supporting)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .truncationMode(.tail)
    }
    .opacity(Double(1 - min(max(slideProgress, 0), 1)))
    // Before the waveform, which keeps its least width
    .layoutPriority(1)
  }
}

/// The recording's waveform: as many bars as fit, the newest of the recording; what is still to come
/// stands faded, so the bars fill as it goes.
struct VoiceLiveWaveform: View {
  let levels: [Int]

  @Environment(\.nyxTheme) private var theme

  /// One bar and the gap after it, nyx-android's `BarPitch`.
  static let pitch: CGFloat = .ui(6)

  /// The bars of a waveform `width` wide.
  static func bars(width: CGFloat) -> Int {
    min(max(Int(width / pitch), 1), VoiceMeter.levelBars)
  }

  var body: some View {
    GeometryReader { proxy in
      let bars = Self.bars(width: proxy.size.width)
      let shown = Array(levels.suffix(bars))
      // Half a bar past the last one shown, so that rounding cannot fade it
      WaveformBars(
        levels: shown + Array(repeating: 0, count: bars - shown.count),
        progress: (Float(shown.count) + 0.5) / Float(bars), onBubble: theme.colors.content)
    }
    .frame(minWidth: Self.pitch * 6)
    .frame(height: NyxDimensions.attachmentWaveformHeight)
  }
}

#Preview("VoiceRecording") {
  let meter = VoiceMeter()
  for step in 0..<40 { meter.add(elapsedMs: 42_400, level: Float(step % 9) / 9) }
  return HStack(spacing: NyxDimensions.paddingLarge) {
    VoiceRecordingIndicator(meter: meter, slideProgress: 0.3)
    VoiceRecordButton(recording: true, onPress: {}, onRelease: {}, onCancel: {})
  }
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
