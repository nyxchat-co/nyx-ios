import NyxDesignSystem
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// The composer's hold-to-record mic (`docs/protocols/attachments.md`, "On the device"): the hold
/// itself (press, let go, slide to cancel, a gesture the system takes away, a second finger);
/// VoiceOver gets a toggle in place of the hold, with "Cancel recording" while it records; a slide
/// counts towards cancelling only towards the leading edge, mirrored in a right-to-left layout; the
/// pending note's chip names its length and removes it. nyx-android's `VoiceRecordButtonTest`, case
/// for case but one.
///
/// Android dispatches `MotionEvent`s to the composition; here the touches go to the hold's state
/// machine (`VoiceHoldGesture`), which the button's drag gesture feeds, at the composer's cancel
/// distance. `should keep the mic out of the system's edge gestures` has no counterpart: iOS keeps
/// its back swipe on the leading edge, away from the mic (`docs/parity.md`).
@MainActor
@Suite
struct VoiceRecordButtonTests {
  private static let distance = NyxDimensions.composerVoiceCancelDistance
  private static let lockDistance = NyxDimensions.composerVoiceLockDistance
  private static let start: CGFloat = 200
  /// The distances before the UI scale, which the slide cases are worked out on.
  private static let androidDistance: CGFloat = 96
  private static let androidLockDistance: CGFloat = 80

  // MARK: The hold

  @Test("should press on touch and let go on lift")
  func pressAndLift() {
    var mic = Mic()

    mic.dispatch(mic.hold.down(x: Self.start, y: 0))
    #expect(mic.pressed == 1)
    #expect(mic.released == 0)

    mic.dispatch(mic.hold.up())

    #expect(mic.pressed == 1)
    #expect(mic.released == 1)
    #expect(mic.cancelled == 0)
    #expect(mic.slides.last == 0)
  }

  @Test(
    "should cancel instead of letting go once slid the whole way towards the start, and do nothing more on lift"
  )
  func slideCancels() {
    var mic = Mic()

    mic.dispatch(mic.hold.down(x: Self.start, y: 0))
    mic.dispatch(mic.move(to: Self.start - Self.distance / 2))
    #expect(abs((mic.slides.last ?? -1) - 0.5) < 0.01)
    mic.dispatch(mic.move(to: Self.start - Self.distance - 1))
    mic.dispatch(mic.hold.up())

    #expect(mic.pressed == 1)
    #expect(mic.cancelled == 1)
    #expect(mic.released == 0)
    #expect(mic.slides.last == 0)
  }

  @Test("should count a gesture the platform takes away as letting go")
  func takenAwayLetsGo() {
    var mic = Mic()
    mic.dispatch(mic.hold.down(x: Self.start, y: 0))
    mic.dispatch(mic.move(to: Self.start - Self.distance / 2))

    // The button's touch state going false is the system's cancel, and it lets go as a lift does
    mic.dispatch(mic.hold.up())

    #expect(mic.released == 1)
    #expect(mic.cancelled == 0)
    #expect(mic.slides.last == 0)
  }

  @Test("should ignore a second finger")
  func ignoresSecondFinger() {
    var mic = Mic()
    mic.dispatch(mic.hold.down(x: Self.start, y: 0))
    mic.dispatch(mic.hold.down(x: Self.start - 4, y: 0))

    // The first finger lifts, the second stays: that is letting go, and no new press
    mic.dispatch(mic.hold.up())
    mic.dispatch(mic.hold.up())

    #expect(mic.pressed == 1)
    #expect(mic.released == 1)
    #expect(mic.cancelled == 0)
  }

  // MARK: Screen readers

  @Test("should start a locked recording from a screen reader's click, with no state while idle")
  func screenReaderStartsLocked() {
    var calls: [String] = []
    let button = VoiceRecordButton(
      recording: false, onPress: { calls.append("press") }, onRelease: { calls.append("release") },
      onCancel: {}, onLock: { calls.append("lock") })

    #expect(button.label == "Record a voice message")
    #expect(button.accessibilityValue == nil)
    #expect(button.cancelActionLabel == nil)
    button.activate()
    #expect(calls == ["press", "lock"])
  }

  @Test(
    "should stop and keep from a screen reader's click on a held recording, and cancel through its action"
  )
  func screenReaderStops() {
    var pressed = 0
    var released = 0
    var cancelled = 0
    let button = VoiceRecordButton(
      recording: true, onPress: { pressed += 1 }, onRelease: { released += 1 },
      onCancel: { cancelled += 1 })

    #expect(button.accessibilityValue == "Recording")
    #expect(button.activationLabel == "Stop recording")
    button.activate()
    #expect(pressed == 0)
    #expect(released == 1)

    #expect(button.cancelActionLabel == "Cancel recording")
    button.onCancel()
    #expect(cancelled == 1)
  }

