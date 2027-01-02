import SwiftUI
import Testing

@testable import FeatureChat

/// How a touch on a voice note's track is told apart (`SeekTrackGesture`): a tap seeks where it
/// lands, a drag follows the finger and seeks where it lifts, a press held past the long-press
/// time raises the export menu and nothing else, also when the finger then moves. nyx-android's
/// `SeekTrack` pointer loop has no test of its own; these are the iOS cases of its behaviour.
@Suite
struct SeekTrackGestureTests {
  private let width: CGFloat = 200

  @Test("a lift or a move past the long-press time is a long press, though the timer has not run")
  func heldPastTheTimeBeforeTheTimer() {
    let down = ContinuousClock.Instant.now
    let late = down.advanced(by: .milliseconds(510))

    var lifted = SeekTrackGesture()
    _ = lifted.down(x: 50, at: down)
    #expect(lifted.held(at: late, longPresses: true) == [.longPress])
    #expect(lifted.up(x: 50, width: width, rtl: false).isEmpty)

    // The bubble moved under the finger as the message was selected
    var shifted = SeekTrackGesture()
    _ = shifted.down(x: 50, at: down)
    #expect(shifted.held(at: late, longPresses: true) == [.longPress])
    #expect(shifted.move(x: 90, width: width, rtl: false).isEmpty)
    #expect(shifted.up(x: 90, width: width, rtl: false).isEmpty)
  }

  @Test("a drag begun in time still scrubs, and a note with no long press seeks however long")
  func notALongPress() {
    let down = ContinuousClock.Instant.now
    let late = down.advanced(by: .seconds(2))

    var dragged = SeekTrackGesture()
    _ = dragged.down(x: 50, at: down)
    _ = dragged.move(x: 100, width: width, rtl: false)
    #expect(dragged.held(at: late, longPresses: true).isEmpty)
    #expect(dragged.up(x: 100, width: width, rtl: false) == [.preview(nil), .seek(0.5)])

    var plain = SeekTrackGesture()
    _ = plain.down(x: 50, at: down)
    #expect(plain.held(at: late, longPresses: false).isEmpty)
    #expect(plain.up(x: 50, width: width, rtl: false) == [.seek(0.25)])

    var quick = SeekTrackGesture()
    _ = quick.down(x: 50, at: down)
    #expect(quick.held(at: down.advanced(by: .milliseconds(100)), longPresses: true).isEmpty)
    #expect(quick.up(x: 50, width: width, rtl: false) == [.seek(0.25)])
  }

  @Test("a tap seeks where it landed")
  func tap() {
    var gesture = SeekTrackGesture()

    #expect(gesture.down(x: 50).isEmpty)

    #expect(gesture.up(x: 52, width: width, rtl: false) == [.seek(0.25)])
    #expect(!gesture.isActive)
  }

  @Test("a tap seeks from the other end in a right-to-left layout")
  func tapRtl() {
    var gesture = SeekTrackGesture()
    _ = gesture.down(x: 50)

    #expect(gesture.up(x: 50, width: width, rtl: true) == [.seek(0.75)])
  }

  @Test("a drag past the slop follows the finger, and seeks where it lifts")
  func drag() {
    var gesture = SeekTrackGesture()
    _ = gesture.down(x: 50)

    // Within the slop it is still a press
    #expect(gesture.move(x: 54, width: width, rtl: false).isEmpty)
    // Past it, the drag starts from where the finger went down, then follows
    #expect(gesture.move(x: 100, width: width, rtl: false) == [.preview(0.25), .preview(0.5)])
    #expect(gesture.move(x: 150, width: width, rtl: false) == [.preview(0.75)])

    #expect(gesture.up(x: 150, width: width, rtl: false) == [.preview(nil), .seek(0.75)])
  }

  @Test("a press that goes up and down is the list's scroll: no preview and no seek on the lift")
  func verticalMoveIsAScroll() {
    var gesture = SeekTrackGesture()
    _ = gesture.down(x: 50)

    #expect(gesture.move(x: 52, dy: 30, width: width, rtl: false).isEmpty)
    // The track keeps out of it for the rest of the touch, however far the finger then goes along
    #expect(gesture.isActive)
    #expect(gesture.move(x: 150, dy: 32, width: width, rtl: false).isEmpty)
    #expect(gesture.longPressElapsed().isEmpty)

    #expect(gesture.up(x: 150, width: width, rtl: false).isEmpty)
    #expect(!gesture.isActive)
  }

