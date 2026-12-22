import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The composer's hold-to-record mic (`docs/protocols/attachments.md`, "On the device"), where the
/// Send button stands while the draft is empty, and drawn as it is: the same round glass button and
/// glyph inset.
///
/// - **Touch.** Pressing calls `onPress`, which starts the recording; letting go calls `onRelease`,
///   which keeps the note. Sliding the finger towards the start edge (left, or right in a
///   right-to-left layout) reports how far it went through `onSlide`, from 0 to 1, and at
///   `NyxDimensions.composerVoiceCancelDistance` calls `onCancel` instead; lifting the finger after
///   that does nothing more. Sliding up by `NyxDimensions.composerVoiceLockDistance` calls `onLock`
///   to the same end: the recording goes on and the caller shows its own controls. Of a diagonal
///   slide the larger axis, as a share of its distance, counts, and a tie goes to cancel; a lock
///   pill above the mic (`VoiceLockPill`, drawn by the composer) closes its gap as the finger comes up to it. A gesture the system takes away (an alert, the app leaving the
///   foreground, the control leaving the screen) counts as letting go. A short tap is a press and a
///   release like any other; the caller decides it was too short. A second finger is ignored
///   (`VoiceHoldGesture`).
/// - **VoiceOver** cannot hold, so its activation starts a locked recording at once (the composer
///   then shows Cancel and Send); should a recording run held, activation stops and keeps it.
///   "Cancel recording" is a custom action and "Recording" the value while it records.
/// - **Haptics.** A light tap when the recording starts, a medium one when it locks, a warning
///   when the slide cancels it; none while the finger tracks.
///
/// While `recording` the button grows by `AttachmentDefaults.voiceRecordingScale`, so the finger's
/// surroundings show it is held.
struct VoiceRecordButton: View {
  let recording: Bool
  let onPress: () -> Void
  let onRelease: () -> Void
  let onCancel: () -> Void
  var onSlide: (Float) -> Void = { _ in }
  /// Called once the slide has gone the whole way, at the haptic; `onLock` follows after the lock
  /// pill has shown its closed padlock and faded (`VoiceLockPill.lockDelay`).
  var onLockReached: () -> Void = {}
  var onLock: () -> Void = {}
  /// How far the held mic has been slid up towards locking, 0 to 1, for the composer's lock pill.
  var onLockSlide: (Float) -> Void = { _ in }

  @State private var hold = VoiceHoldGesture()
  /// Whether a finger is on the control; reset by the system when it takes the gesture away.
  @GestureState private var isTouching = false
  /// A lock slide is done and its `onLock` is waiting for the pill to fade.
  @State private var lockPending = false
  @Environment(\.layoutDirection) private var layoutDirection

  /// The control's spoken label: "Record a voice message".
  var label: String { L10n.string(.contentDescVoiceRecord) }

  /// The control's value while it records, Android's `stateDescription`: "Recording"; none while
  /// idle.
  var accessibilityValue: String? {
    recording ? L10n.string(.attachmentVoiceRecording) : nil
  }

  /// What VoiceOver's activation does: "Stop recording" while it records, the control's own label
  /// otherwise.
  var activationLabel: String {
    recording ? L10n.string(.attachmentVoiceRecordStop) : label
  }

  /// The custom action while it records: "Cancel recording"; none while idle.
  var cancelActionLabel: String? {
    recording ? L10n.string(.attachmentVoiceRecordCancel) : nil
  }

  /// VoiceOver's activation: starts a locked recording, or stops and keeps one that runs held.
  func activate() {
    if recording {
      onRelease()
    } else {
      onPress()
      onLock()
    }
  }

