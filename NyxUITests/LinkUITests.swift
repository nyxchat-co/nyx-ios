import UIKit
import XCTest

/// A link in a message: the text a sender types with a web address in it shows the address as a
/// link, which the reader can tap, and a long press offers to copy it. The chat is the seeded one
/// (`UITestLaunch.seedChatArgument`), sent with no mediator, so the message stays on the device.
/// The address is a bare domain: only a spelled-out `https://` link builds a preview, which loads
/// the page, and a UI test never reaches the network.
final class LinkUITests: XCTestCase {
  private static let address = "example.org"

  override func setUp() {
    continueAfterFailure = false
  }

  /// Send a message with an address in it and find the address as a link a finger can hit.
  @MainActor
  func testAnAddressInASentMessageIsATappableLink() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh(seedChat: true)
    nyx.onboard()

    nyx.tap(nyx.button(containing: UIText.seededPeerName))
    nyx.expect(text: UIText.seededPeerMessage)
    let field = nyx.expect(nyx.field(placeholder: UIText.messagePlaceholder))
    field.tap()
    field.typeText("go to \(Self.address) today")
    nyx.tap(nyx.element(identifier: TestTag.sendMessageFab))

    // Sent: the field is empty, and the address is a link of the message, which is hit at its
    // own spot
    let link = nyx.expect(nyx.app.links[Self.address])
    XCTAssertTrue(link.isHittable, "the link can be touched")
    // The seeded peer's message has no address, so it has no link
    XCTAssertFalse(nyx.app.links[UIText.seededPeerMessage].exists)
  }

  /// A long press on a message with an address offers to copy it, and copying puts text on the
  /// pasteboard. The "Link copied" toast is not read: it is hidden from accessibility (the screen
  /// announces it instead) and lasts two seconds, so a query sees it only sometimes. The check
  /// reads only `changeCount` and `hasStrings`, which read no content and raise no paste prompt.
  @MainActor
  func testALongPressOnAMessageWithALinkOffersToCopyIt() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh(seedChat: true)
    nyx.onboard()

    nyx.tap(nyx.button(containing: UIText.seededPeerName))
    nyx.expect(text: UIText.seededPeerMessage)
    let field = nyx.expect(nyx.field(placeholder: UIText.messagePlaceholder))
    field.tap()
    field.typeText("go to \(Self.address) today")
    nyx.tap(nyx.element(identifier: TestTag.sendMessageFab))
    let link = nyx.expect(nyx.app.links[Self.address])
    UIPasteboard.general.items = []
    let before = UIPasteboard.general.changeCount

    link.press(forDuration: 1.0)
    nyx.tap(nyx.button(UIText.copyLink))

    let pasteboard = UIPasteboard.general
    let deadline = Date().addingTimeInterval(AppUnderTest.timeout)
    while pasteboard.changeCount == before || !pasteboard.hasStrings {
      if Date() > deadline { break }
      RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
    XCTAssertNotEqual(pasteboard.changeCount, before, "something was copied")
    XCTAssertTrue(pasteboard.hasStrings, "the copy is text")
  }
}
