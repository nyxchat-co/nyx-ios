import XCTest

/// Swiping a message to reply: the swipe puts the quote in a bar above the composer, sending
/// stores the reply with the quote at the top of its bubble. The conversation and the peer's
/// message are seeded once the PIN has opened the session (`UITestLaunch.seedChatArgument`); the
/// reply is sent with no mediator, so it stays on the device, where the quote still shows.
final class ReplyUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// Swipe the peer's message, see the reply bar with its quote, send, see the quote in the sent
  /// message, and see the bar gone.
  @MainActor
  func testSwipingAMessageRepliesToItWithAQuote() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh(seedChat: true)
    nyx.onboard()

    // The seeded chat, found by the peer's name, and its message
    nyx.tap(nyx.button(containing: UIText.seededPeerName))
    let message = nyx.expect(text: UIText.seededPeerMessage)
    let before = nyx.count(containing: UIText.seededPeerMessage)

    // The swipe, towards the end of the line, past the threshold
    nyx.dragAcrossRow(of: message)

    // The bar: the quote of the message, and the control that drops it. The message is not a
    // button; only a quote of a stored original is
    nyx.expect(nyx.button(UIText.cancelReply))
    XCTAssertGreaterThan(nyx.count(containing: UIText.seededPeerMessage), before, "the bar's quote")
    XCTAssertFalse(nyx.button(containing: UIText.seededPeerMessage).exists)

    // The reply, sent
    let field = nyx.expect(nyx.field(placeholder: UIText.messagePlaceholder))
    field.tap()
    field.typeText("Noon is good")
    nyx.tap(nyx.element(identifier: TestTag.sendMessageFab))

    // The bar is gone, and the sent message carries a quote of the original, which jumps to it
    nyx.expect(text: "Noon is good")
    nyx.expectGone(nyx.button(UIText.cancelReply))
    let quote = nyx.expect(nyx.button(containing: UIText.seededPeerMessage))

    // A tap on the quote jumps to the original, and each tap does: the second still finds the
    // quote in place and the chat answers it
    nyx.tap(quote)
    nyx.pause(0.5)
    nyx.tap(quote)
    nyx.expect(text: UIText.seededPeerMessage)
  }

  /// The swipe starts from the empty side of a short own message, away from its bubble.
  @MainActor
  func testSwipingFromTheEmptySideOfAnOwnMessageRepliesToIt() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh(seedChat: true)
    nyx.onboard()

    nyx.tap(nyx.button(containing: UIText.seededPeerName))
    nyx.expect(text: UIText.seededPeerMessage)
    let field = nyx.expect(nyx.field(placeholder: UIText.messagePlaceholder))
    field.tap()
    field.typeText("Sounds fine")
    nyx.tap(nyx.element(identifier: TestTag.sendMessageFab))
    let own = nyx.expect(text: "Sounds fine")
    nyx.expectGone(nyx.button(UIText.cancelReply))

    // From 20% of the width, a short bubble at the trailing edge is not under the finger
    nyx.dragAcrossRow(of: own)

    nyx.expect(nyx.button(UIText.cancelReply))
  }

  /// The bar's X drops the reply without sending anything.
  @MainActor
  func testTheCancelButtonDropsTheReply() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh(seedChat: true)
    nyx.onboard()

    nyx.tap(nyx.button(containing: UIText.seededPeerName))
    let message = nyx.expect(text: UIText.seededPeerMessage)
    let before = nyx.count(containing: UIText.seededPeerMessage)
    nyx.dragAcrossRow(of: message)
    nyx.tap(nyx.button(UIText.cancelReply))

    nyx.expectGone(nyx.button(UIText.cancelReply))
    XCTAssertEqual(nyx.count(containing: UIText.seededPeerMessage), before)
  }
}
