import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI

/// Where a voice note stands for the line of time and the track under it, without the views: the
/// bubble's and the composer's player read it the same way (nyx-android's `VoiceTile` and
/// `VoiceNotePlayer` compute the same values). The time is media time, whatever the speed.
struct VoiceReadout: Equatable {
  /// How long the note is: the player's value once it is open, the descriptor's until then.
  let durationMs: Int64
  /// How far along the track, 0 to 1: where a finger holds it, or the player's position.
  let fraction: Float
  /// The position the time shows.
  let positionMs: Int64
  /// Whether sound is coming out right now.
  let isPlaying: Bool
  /// Whether the time reads "elapsed / total": the note is open, or a finger holds the track.
  let showsPosition: Bool

  /// - Parameters:
  ///   - playback: where the note stands while it is open; nil when it is not.
  ///   - noteDurationMs: the length the descriptor gives it.
  ///   - dragFraction: where a finger holds the track, until it lifts.
  init(playback: PlaybackUi?, noteDurationMs: Int64, dragFraction: Float?) {
    let durationMs = playback.flatMap { $0.durationMs > 0 ? $0.durationMs : nil } ?? noteDurationMs
    self.durationMs = durationMs
    fraction = unitFraction(dragFraction ?? playback?.progress ?? 0)
    positionMs =
      dragFraction.map { Int64(Double(unitFraction($0)) * Double(durationMs)) } ?? playback?
      .positionMs ?? 0
    isPlaying = playback?.isPlaying == true
    showsPosition = playback != nil || dragFraction != nil
  }

  /// "0:03 / 0:07" while the note is open or held by a finger, its length alone otherwise.
  var timeText: String {
    showsPosition
      ? L10n.string(
        .attachmentPlaybackTime, formatPlaybackTime(positionMs), formatPlaybackTime(durationMs))
      : formatPlaybackTime(durationMs)
  }

  /// What a screen reader says about the track's value: the time, and nothing while the note
  /// plays, so it is not announced again with every tick.
  var stateText: String? { isPlaying ? nil : timeText }
}

/// The speed chip of the voice note that is open: nyx-android's `SpeedChip`, as text. The label is
/// the speed with at most one fraction digit and "×"; the description is what a screen reader
/// says, "Playback speed 1.5x".
struct SpeedChipModel: Equatable {
  let label: String
  let description: String

  init(speed: Float, locale: Locale) {
    let number = speed.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
    label = L10n.string(.attachmentPlaybackSpeedChip, number)
    description = L10n.string(.attachmentContentDescPlaybackSpeed, number)
  }
}

/// What a voice note's bubble shows and offers beyond its tile (`AttachmentTileModel`): the time,
/// the track and the speed chip, decided from the item and where its note stands.
struct VoiceTileModel: Equatable {
  let readout: VoiceReadout
  /// Whether the track takes a tap or a drag: the note can play, nothing is moving, and either it
  /// is open or its length is known.
  let seekEnabled: Bool
  /// The chip at the end of the row, once the note is open; nil before.
  let speedChip: SpeedChipModel?

  static func of(
    _ item: AttachmentUi, playback: PlaybackUi?, dragFraction: Float?, locale: Locale
  ) -> VoiceTileModel {
    let readout = VoiceReadout(
      playback: playback, noteDurationMs: item.durationMs ?? 0, dragFraction: dragFraction)
    return VoiceTileModel(
      readout: readout,
      seekEnabled: item.actions.contains(.play) && item.progress == nil
        && (playback != nil || readout.durationMs > 0),
      speedChip: playback.map { SpeedChipModel(speed: $0.speed, locale: locale) })
  }
}

/// What the composer's pending voice note shows as a player: the same pieces as the bubble's, with
/// a track that seeks whenever the note has a length.
struct PendingVoiceNotePlayerModel: Equatable {
  let readout: VoiceReadout
  let seekEnabled: Bool
  let speedChip: SpeedChipModel?
  /// The remove button's spoken label: "Remove Voice message 0:07".
  let removeLabel: String
  /// The play control's spoken label: Pause while it plays, Play otherwise.
  let playLabel: String