  @Test("should pulse the recording dot: up, full, down, dark")
  func dotPulse() {
    let alpha = VoiceRecordingIndicator.dotAlpha(at:)
    #expect(alpha(0) == 0)
    #expect(abs(alpha(0.1) - 0.5) < 0.001)
    #expect(alpha(0.4) == 1)
    #expect(abs(alpha(0.7) - 0.5) < 0.001)
    #expect(alpha(0.9) == 0)
  }

  // MARK: The slide

  @Test("should count a slide towards the start edge only, mirrored in a right-to-left layout")
  func slideTowardsStart() {
    // Left to right: leftwards is towards the start
    #expect(slideToCancelProgress(dx: -50, distance: 100, layoutDirection: .leftToRight) == 0.5)
    #expect(slideToCancelProgress(dx: -250, distance: 100, layoutDirection: .leftToRight) == 1)
    #expect(slideToCancelProgress(dx: 80, distance: 100, layoutDirection: .leftToRight) == 0)

    // Right to left: rightwards is towards the start
    #expect(slideToCancelProgress(dx: 50, distance: 100, layoutDirection: .rightToLeft) == 0.5)
    #expect(slideToCancelProgress(dx: -80, distance: 100, layoutDirection: .rightToLeft) == 0)

    // No distance to slide
    #expect(slideToCancelProgress(dx: -50, distance: 0, layoutDirection: .leftToRight) == 0)
  }

  @Test("should lock once slid up the whole way, and do nothing more on lift")
  func slideLocks() {
    var mic = Mic()

    mic.dispatch(mic.hold.down(x: Self.start, y: 300))
    mic.dispatch(mic.move(to: Self.start, y: 300 - Self.lockDistance / 2))
    #expect(abs((mic.lockSlides.last ?? -1) - 0.5) < 0.01)
    mic.dispatch(mic.move(to: Self.start, y: 300 - Self.lockDistance - 1))
    mic.dispatch(mic.hold.up())

    #expect(mic.locked == 1)
    #expect(mic.cancelled == 0)
    #expect(mic.released == 0)
    #expect(mic.lockSlides.last == 0)
  }

  @Test(
    "should count the axis that went further as a share of its distance, a tie going to cancel",
    arguments: [
      // dx, dy, the slide
      (-10.0, -80.0, VoiceSlide(cancel: 0, lock: 1)),
      (-60.0, -10.0, VoiceSlide(cancel: 0.625, lock: 0)),
      (-40.0, -70.0, VoiceSlide(cancel: 0, lock: 0.875)),
      (0.0, 30.0, VoiceSlide(cancel: 0, lock: 0)),
      (40.0, -40.0, VoiceSlide(cancel: 0, lock: 0.5)),
      (0.0, -15.0, VoiceSlide(cancel: 0, lock: 0.1875)),
    ])
  func diagonalSlide(dx: Double, dy: Double, expected: VoiceSlide) {
    let slide = voiceSlideOf(
      dx: dx, dy: dy, cancelDistance: Self.androidDistance,
      lockDistance: Self.androidLockDistance, layoutDirection: .leftToRight)

    #expect(slide == expected)
  }

  @Test("should give a tie of the two axes to cancel")
  func tieGoesToCancel() {
    let slide = voiceSlideOf(
      dx: -48, dy: -40, cancelDistance: Self.androidDistance,
      lockDistance: Self.androidLockDistance, layoutDirection: .leftToRight)

    #expect(slide == VoiceSlide(cancel: 0.5, lock: 0))
  }

  @Test("should show the time so far as m colon ss and the cue to slide to cancel while recording")
  func recordingIndicator() {
    let meter = VoiceMeter()
    meter.add(elapsedMs: 42_400, level: 0)
    #expect(VoiceRecordingIndicator(meter: meter, onDiscard: {}).timeText == "0:42")
    #expect(L10n.string(.attachmentVoiceSlideToCancel) == "Slide to cancel")
  }