  var body: some View {
    let gesture = DragGesture(minimumDistance: 0, coordinateSpace: .local)
      .updating($isTouching) { _, touching, _ in touching = true }
      .onChanged { value in
        if !hold.isHeld {
          dispatch(hold.down(x: value.startLocation.x, y: value.startLocation.y))
        }
        dispatch(
          hold.move(
            x: value.location.x, y: value.location.y,
            cancelDistance: NyxDimensions.composerVoiceCancelDistance,
            lockDistance: NyxDimensions.composerVoiceLockDistance,
            layoutDirection: layoutDirection))
      }
      .onEnded { _ in dispatch(hold.up()) }

    ZStack {
      GlassButton(
        "", size: .small, icon: .microphone,
        isRound: true, action: {}
      )
      // The hold is the control: the glass button underneath never sees it as a tap
      .allowsHitTesting(false)
      .contentShape(Circle())
      .scaleEffect(recording ? AttachmentDefaults.voiceRecordingScale : 1)
      .animation(.default, value: recording)
      .gesture(gesture)
      .onChange(of: isTouching) { _, touching in
        // The system took the gesture away: that is letting go
        if !touching { dispatch(hold.up()) }
      }
      .onDisappear { dispatch(hold.up()) }
      .task(id: lockPending) {
        guard lockPending else { return }
        try? await Task.sleep(for: VoiceLockPill.lockDelay)
        guard !Task.isCancelled else { return }
        lockPending = false
        onLock()
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label)
      .accessibilityAddTraits(.isButton)
      .accessibilityValue(accessibilityValue ?? "")
      .accessibilityHint(recording ? activationLabel : "")
      .accessibilityAction { activate() }
      .accessibilityActions {
        if let cancelActionLabel {
          Button(cancelActionLabel, action: onCancel)
        }
      }
    }
  }

  private func dispatch(_ events: [VoiceHoldGesture.Event]) {
    for event in events {
      switch event {
      case .press:
        VoiceHaptics.recordingStarted()
        onPress()
      case .release: onRelease()
      case .cancel:
        VoiceHaptics.recordingCancelled()
        onCancel()
      case .lock:
        VoiceHaptics.recordingLocked()
        onLockReached()
        lockPending = true
      case .slide(let progress): onSlide(progress)
      case .lockSlide(let progress): onLockSlide(progress)
      }
    }
  }
}

/// The hold of the mic, one finger from its press to its lift: what each touch reports. The
/// pointer loop of nyx-android's `VoiceRecordButton`, apart from the view so it can be driven
/// touch by touch.
struct VoiceHoldGesture: Equatable {
  /// What the control reports.
  enum Event: Equatable {
    case press
    case release
    case cancel
    case lock
    case slide(Float)
    case lockSlide(Float)
  }

  /// Whether a finger holds the control.
  private(set) var isHeld = false
  /// The hold was slid the whole way and cancelled or locked: its lift says nothing more.
  private var ended = false
  private var startX: CGFloat = 0
  private var startY: CGFloat = 0

  /// A finger pressed at `x`, `y`: the press, unless one already holds the control.
  mutating func down(x: CGFloat, y: CGFloat) -> [Event] {
    guard !isHeld else { return [] }
    isHeld = true
    ended = false
    startX = x
    startY = y
    return [.press]
  }

  /// The holding finger moved to `x`, `y`: how far it has slid towards the start edge or up, and
  /// the cancel or the lock once it went `cancelDistance` or `lockDistance`.
  mutating func move(
    x: CGFloat, y: CGFloat, cancelDistance: CGFloat, lockDistance: CGFloat,
    layoutDirection: LayoutDirection
  ) -> [Event] {
    guard isHeld, !ended else { return [] }
    let slide = voiceSlideOf(
      dx: x - startX, dy: y - startY, cancelDistance: cancelDistance, lockDistance: lockDistance,
      layoutDirection: layoutDirection)
    if slide.cancel >= 1 {
      ended = true
      return [.slide(slide.cancel), .slide(0), .cancel]
    }
    if slide.lock >= 1 {
      ended = true
      return [.slide(0), .lockSlide(0), .lock]
    }
    return [.slide(slide.cancel), .lockSlide(slide.lock)]
  }

