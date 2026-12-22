import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureWhistles

/// The organisation directory and an organisation's detail read through their view trees, which
/// `WhistlesDirectoryUITests` read on the simulator from the signed fixture the launch hook seeds:
/// the list with its badge on the verified row only, the detail with its start button, the
/// confirmation before an external link, and the search that narrows the list. Each screen is
/// drawn from its real view model over the fakes of the view model tests; no test boots the app.
///
/// A row is one element for VoiceOver (`accessibilityElement(children: .combine)`), whose label
/// the UI test reads whole. The tree holds the parts it is made of, so these tests read the badge
/// and the "Not accepting whistles" line in the row. No test opens a link, which would leave the
/// app.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DirectoryScreenTests {
  private let fixture = OrgDirectoryFixture()

  private static let verified = WhistleFixtures.organization(
    id: "org_demo_news", name: "Demo News", verified: true, active: true)
  private static let unverified = WhistleFixtures.organization(
    id: "org_zero", name: "Zero Org", verified: false, active: false)

  private func ready() async -> OrgDirectoryViewModel {
    fixture.givenDirectory(Self.verified, Self.unverified)
    let viewModel = fixture.makeViewModel()
    #expect(await settle(viewModel, feed: fixture.feed, clock: fixture.clock))
    return viewModel
  }

  private func content(_ viewModel: OrgDirectoryViewModel) -> OrgDirectoryContent {
    OrgDirectoryContent(state: viewModel.state, actions: OrgDirectoryActions(viewModel: viewModel))
  }

  /// The row button of the organisation called `name`.
  private func row<V: BaseViewType>(_ name: String, in tree: InspectableView<V>) throws
    -> InspectableView<ViewType.Button>
  {
    try tree.find(
      ViewType.Button.self,
      where: { try $0.labelView().find(text: name) != nil })
  }

  @Test("should list both organisations, with the badge on the verified one only")
  func badgeIsOnTheVerifiedRowOnly() async throws {
    let tree = try content(await ready()).inspect()

    _ = try tree.find(text: L10n.string(.whistlesDirectoryTitle))
    _ = try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.orgDirectoryList)
    let demoNews = try row("Demo News", in: tree)
    let zero = try row("Zero Org", in: tree)

    _ = try demoNews.find(VerifiedBadge.self)
    #expect(throws: (any Error).self) { try zero.find(VerifiedBadge.self) }
  }

  @Test("should say Not accepting whistles on the closed organisation's row alone")
  func closedRowSaysSo() async throws {
    let tree = try content(await ready()).inspect()

    _ = try row("Zero Org", in: tree).find(text: L10n.string(.whistlesOrgInactive))
    #expect(throws: (any Error).self) {
      try row("Demo News", in: tree).find(text: L10n.string(.whistlesOrgInactive))
    }
  }

  @Test("should open the organisation whose row is tapped")
  func tapOpensTheDetail() async throws {
    let viewModel = await ready()
    var events = viewModel.events.makeAsyncIterator()

    try row("Demo News", in: content(viewModel).inspect()).tap()

    #expect(await events.next() == .navigateToOrgDetail(orgId: "org_demo_news"))
  }

  @Test("should narrow the list to the name typed, without a capital, and keep the rest away")
  func searchNarrowsTheList() async throws {
    let viewModel = await ready()
    let field = try content(viewModel).inspect().find(
      ViewType.TextField.self,
      where: { try $0.accessibilityIdentifier() == NyxTestTags.orgDirectorySearch })
    #expect(try field.autocapitalization() == .none)

    try field.setInput("zero")
    #expect(await settle(viewModel, feed: fixture.feed, clock: fixture.clock))

    let tree = try content(viewModel).inspect()
    _ = try row("Zero Org", in: tree)
    #expect(throws: (any Error).self) { try row("Demo News", in: tree) }
  }

  @Test("should say nothing matches a query that finds no organisation")
  func noMatchesIsSaidAloud() async throws {
    let viewModel = await ready()
    viewModel.onSearchQueryChanged("nobody")
    #expect(await settle(viewModel, feed: fixture.feed, clock: fixture.clock))

    let tree = try content(viewModel).inspect()

    _ = try tree.find(text: L10n.string(.whistlesDirectoryNoMatches, "nobody"))
    #expect(throws: (any Error).self) { try tree.find(VerifiedBadge.self) }
  }
}