  init(note: PendingVoiceNote, playback: PlaybackUi?, dragFraction: Float?, locale: Locale) {
    readout = VoiceReadout(
      playback: playback, noteDurationMs: note.durationMs, dragFraction: dragFraction)
    seekEnabled = readout.durationMs > 0
    speedChip = playback.map { SpeedChipModel(speed: $0.speed, locale: locale) }
    removeLabel = L10n.string(
      .contentDescAttachmentRemove,
      L10n.string(.attachmentStripVoice, formatPlaybackTime(note.durationMs)))
    playLabel = L10n.string(readout.isPlaying ? .attachmentActionPause : .attachmentActionPlay)
  }

  /// The player's width in a strip `container` wide, with the strip's padding either side. A guard:
  /// 0 for a width that is not finite.
  static func playerWidth(in container: CGFloat) -> CGFloat {
    guard container.isFinite else { return 0 }
    return max(container - NyxDimensions.paddingSmall * 2, 0)
  }
}

/// How a touch on a voice note's track is told apart, one finger from its press to its lift:
/// nyx-android's `SeekTrack` pointer loop, apart from the view so it can be driven touch by touch.
/// A tap seeks where it lands; a drag follows the finger and seeks where it lifts; a press held
/// past the long-press time, when the note has a long press, does that and nothing else, even if
/// the finger then moves. A press that goes more up and down than across before it
/// is a drag is the chat list's scroll: the track gives it up for good and seeks nowhere, as
/// Android's loop cancels once the list has consumed the move.
struct SeekTrackGesture: Equatable {
  /// What the track reports.
  enum Event: Equatable {
    /// Where a finger holds the track, or nil once it lifts without seeking.
    case preview(Float?)
    /// Where the note should go, 0 to 1.
    case seek(Float)
    case longPress
  }

  private enum Phase { case idle, pending, dragging, longPressed, scrolling }

  /// How far a finger may wander before the press is a drag, in points: Android's touch slop.
  static let slop: CGFloat = 8

  /// How long a press is held before it is a long press.
  static let longPressDelay: Duration = .milliseconds(500)

  private var phase = Phase.idle
  private var downAt = ContinuousClock.Instant.now
  private var startX: CGFloat = 0
  private var last: Float = 0

  /// Whether a finger holds the track.
  var isActive: Bool { phase != .idle }

  mutating func down(x: CGFloat, at time: ContinuousClock.Instant = .now) -> [Event] {
    guard phase == .idle else { return [] }
    phase = .pending
    downAt = time
    startX = x
    return []
  }

  /// The finger moved to `x` on a track `width` wide, `dy` up or down from where it went down.
  mutating func move(x: CGFloat, dy: CGFloat = 0, width: CGFloat, rtl: Bool) -> [Event] {
    switch phase {
    case .pending:
      if abs(dy) > Self.slop && abs(dy) > abs(x - startX) {
        phase = .scrolling
        return []
      }
      guard abs(x - startX) > Self.slop else { return [] }
      phase = .dragging
      last = seekFraction(x: x, width: width, rtl: rtl)
      return [.preview(seekFraction(x: startX, width: width, rtl: rtl)), .preview(last)]
    case .dragging:
      last = seekFraction(x: x, width: width, rtl: rtl)
      return [.preview(last)]
    case .idle, .longPressed, .scrolling:
      return []
    }
  }

  /// The long-press time passed with the finger still down and not moved.
  mutating func longPressElapsed() -> [Event] {
    guard phase == .pending else { return [] }
    phase = .longPressed
    return [.longPress]
  }