  /// The holding finger lifted, or the system took the gesture away: the release, unless the hold
  /// was cancelled or locked; nothing when no finger held it.
  mutating func up() -> [Event] {
    guard isHeld else { return [] }
    isHeld = false
    defer { ended = false }
    return ended ? [] : [.slide(0), .lockSlide(0), .release]
  }
}

/// How far a finger that moved `dx` points from where it pressed has slid towards the start edge,
/// from 0 to 1, where 1 is `distance`: leftwards in a left-to-right layout, rightwards in a
/// right-to-left one. A move towards the end edge counts as none. nyx-android's
/// `slideToCancelProgress`.
func slideToCancelProgress(dx: CGFloat, distance: CGFloat, layoutDirection: LayoutDirection)
  -> Float
{
  let towardsStart = layoutDirection == .leftToRight ? -dx : dx
  return unitFraction(Float(towardsStart), over: Float(distance))
}

/// How far a slide has gone towards cancelling, `cancel`, or towards locking, `lock`, each from 0 to
/// 1; one of them is always 0.
struct VoiceSlide: Equatable {
  let cancel: Float
  let lock: Float
}

/// The slide of a finger that moved `dx` and `dy` points, where the axis that has gone further as
/// a share of its distance counts alone.
func voiceSlideOf(
  dx: CGFloat, dy: CGFloat, cancelDistance: CGFloat, lockDistance: CGFloat,
  layoutDirection: LayoutDirection
) -> VoiceSlide {
  let cancel = slideToCancelProgress(
    dx: dx, distance: cancelDistance, layoutDirection: layoutDirection)
  let lock = unitFraction(
    Float(max(-dy, 0)), over: Float(lockDistance))
  return lock > cancel ? VoiceSlide(cancel: 0, lock: lock) : VoiceSlide(cancel: cancel, lock: 0)
}

/// What the composer pill shows in place of the field while a voice note is recorded
/// (`docs/protocols/attachments.md`, "On the device"): a pulsing red dot in the theme's error
/// colour, the time so far as m:ss, and, while the mic is held, the cue to slide towards the start
/// edge to cancel. The cue fades as the finger slides (`slideProgress`, 0 to 1), so the cancel can
/// be seen coming. Once `locked` the cue is gone. The caller supplies the pill and the controls
/// around it.
struct VoiceRecordingIndicator: View {
  let elapsedMs: Int64
  var slideProgress: Float = 0
  var locked = false

  @Environment(\.nyxTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// The time so far, as m:ss.
  var timeText: String { formatPlaybackTime(elapsedMs) }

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
    let scheme = theme.colorScheme
    let supporting = scheme.onBackground.copy(alpha: AttachmentDefaults.supportingAlpha)

    HStack(spacing: NyxDimensions.spacingSmall) {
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
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(scheme.onBackground)
        .lineLimit(1)
        .fixedSize()
      if !locked {
        // At the end edge, and cut rather than pushing the time out when large text needs the room
        HStack(spacing: 0) {
          NyxIconView(icon: .chevronLeft, size: NyxDimensions.iconSizeSmall)
            .foregroundStyle(supporting)
          Text(L10n.string(.attachmentVoiceSlideToCancel))
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(supporting)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .opacity(Double(1 - min(max(slideProgress, 0), 1)))
        .frame(maxWidth: .infinity, alignment: .trailing)
      } else {
        Spacer(minLength: 0)
      }
    }
    .accessibilityValue(locked ? L10n.string(.attachmentVoiceLocked) : "")
  }
}

#Preview("VoiceRecordButton") {
  HStack(spacing: NyxDimensions.paddingLarge) {
    VoiceRecordingIndicator(elapsedMs: 42_400, slideProgress: 0.3)
    VoiceRecordButton(recording: true, onPress: {}, onRelease: {}, onCancel: {})
  }
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
