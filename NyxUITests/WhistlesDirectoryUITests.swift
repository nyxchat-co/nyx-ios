import XCTest

/// The organisation directory, read from the signed fixture the launch hook seeds
/// (`directory_fixture.json`, as nyx-android's directory tests read it): the list, an
/// organisation's detail with its verified badge, and the confirmation before an external link.
/// No test opens the link, which would leave the app for Safari and the network.
final class WhistlesDirectoryUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// The list shows both organisations, the badge on the verified one only; the verified one's
  /// detail says so, and its website asks before it leaves the app.
  @MainActor
  func testDirectoryOpensAVerifiedOrganisationAndConfirmsItsLink() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh(directory: true)
    nyx.onboard()
    nyx.openTab(UIText.tabWhistles)
    nyx.tap(nyx.button(UIText.browseOrganisations))

    // The list
    nyx.expect(text: UIText.directoryTitle)
    nyx.expect(nyx.element(identifier: TestTag.orgDirectoryList))
    let demoNews = nyx.expect(nyx.button(containing: UIText.demoNews))
    let zero = nyx.expect(nyx.button(containing: UIText.zeroOrg))
    XCTAssertTrue(demoNews.label.contains(UIText.verifiedBadge), demoNews.label)
    XCTAssertFalse(zero.label.contains(UIText.verifiedBadge), zero.label)
    XCTAssertTrue(zero.label.contains(UIText.notAcceptingWhistles), zero.label)

    // The detail
    nyx.tap(demoNews)
    nyx.expect(nyx.staticText(UIText.verified))
    XCTAssertTrue(nyx.expect(nyx.element(identifier: TestTag.orgDetailStartWhistle)).isEnabled)

    // The website, confirmed first, and left alone
    nyx.tap(nyx.button(UIText.visitWebsite))
    nyx.expect(text: UIText.externalLinkTitle)
    nyx.expect(text: UIText.demoNewsWebsite)
    nyx.expect(nyx.button(UIText.externalLinkOpen))
    nyx.tap(nyx.button(UIText.externalLinkStay))
    nyx.expectGone(nyx.element(containing: UIText.externalLinkTitle))
    nyx.expect(nyx.staticText(UIText.verified))
  }

  /// The search narrows the list to the matching name; the unverified, inactive organisation's
  /// detail says it is not verified, and no whistle can start there.
  @MainActor
  func testSearchFindsAnUnverifiedOrganisation() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh(directory: true)
    nyx.onboard()
    nyx.openTab(UIText.tabWhistles)
    // The "+" opens the sheet of the Chats tab, whose last row starts a whistle
    nyx.tap(nyx.element(identifier: TestTag.newWhistleFab))
    nyx.tap(nyx.button(containing: UIText.newWhistleRow))

    let search = nyx.element(identifier: TestTag.orgDirectorySearch)
    nyx.tap(search)
    search.typeText(UIText.zeroOrgSearch)
    nyx.expectGone(nyx.button(containing: UIText.demoNews))

    nyx.tap(nyx.button(containing: UIText.zeroOrg))
    nyx.expect(nyx.staticText(UIText.unverified))
    XCTAssertFalse(nyx.expect(nyx.element(identifier: TestTag.orgDetailStartWhistle)).isEnabled)
  }
}
