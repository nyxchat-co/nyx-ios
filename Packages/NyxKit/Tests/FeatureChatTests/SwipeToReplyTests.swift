import NyxL10n
import NyxProtocol
import SwiftUI
import Testing

@testable import FeatureChat
@testable import NyxDesignSystem

/// The swipe to reply, its quote and its bar: nyx-android's `SwipeToReplyUiTest`, case for case
/// where a gesture can be driven touch by touch, and `QuoteBlock` and `ReplyBar`'s lines.
///
/// Android dispatches `MotionEvent`s to a composition; here the touches go to the drag's state
/// machine (`SwipeToReplyDrag`), which the row's gesture feeds, at Android's threshold, maximum
/// drag and slop (`SwipeToReplyDefaults`). The cases that read Compose's semantics tree have no
/// counterpart as such (`docs/parity.md`, "Swipe to reply"): the swipe on the running app, the
/// Reply action's label and the arrow's glyph are covered here and in `NyxUITests`.
@Suite
struct SwipeToReplyTests {
  /// Puts a finger down, moves it `dx` along the row in steps, and lifts it; the events it
  /// raised, in order.
  private static func drag(
    _ dx: CGFloat, layoutDirection: LayoutDirection = .leftToRight, steps: Int = 6,
    drag start: SwipeToReplyDrag = SwipeToReplyDrag()
  ) -> (drag: SwipeToReplyDrag, events: [SwipeToReplyDrag.Event]) {
    var drag = start
    var events: [SwipeToReplyDrag.Event] = []
    for step in 1...steps {
      events += drag.changed(
        translation: CGSize(width: dx * CGFloat(step) / CGFloat(steps), height: 0),
        layoutDirection: layoutDirection)
    }
    events += drag.ended()
    return (drag, events)
  }

  // MARK: The drag