  /// Asked before a move and a lift, where the note has a long press: once its time has passed, the
  /// press is a long press even if the timer has not run yet. The row's own press may have selected
  /// the message by then, which moves the bubble under a finger that did not move.
  mutating func held(at time: ContinuousClock.Instant = .now, longPresses: Bool) -> [Event] {
    guard longPresses, downAt.duration(to: time) >= Self.longPressDelay else { return [] }
    return longPressElapsed()
  }

  /// The finger lifted at `x`.
  mutating func up(x: CGFloat, width: CGFloat, rtl: Bool) -> [Event] {
    defer { phase = .idle }
    switch phase {
    case .pending: return [.seek(seekFraction(x: startX, width: width, rtl: rtl))]
    case .dragging: return [.preview(nil), .seek(last)]
    case .idle, .longPressed, .scrolling: return []
    }
  }

  /// The system took the gesture away: a drag stops following the finger and seeks nowhere.
  mutating func cancel() -> [Event] {
    defer { phase = .idle }
    return phase == .dragging ? [.preview(nil)] : []
  }
}

/// A position along a track `width` wide as a fraction of the note, 0 to 1; mirrored in a
/// right-to-left layout, where the track runs right to left with the time, and 0 for no width.
func seekFraction(x: CGFloat, width: CGFloat, rtl: Bool) -> Float {
  let along = unitFraction(Float(x), over: Float(width))
  return rtl ? 1 - along : along
}

/// What a screen reader's increment and decrement do to the track: it moves a tenth of the note.
/// Android's slider sets any value; VoiceOver's adjustable control steps.
enum SeekTrackAdjustment {
  static let step: Float = 0.1

  /// Where the track goes from `fraction`, or nil for a direction this build has no step for.
  static func target(
    from fraction: Float, _ direction: AccessibilityAdjustmentDirection
  ) -> Float? {
    switch direction {
    case .increment: unitFraction(fraction + step)
    case .decrement: unitFraction(fraction - step)
    @unknown default: nil
    }
  }
}

/// The track of a voice note, seekable: a tap jumps there, a drag follows the finger (`onPreview`
/// reports where it is, nil once it lifts) and `onSeek` gets the place it lifted at. In a
/// right-to-left layout the track runs right to left with the time. A screen reader gets it as an
/// adjustable control.
///
/// `stateText` is what a screen reader says about the value, the time; nil while the note plays.
/// `onLongPress` is the tile's long press, when it has one: the track takes it from the column
/// around it, so it hands it on.
///
/// The track keeps its horizontal drag from the row's swipe to reply: it claims the touch
/// (`EnvironmentValues.rowDragClaim`) from its first move to its lift.
struct SeekTrack<Content: View>: View {
  let fraction: Float
  let enabled: Bool
  let description: String
  let stateText: String?
  let onPreview: (Float?) -> Void
  let onSeek: (Float) -> Void
  let onLongPress: (() -> Void)?
  @ViewBuilder let content: () -> Content

