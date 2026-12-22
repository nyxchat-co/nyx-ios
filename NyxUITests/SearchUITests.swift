import XCTest

/// Searching a conversation: the menu's Search row replaces the header with a query field and the
/// composer with the position among the matches and the arrows between them. The conversation and
/// the peer's message are seeded once the PIN has opened the session
/// (`UITestLaunch.seedChatArgument`); our own message, sent with no mediator, stays on the device.
final class SearchUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// Open Search from the menu, type, see the position, step to the older match, clear the field,
  /// and close: the composer is back.
  @MainActor
  func testSearchingAConversationCountsAndStepsThroughTheMatches() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh(seedChat: true)
    nyx.onboard()

    // The seeded chat, and a message of ours that the query finds as well
    nyx.tap(nyx.button(containing: UIText.seededPeerName))
    nyx.expect(text: UIText.seededPeerMessage)
    let composer = nyx.expect(nyx.field(placeholder: UIText.messagePlaceholder))
    composer.tap()
    composer.typeText("Lunch is on me")
    nyx.tap(nyx.element(identifier: TestTag.sendMessageFab))
    nyx.expect(text: "Lunch is on me")

    // The menu's Search row opens the search in place of the header and the composer
    nyx.tap(nyx.button(UIText.moreOptions))
    nyx.tap(nyx.button(UIText.menuSearch))
    let field = nyx.expect(nyx.field(placeholder: UIText.searchPlaceholder))
    nyx.expectGone(nyx.field(placeholder: UIText.messagePlaceholder))
    nyx.expectGone(nyx.button(UIText.moreOptions))

    // The query ignores case, and finds the two messages, starting on the newest
    field.typeText("lunch")
    // The field does not capitalise the first letter, as Android's does not
    XCTAssertEqual(field.value as? String, "lunch")
    let position = "1\(UIText.searchPositionConnector)2"
    nyx.expect(text: position)

    // The older match is the second of two
    nyx.tap(nyx.button(UIText.searchPrevious))
    nyx.expect(text: "2\(UIText.searchPositionConnector)2")
    nyx.expectGone(nyx.element(containing: position))

    // A query nothing matches says so, and clearing the field takes the count away
    nyx.tap(nyx.button(UIText.searchClear))
    field.typeText("zzz")
    nyx.expect(text: UIText.searchNoResults)
    nyx.tap(nyx.button(UIText.searchClear))
    nyx.expectGone(nyx.element(containing: UIText.searchNoResults))

    // Leaving the search brings the header and the composer back
    nyx.tap(nyx.button(UIText.searchClose))
    nyx.expect(nyx.field(placeholder: UIText.messagePlaceholder))
    nyx.expect(nyx.button(UIText.moreOptions))
    nyx.expectGone(nyx.field(placeholder: UIText.searchPlaceholder))
  }
}