  @Test(
    "should begin the pan only for a horizontal move past the slop towards the end",
    arguments: [
      (CGSize(width: 20, height: 2), LayoutDirection.leftToRight, true),
      (CGSize(width: 20, height: 40), .leftToRight, false),
      (CGSize(width: 20, height: 20), .leftToRight, false),
      (CGSize(width: 20, height: 19), .leftToRight, true),
      (CGSize(width: 7, height: 0), .leftToRight, false),
      (CGSize(width: -20, height: 2), .leftToRight, false),
      (CGSize(width: -20, height: 2), .rightToLeft, true),
      (CGSize(width: 20, height: 2), .rightToLeft, false),
    ])
  func shouldBegin(translation: CGSize, layoutDirection: LayoutDirection, begins: Bool) {
    #expect(
      SwipeToReplyDrag.shouldBegin(translation: translation, layoutDirection: layoutDirection)
        == begins)
  }

  @Test("should reply when dragged past the threshold towards the end in LTR")
  func repliesPastTheThreshold() {
    let result = Self.drag(90)

    #expect(result.events == [.armed, .reply])
  }

  @Test("should not reply when let go short of the threshold")
  func noReplyShortOfTheThreshold() {
    let result = Self.drag(30)

    #expect(result.events.isEmpty)
  }

  @Test("should not reply to a drag towards the start in LTR")
  func noReplyTowardsTheStart() {
    let result = Self.drag(-90)

    #expect(result.events.isEmpty)
    #expect(result.drag.offset == 0)
  }

  @Test("should mirror in RTL, replying to a leftward drag only")
  func mirrorsInRtl() {
    #expect(Self.drag(90, layoutDirection: .rightToLeft).events.isEmpty)
    #expect(Self.drag(-90, layoutDirection: .rightToLeft).events == [.armed, .reply])
  }

  @Test("should follow the finger along the reply direction, and stop at the maximum drag")
  func followsTheFinger() {
    var drag = SwipeToReplyDrag()

    _ = drag.changed(translation: CGSize(width: 10, height: 0), layoutDirection: .leftToRight)
    #expect(drag.offset == 0, "the move that crosses the slop is not applied")
    _ = drag.changed(translation: CGSize(width: 40, height: 0), layoutDirection: .leftToRight)
    #expect(drag.offset == 30)
    _ = drag.changed(translation: CGSize(width: 400, height: 0), layoutDirection: .leftToRight)
    #expect(drag.offset == SwipeToReplyDefaults.maxDrag)
  }

  @Test("should tick once as the drag passes the threshold, and again if it falls back and passes")
  func ticksOnPassingTheThreshold() {
    var drag = SwipeToReplyDrag()
    func move(_ x: CGFloat) -> [SwipeToReplyDrag.Event] {
      drag.changed(translation: CGSize(width: x, height: 0), layoutDirection: .leftToRight)
    }

    #expect(move(10).isEmpty)
    #expect(move(70) == [.armed])
    #expect(move(75).isEmpty, "still past it")
    #expect(move(20).isEmpty, "back under it")
    #expect(move(80) == [.armed])
    #expect(drag.ended() == [.reply])
  }

  @Test("should reply only when the finger lifts past the threshold, not when it has been past")
  func repliesOnTheLiftNotOnThePass() {
    var drag = SwipeToReplyDrag()
    func move(_ x: CGFloat) {
      _ = drag.changed(translation: CGSize(width: x, height: 0), layoutDirection: .leftToRight)
    }

    move(10)
    move(80)
    move(30)

    #expect(drag.ended().isEmpty)
  }

  @Test("should leave a drag that starts more up and down than across to the list's scroll")
  func leavesAVerticalDragToTheList() {
    var drag = SwipeToReplyDrag()

    let first = drag.changed(
      translation: CGSize(width: 2, height: 12), layoutDirection: .leftToRight)
    let later = drag.changed(
      translation: CGSize(width: 90, height: 14), layoutDirection: .leftToRight)

    #expect(first.isEmpty && later.isEmpty)
    #expect(!drag.isSwiping)
    #expect(drag.offset == 0)
    #expect(drag.ended().isEmpty)
  }

  @Test("should not swipe a touch a child claimed for its own drag, and reply to nothing")
  func claimedTouchIsNoSwipe() {
    var claimed = SwipeToReplyDrag()
    claimed.claim()

    let result = Self.drag(100, drag: claimed)

    #expect(result.events.isEmpty)
    #expect(!result.drag.isSwiping)
    #expect(result.drag.offset == 0)
  }

  @Test("should release a claim after the row stopped swiping, and take no new one")
  func releaseAfterTheSwipeIsOff() {
    var drag = SwipeToReplyDrag()
    let row = { (swipes: Bool) in
      RowDragClaim(swipes: swipes, claim: { drag.claim() }, release: { drag.release() })
    }

    // A press on a track claims the touch and starts the selection, which turns the swipe off
    // before the finger lifts
    row(true).claim()
    row(false).release()
    #expect(drag == SwipeToReplyDrag())

    row(false).claim()
    #expect(drag == SwipeToReplyDrag())
  }

  @Test("should swipe again once the child's touch is over, by its release or by the row's end")
  func claimEndsWithTheTouch() {
    // A tap on the child never reaches the row's drag, so only the child's release ends the claim
    var released = SwipeToReplyDrag()
    released.claim()
    released.release()
    #expect(Self.drag(90, drag: released).events == [.armed, .reply])

    // A claimed touch the row saw end leaves the next one free as well
    var claimed = SwipeToReplyDrag()
    claimed.claim()
    _ = claimed.changed(translation: CGSize(width: 40, height: 0), layoutDirection: .leftToRight)
    _ = claimed.ended()
    #expect(Self.drag(90, drag: claimed).events == [.armed, .reply])

    var cancelled = SwipeToReplyDrag()
    cancelled.claim()
    cancelled.cancelled()
    #expect(Self.drag(90, drag: cancelled).events == [.armed, .reply])
  }

  @Test("should take the claim of the next touch, made before the row's first move")
  func claimOfTheNextTouchHolds() {
    var drag = Self.drag(90).drag
    drag.rest()

    // The child claims at its touch down, while the row still holds the last touch's end
    drag.claim()

    #expect(Self.drag(90, drag: drag).events.isEmpty)
  }

  @Test("should reply to nothing when the system takes the touch away")
  func cancelledRepliesToNothing() {
    var drag = SwipeToReplyDrag()
    _ = drag.changed(translation: CGSize(width: 10, height: 0), layoutDirection: .leftToRight)
    _ = drag.changed(translation: CGSize(width: 90, height: 0), layoutDirection: .leftToRight)

    drag.cancelled()

    #expect(drag.ended().isEmpty)
  }

  @Test("should start the next touch afresh, whatever the last one did")
  func nextTouchStartsAfresh() {
    var last = Self.drag(90).drag
    last.rest()

    let next = Self.drag(90, drag: last)

    #expect(next.events == [.armed, .reply])
    var vertical = SwipeToReplyDrag()
    _ = vertical.changed(translation: CGSize(width: 1, height: 12), layoutDirection: .leftToRight)
    _ = vertical.ended()
    #expect(Self.drag(90, drag: vertical).events == [.armed, .reply])
  }

  @Test("should fade the arrow in over the first threshold of the drag, centred in the gap")
  func arrowFadesIn() {
    #expect(SwipeToReplyDrag.arrowOpacity(offset: 0) == 0)
    #expect(SwipeToReplyDrag.arrowOpacity(offset: SwipeToReplyDefaults.threshold / 2) == 0.5)
    #expect(SwipeToReplyDrag.arrowOpacity(offset: SwipeToReplyDefaults.maxDrag) == 1)
    #expect(SwipeToReplyDrag.arrowCentre(offset: 72) == 36)
  }

  @Test("should use Android's numbers: 72 maximum, 56 threshold, a 24 arrow")
  func androidsNumbers() {
    #expect(SwipeToReplyDefaults.maxDrag == 72)
    #expect(SwipeToReplyDefaults.threshold == 56)
    #expect(SwipeToReplyDefaults.arrowSize == .ui(24))
  }

  // MARK: The action

  @Test("should offer a Reply action that replies")
  func offersAReplyAction() {
    var replies = 0
    let configuration = SwipeToReplyConfiguration(enabled: true, onReply: { replies += 1 })

    #expect(configuration.replyLabel == "Reply")
    configuration.onReply()
    #expect(replies == 1)
  }

  @Test("the Reply label is the string catalog's chat_reply_action")
  func replyLabelIsLocalised() {
    let configuration = SwipeToReplyConfiguration(enabled: true, onReply: {})

    #expect(configuration.replyLabel == L10n.string(.chatReplyAction))
  }

  @Test("the arrow is the mirrored reply glyph")
  func arrowGlyph() {
    #expect(NyxIcon.arrowBackUp.isAutoMirrored)
  }

  // MARK: The quote and the bar

  @Test("a text quote says its text, with no kind word")
  func textQuoteLine() {
    #expect(QuotedContent.line(kind: .text, text: "lunch?") == "lunch?")
    #expect(QuotedContent.glyph(.text) == nil)
  }

  @Test("media says its kind alone, or its kind and caption")
  func mediaQuoteLine() {
    #expect(QuotedContent.line(kind: .image, text: nil) == "Photo")
    #expect(QuotedContent.line(kind: .voice, text: nil) == "Voice message")
    #expect(QuotedContent.line(kind: .file, text: "report") == "File: report")
    #expect(QuotedContent.glyph(.image) == .photo)
    #expect(QuotedContent.glyph(.voice) == .microphone)
    #expect(QuotedContent.glyph(.file) == .fileDescription)
  }

  @Test("a quote with nothing to show says its original is unavailable")
  func unavailableQuoteLine() {
    #expect(QuotedContent.line(kind: .text, text: nil) == "Original message unavailable")
  }

  @Test(
    "a quote's author is You for our own message, else the sender's name, the tail of an unnamed DID, or the unknown label"
  )
  func quoteAuthor() {
    var state = ChatUiState()
    state.conversation = ChatFixture.testConversation()
    let ours = QuoteUi(
      targetId: "a", senderId: "user_current", isOwn: true, kind: .text, text: "x",
      available: true)
    let alice = QuoteUi(
      targetId: "b", senderId: "user_alice", isOwn: false, kind: .text, text: "x",
      available: true)
    let stranger = QuoteUi(
      targetId: "c", senderId: "", isOwn: false, kind: .text, text: "x",
      available: true)

    #expect(quoteAuthorOf(ours, state: state) == "You")
    #expect(quoteAuthorOf(alice, state: state) == "Alice Johnson")
    #expect(quoteAuthorOf(stranger, state: state) == L10n.string(.chatUnknownUser))
    let unnamed = QuoteUi(
      targetId: "d", senderId: "did:peer:2.Stranger", isOwn: false, kind: .text, text: "x",
      available: true)
    #expect(quoteAuthorOf(unnamed, state: state) == "\u{2026}ranger")
    #expect(
      replyAuthorOf(ReplyTo(id: "a", senderId: "user_current", kind: .text), state: state)
        == "You")
    #expect(
      replyAuthorOf(ReplyTo(id: "b", senderId: "user_alice", kind: .text), state: state)
        == "Alice Johnson")
  }
}