  @Test("should show the pending voice note's chip with its length, and remove it")
  func voiceNoteChip() {
    let model = SelectionStripModel(
      items: [], voiceNote: PendingVoiceNote(durationMs: 74_000), offersSendAsFile: true,
      openSourceUri: nil)

    #expect(model.chips.map(\.label) == ["Voice message 1:14"])
    #expect(model.chips[0].removeLabel == "Remove Voice message 1:14")
    // Its remove button removes the note, not a pick
    #expect(model.chips[0].item == nil)
  }

  /// What the mic reported, and the hold it reports from.
  @MainActor private struct Mic {
    var hold = VoiceHoldGesture()
    var pressed = 0
    var released = 0
    var cancelled = 0
    var locked = 0
    var slides: [Float] = []
    var lockSlides: [Float] = []

    mutating func move(to x: CGFloat, y: CGFloat = 0) -> [VoiceHoldGesture.Event] {
      hold.move(
        x: x, y: y, cancelDistance: VoiceRecordButtonTests.distance,
        lockDistance: VoiceRecordButtonTests.lockDistance, layoutDirection: .leftToRight)
    }

    mutating func dispatch(_ events: [VoiceHoldGesture.Event]) {
      for event in events {
        switch event {
        case .press: pressed += 1
        case .release: released += 1
        case .cancel: cancelled += 1
        case .lock: locked += 1
        case .slide(let progress): slides.append(progress)
        case .lockSlide(let progress): lockSlides.append(progress)
        }
      }
    }
  }
}

/// The microphone's reason under the composer (`docs/protocols/attachments.md`, "On the device"): a
/// refusal the system will ask about again keeps "Allow microphone", one it will not points at
/// Nyx's page in Settings, which the action opens; a grant shows nothing. nyx-android's
/// `MicrophoneRefusalTest`; `should open Nyx's details screen in the settings` checks Android's
/// `openAppDetailsSettings` intent, whose iOS counterpart is the composition root's
/// `MicrophonePermission` (`docs/parity.md`). The cases after it are iOS-only: the screen's half
/// that nyx-android keeps in `ChatScreen`, here `MicrophoneGate`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MicrophoneRefusalTests {
  @Test(
    "should ask again after a refusal Android asks about again, and open the settings after one it does not"
  )
  func refusalOf() {
    #expect(microphoneRefusalOf(granted: true, canAskAgain: false) == nil)
    #expect(microphoneRefusalOf(granted: true, canAskAgain: true) == nil)
    #expect(microphoneRefusalOf(granted: false, canAskAgain: true) == .askAgain)
    #expect(microphoneRefusalOf(granted: false, canAskAgain: false) == .openSettings)
  }

  @Test("a granted microphone starts the recording at once and clears a reason (iOS-only)")
  func grantedStarts() {
    let permission = FakeMicrophonePermission(isGranted: true)
    let gate = MicrophoneGate(permission: permission)
    var started = 0

    gate.onVoicePress { started += 1 }

    #expect(started == 1)
    #expect(permission.requests == 0)
    #expect(gate.refusal == nil)
  }

  @Test(
    "a missing grant is asked for, a grant starts nothing and a refusal points at Settings (iOS-only)"
  )
  func missingGrantAsks() async {
    let permission = FakeMicrophonePermission(isGranted: false, answer: false)
    let gate = MicrophoneGate(permission: permission)
    var started = 0

    gate.onVoicePress { started += 1 }
    // A second press while the system's dialog is up asks nothing more
    gate.onVoicePress { started += 1 }
    await gate.request?.value

    #expect(permission.requests == 1)
    #expect(started == 0)
    #expect(gate.refusal == .openSettings)

    // The reason's action opens Settings, and says so when it cannot
    #expect(gate.onAllowMicrophone())
    #expect(permission.settingsOpened == 1)
    permission.opensSettings = false
    #expect(!gate.onAllowMicrophone())

    // A grant made in Settings clears the reason when the chat comes back
    permission.isGranted = true
    gate.onScreenStarted()
    #expect(gate.refusal == nil)
  }

  @Test("a grant from the dialog shows no reason and starts nothing (iOS-only)")
  func grantFromDialog() async {
    let permission = FakeMicrophonePermission(isGranted: false, answer: true)
    let gate = MicrophoneGate(permission: permission)
    var started = 0

    gate.onVoicePress { started += 1 }
    await gate.request?.value

    #expect(gate.refusal == nil)
    #expect(started == 0)
  }

  @Test("without a permission port the mic goes straight to the recorder (iOS-only)")
  func noPort() {
    let gate = MicrophoneGate(permission: nil)
    var started = 0

    gate.onVoicePress { started += 1 }

    #expect(started == 1)
    #expect(gate.onAllowMicrophone())
  }
}