  @Test("a scroll the system cancels seeks nowhere, and the next touch starts afresh")
  func cancelledScrollThenTap() {
    var gesture = SeekTrackGesture()
    _ = gesture.down(x: 50)
    _ = gesture.move(x: 50, dy: -40, width: width, rtl: false)

    #expect(gesture.cancel().isEmpty)
    #expect(!gesture.isActive)

    _ = gesture.down(x: 100)
    #expect(gesture.up(x: 100, width: width, rtl: false) == [.seek(0.5)])
  }

  @Test("a slant that goes more across than up and down is still a drag, and a slight wobble a tap")
  func slantAndWobble() {
    var slanted = SeekTrackGesture()
    _ = slanted.down(x: 50)
    #expect(
      slanted.move(x: 100, dy: 20, width: width, rtl: false) == [.preview(0.25), .preview(0.5)])

    var wobble = SeekTrackGesture()
    _ = wobble.down(x: 50)
    #expect(wobble.move(x: 52, dy: 6, width: width, rtl: false).isEmpty)
    #expect(wobble.up(x: 52, width: width, rtl: false) == [.seek(0.25)])
  }

  @Test("a drag that began stays a drag when the finger then wanders up and down")
  func dragSurvivesVerticalWander() {
    var gesture = SeekTrackGesture()
    _ = gesture.down(x: 50)
    _ = gesture.move(x: 100, width: width, rtl: false)

    #expect(gesture.move(x: 120, dy: 80, width: width, rtl: false) == [.preview(0.6)])
    #expect(gesture.up(x: 120, width: width, rtl: false) == [.preview(nil), .seek(0.6)])
  }

  @Test("a press held past the long-press time raises the menu and does nothing else")
  func longPress() {
    var gesture = SeekTrackGesture()
    _ = gesture.down(x: 50)

    #expect(gesture.longPressElapsed() == [.longPress])
    // The rest of the gesture is the menu's: no preview, no seek
    #expect(gesture.move(x: 150, width: width, rtl: false).isEmpty)
    #expect(gesture.up(x: 150, width: width, rtl: false).isEmpty)
  }

  @Test("the long-press time passing after a drag began, or a lift, does nothing")
  func longPressTooLate() {
    var dragging = SeekTrackGesture()
    _ = dragging.down(x: 50)
    _ = dragging.move(x: 100, width: width, rtl: false)
    #expect(dragging.longPressElapsed().isEmpty)

    var lifted = SeekTrackGesture()
    _ = lifted.down(x: 50)
    _ = lifted.up(x: 50, width: width, rtl: false)
    #expect(lifted.longPressElapsed().isEmpty)
  }

  @Test("a gesture the system takes away stops the drag and seeks nowhere")
  func cancelled() {
    var dragging = SeekTrackGesture()
    _ = dragging.down(x: 50)
    _ = dragging.move(x: 100, width: width, rtl: false)

    #expect(dragging.cancel() == [.preview(nil)])
    #expect(!dragging.isActive)

    var pressing = SeekTrackGesture()
    _ = pressing.down(x: 50)
    #expect(pressing.cancel().isEmpty)
    #expect(pressing.up(x: 50, width: width, rtl: false).isEmpty)
  }

  @Test("a second finger down while one holds the track is ignored")
  func secondFinger() {
    var gesture = SeekTrackGesture()
    _ = gesture.down(x: 50)

    #expect(gesture.down(x: 150).isEmpty)
    #expect(gesture.up(x: 50, width: width, rtl: false) == [.seek(0.25)])
  }

  @Test("the screen reader's steps stay inside the note")
  func adjustmentClamps() {
    #expect(SeekTrackAdjustment.target(from: 0.95, .increment) == 1)
    #expect(SeekTrackAdjustment.target(from: 0.05, .decrement) == 0)
  }
}