/// An organisation's detail, with the website's confirmation.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct OrgDetailScreenTests {
  private let fixture = OrgDetailFixture()

  private func ready(_ organization: Organization) async -> OrgDetailViewModel {
    fixture.givenDirectory(organization)
    let viewModel = fixture.makeViewModel(orgId: organization.id)
    #expect(await settle(viewModel, feed: fixture.feed))
    return viewModel
  }

  private func content(_ viewModel: OrgDetailViewModel) -> OrgDetailContent {
    OrgDetailContent(
      state: viewModel.state,
      actions: OrgDetailActions(viewModel: viewModel, openURL: { _ in true }))
  }

  /// The start button, which the identifier tags on the wide button that holds the real one.
  private func startButton(_ viewModel: OrgDetailViewModel) throws
    -> InspectableView<ViewType.Button>
  {
    try content(viewModel).inspect()
      .find(viewWithAccessibilityIdentifier: NyxTestTags.orgDetailStartWhistle)
      .find(ViewType.Button.self)
  }

  @Test("should call the verified organisation Verified, with its start button on")
  func verifiedOrganisation() async throws {
    let viewModel = await ready(OrgDetailFixture.organization())

    let tree = try content(viewModel).inspect()

    _ = try tree.find(text: L10n.string(.whistlesOrgVerified))
    #expect(throws: (any Error).self) { try tree.find(text: L10n.string(.whistlesOrgUnverified)) }
    _ = try tree.find(VerifiedBadge.self)
    #expect(try !startButton(viewModel).isDisabled())
  }

  @Test("should call the closed organisation Not verified, give the reason, and turn start off")
  func unverifiedClosedOrganisation() async throws {
    let viewModel = await ready(
      OrgDetailFixture.organization(active: false, verified: false, verification: nil))

    let tree = try content(viewModel).inspect()

    _ = try tree.find(text: L10n.string(.whistlesOrgUnverified))
    _ = try tree.find(text: L10n.string(.whistlesOrgInactiveExplanation))
    #expect(throws: (any Error).self) { try tree.find(VerifiedBadge.self) }
    #expect(try startButton(viewModel).isDisabled())
  }

  @Test("should start a whistle to the organisation from the start button")
  func startButtonStartsAWhistle() async throws {
    let viewModel = await ready(OrgDetailFixture.organization())
    var events = viewModel.events.makeAsyncIterator()

    try startButton(viewModel).tap()

    #expect(await events.next() == .navigateToStartWhistle(orgId: OrgDetailFixture.orgId))
  }

  @Test("should ask before the website opens, name the address, and stay when Stay is tapped")
  func websiteAsksFirst() async throws {
    let viewModel = await ready(OrgDetailFixture.organization())
    let website = "https://example.org"
    #expect(
      throws: (any Error).self,
      performing: {
        try content(viewModel).inspect().find(text: L10n.string(.whistlesExternalLinkTitle))
      })

    try content(viewModel).inspect().find(button: L10n.string(.whistlesOrgWebsite)).tap()

    let asking = try content(viewModel).inspect()
    _ = try asking.find(text: L10n.string(.whistlesExternalLinkTitle))
    _ = try asking.find(text: L10n.string(.whistlesExternalLinkBody, website))
    _ = try asking.find(button: L10n.string(.whistlesExternalLinkConfirm))
    #expect(viewModel.state.pendingLinkUrl == website)

    try asking.find(button: L10n.string(.whistlesExternalLinkCancel)).tap()

    #expect(viewModel.state.pendingLinkUrl == nil)
    #expect(throws: (any Error).self) {
      try content(viewModel).inspect().find(text: L10n.string(.whistlesExternalLinkTitle))
    }
    _ = try content(viewModel).inspect().find(text: L10n.string(.whistlesOrgVerified))
  }
}