  @State private var touch = SeekTrackGesture()
  @State private var width: CGFloat = 0
  @State private var longPressTimer: Task<Void, Never>?
  /// Whether a finger is on the track; reset by the system when it takes the gesture away.
  @GestureState private var isTouching = false
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.rowDragClaim) private var rowDragClaim

  var body: some View {
    if enabled {
      let rtl = layoutDirection == .rightToLeft
      content()
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { width = $0 })
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
              if !touch.isActive {
                rowDragClaim.claim()
                dispatch(touch.down(x: value.startLocation.x))
                startLongPressTimer()
              }
              dispatch(touch.held(longPresses: onLongPress != nil))
              dispatch(
                touch.move(
                  x: value.location.x, dy: value.translation.height, width: width, rtl: rtl))
            }
            .onEnded { value in
              longPressTimer?.cancel()
              dispatch(touch.held(longPresses: onLongPress != nil))
              dispatch(touch.up(x: value.location.x, width: width, rtl: rtl))
              rowDragClaim.release()
            }
        )
        .onChange(of: isTouching) { _, touching in
          if !touching {
            longPressTimer?.cancel()
            dispatch(touch.cancel())
            rowDragClaim.release()
          }
        }
        .onDisappear {
          longPressTimer?.cancel()
          rowDragClaim.release()
        }
        // The track is one control: the bars or the plain bar under it are not read apart from it.
        // A slider carries a real number, which a text-only adjustable element does not.
        .accessibilityRepresentation {
          Slider(
            value: Binding(
              get: { unitFraction(fraction) },
              set: { new in
                let direction: AccessibilityAdjustmentDirection =
                  new < fraction ? .decrement : .increment
                if let target = SeekTrackAdjustment.target(from: fraction, direction) {
                  onSeek(target)
                }
              }),
            in: 0...1, step: SeekTrackAdjustment.step
          ) { Text(description) }
          .accessibilityValue(
            stateText.map { Text($0) }
              ?? Text(
                Double(unitFraction(fraction)), format: .percent.precision(.fractionLength(0)))
          )
        }
    } else {
      content()
    }
  }

  private func startLongPressTimer() {
    longPressTimer?.cancel()
    guard onLongPress != nil else { return }
    longPressTimer = Task { @MainActor in
      try? await Task.sleep(for: SeekTrackGesture.longPressDelay)
      guard !Task.isCancelled else { return }
      dispatch(touch.longPressElapsed())
    }
  }

  private func dispatch(_ events: [SeekTrackGesture.Event]) {
    for event in events {
      switch event {
      case .preview(let fraction): onPreview(fraction)
      case .seek(let fraction): onSeek(fraction)
      case .longPress: onLongPress?()
      }
    }
  }
}

/// The speed of the voice note that is open, "1×" to "2×", a tap away from the next. The label is
/// the bubble's own text; the touch target is the platform minimum around it, so the chip stays
/// small.
struct SpeedChip: View {
  let model: SpeedChipModel
  let onBubble: NyxColor
  let onClick: () -> Void

  /// `MaterialTheme.typography.labelMedium`, which the app's `Type.kt` does not override.
  static let labelStyle = NyxTextStyle(
    fontFamily: .systemDefault, fontWeight: .medium, fontSize: .ui(12), lineHeight: .ui(16),
    letterSpacing: .ui(0.5))

  var body: some View {
    Button(action: onClick) {
      Text(model.label)
        .nyxTextStyle(Self.labelStyle)
        .foregroundStyle(onBubble)
        .padding(.horizontal, NyxDimensions.spacingSmall)
        .padding(.vertical, NyxDimensions.spacingXSmall)
        .overlay {
          Capsule().strokeBorder(
            onBubble.copy(alpha: AttachmentBubbleDefaults.borderAlpha).color,
            lineWidth: NyxDimensions.borderWidthThin)
        }
        .frame(minWidth: NyxDimensions.minTouchTarget, minHeight: NyxDimensions.minTouchTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle(shape: AnyShape(Capsule())))
    .accessibilityLabel(model.description)
  }
}

/// A tile's round glass control, a full touch target though the glyph is small: Download, Play
/// and Pause on a bubble, and the same Play and Pause on the composer's pending note.
struct TileControlButton: View {
  let glyph: NyxIcon
  let label: String
  let onBubble: NyxColor
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      NyxIconView(icon: glyph, size: NyxDimensions.iconSizeSmall)
        .foregroundStyle(onBubble)
        .frame(
          width: NyxDimensions.attachmentFileIconTile, height: NyxDimensions.attachmentFileIconTile
        )
        .background(onBubble.copy(alpha: AttachmentBubbleDefaults.controlAlpha), in: Circle())
        .overlay {
          Circle().strokeBorder(
            onBubble.copy(alpha: AttachmentBubbleDefaults.borderAlpha).color,
            lineWidth: NyxDimensions.borderWidthThin)
        }
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityLabel(label)
  }
}
