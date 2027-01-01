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
/// its desktop draws it. The cue keeps its size: the waveform gives way to it, down to nothing, and
/// where the cue still does not fit beside the time (large text, a narrow phone in a long language)
/// it takes a line of its own.
///
/// It alone reads `meter`, so a sample redraws the strip and nothing around it.
struct VoiceRecordingIndicator: View {
  let meter: VoiceMeter
  var slideProgress: Float = 0
  var locked = false
  let onDiscard: () -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Between the parts of the strip, as nyx-android spaces them.
  private static let gap: CGFloat = .ui(10)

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
    if showsSlideCue {
      // The cue beside the time where it fits whole, else under it
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Self.gap) {
          line
          slideCue.fixedSize()
        }
        VStack(alignment: .trailing, spacing: 0) {
          line
          // At the largest sizes a long language needs two lines, and smaller letters to break
          // between its words
          slideCue.lineLimit(2).minimumScaleFactor(0.5).fixedSize(horizontal: false, vertical: true)
        }
      }
    } else {
      line
    }
  }

  /// The bin, the dot, the time and the waveform.
  private var line: some View {
    let scheme = theme.colorScheme

    return HStack(spacing: Self.gap) {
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
    }
  }

  /// At the end edge.
  private var slideCue: some View {
    let supporting = theme.colorScheme.onBackground.copy(alpha: AttachmentDefaults.supportingAlpha)
    return HStack(spacing: 0) {
      NyxIconView(icon: .chevronLeft, size: NyxDimensions.iconSizeSmall)
        .foregroundStyle(supporting)
      Text(L10n.string(.attachmentVoiceSlideToCancel))
        .nyxTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(supporting)
    }
    .opacity(Double(1 - min(max(slideProgress, 0), 1)))
  }
}

/// The recording's waveform: as many bars as fit, the newest of the recording; what is still to come
/// stands faded, so the bars fill as it goes.
struct VoiceLiveWaveform: View {
  let levels: [Int]

  @Environment(\.nyxTheme) private var theme

  /// One bar and the gap after it, nyx-android's `BarPitch`.
  static let pitch: CGFloat = .ui(6)

  /// The bars of a waveform `width` wide: none where not one fits.
  static func bars(width: CGFloat) -> Int {
    min(max(Int(width / pitch), 0), VoiceMeter.levelBars)
  }

  var body: some View {
    GeometryReader { proxy in
      let bars = Self.bars(width: proxy.size.width)
      let shown = Array(levels.suffix(bars))
      // Half a bar past the last one shown, so that rounding cannot fade it
      WaveformBars(
        levels: shown + Array(repeating: 0, count: bars - shown.count),
        progress: (Float(shown.count) + 0.5) / Float(max(bars, 1)), onBubble: theme.colors.content)
    }
    // No width of its own, so what stands beside it is placed first
    .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity)
    .frame(height: NyxDimensions.attachmentWaveformHeight)
  }
}

#Preview("VoiceRecording") {
  let meter = VoiceMeter()
  for step in 0..<40 { meter.add(elapsedMs: 42_400, level: Float(step % 9) / 9) }
  return HStack(spacing: NyxDimensions.paddingLarge) {
    VoiceRecordingIndicator(meter: meter, slideProgress: 0.3, onDiscard: {})
    VoiceRecordButton(recording: true, onPress: {}, onRelease: {}, onCancel: {})
  }
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
