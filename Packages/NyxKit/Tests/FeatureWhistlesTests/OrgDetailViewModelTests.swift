import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureWhistles

/// The repository the detail screen's use cases run on, as nyx-android's test mocks its use
/// cases: a directory that has verified nothing yet, and a refresh that is not stubbed.
@MainActor
struct OrgDetailFixture {
  static let orgId = "org_demo_news"
  static let otherId = "org_watchdog"

  let feed = DirectoryFeed()
  let repository = FakeOrgDirectoryRepository()

  init() {
    let feed = feed
    repository.stub { $0.observeDirectory = { feed.stream() } }
  }

  /// Android's `givenDirectory`: a verified document on the device.
  func givenDirectory(_ orgs: Organization...) {
    feed.set(WhistleFixtures.directory(orgs))
  }

  func givenRefresh(_ result: AppResult<OrgDirectory>) {
    repository.stub { $0.refresh = { _ in result } }
  }

  /// A view model for `orgId`, on screen.
  func makeViewModel(orgId: String = orgId) -> OrgDetailViewModel {
    let viewModel = OrgDetailViewModel(
      orgId: orgId,
      observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase(orgDirectoryRepository: repository),
      refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase(orgDirectoryRepository: repository)
    )
    viewModel.onAppear()
    return viewModel
  }

  /// The forces of every revalidation, in order.
  var refreshes: [Bool] {
    repository.calls.compactMap {
      if case .refresh(let force) = $0 { return force }
      return nil
    }
  }

  static func organization(
    id: String = orgId,
    active: Bool = true,
    verified: Bool = true,
    verification: OrganizationVerification? = OrganizationVerification(
      method: "did:web", verifiedAt: "2026-07-14", didWeb: "did:web:example.org"),
    website: String? = "https://example.org",
    policyUrl: String? = "https://example.org/policy"
  ) -> Organization {
    WhistleFixtures.organization(
      id: id,
      kind: "media",
      topics: ["corruption", "public_procurement"],
      did: "did:peer:opener",
      logoUrl: "https://mediator.example/logos/demo.png",
      website: website,
      verified: verified,
      verification: verification,
      languages: ["en", "sr"],
      countries: ["RS"],
      responseTimeHint: "Usually replies within 2 working days",
      active: active,
      policyUrl: policyUrl,
      retentionDays: 90
    )
  }
}

/// The organisation detail screen: nyx-android's `OrgDetailViewModelTest`, case for case, with
/// the same names.
///
/// The load-bearing one is `should not fetch a single organisation when the directory is already
/// cached`: a `GET /orgs/{id}` from this screen would tell the mediator which organisation the
/// device is looking at, which is the linkage the whole directory design exists to avoid
/// (`docs/protocols/whistles.md`, "Signed directory"). Where Android verifies the navigation
/// handler, these read the view model's events. The cases after Android's pin what the port adds.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct OrgDetailViewModelTests {
  typealias Fixture = OrgDetailFixture
  let fixture = OrgDetailFixture()

  private func ready(orgId: String = Fixture.orgId) async -> OrgDetailViewModel {
    let vm = fixture.makeViewModel(orgId: orgId)
    await settle(vm, feed: fixture.feed)
    return vm
  }

  private func settled(_ vm: OrgDetailViewModel) async -> Bool {
    await settle(vm, feed: fixture.feed)
  }

  @Test("should map the cached entry onto the detail model")
  func mapsTheCachedEntry() async {
    fixture.givenDirectory(Fixture.organization())

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(vm.state.showContent)
    let organization = vm.state.organization
    #expect(organization?.name == "Demo News")
    #expect(organization?.verificationMethod == .didWeb)
    #expect(organization?.verifiedOn == OrgVerificationDay(year: 2026, month: 7, day: 14))
    #expect(organization?.kind == "media")
    #expect(organization?.topics == ["corruption", "public_procurement"])
    #expect(organization?.languages == ["en", "sr"])
    #expect(organization?.countries == ["RS"])
    #expect(organization?.retentionDays == 90)
  }

  @Test(
    "should map a manual verification with an RFC 3339 timestamp onto a label and a calendar day")
  func mapsAManualVerification() async {
    // The shape the production directory publishes.
    fixture.givenDirectory(
      Fixture.organization(
        verification: OrganizationVerification(
          method: "manual", verifiedAt: "2026-08-23T00:00:00Z", didWeb: nil)))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(vm.state.organization?.verificationMethod == .manual)
    #expect(vm.state.organization?.verifiedOn == OrgVerificationDay(year: 2026, month: 8, day: 23))
  }

  @Test("should drop the verification details of an organisation that is not verified")
  func dropsUnverifiedDetails() async {
    // An entry whose method is recorded although the directory does not vouch for it.
    fixture.givenDirectory(
      Fixture.organization(
        verified: false,
        verification: OrganizationVerification(
          method: "manual", verifiedAt: "2026-08-23T00:00:00Z", didWeb: nil)))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    // The method line cannot contradict "Not verified".
    let organization = vm.state.organization
    #expect(organization?.verified == false)
    #expect(organization?.verificationMethod == nil)
    #expect(organization?.verifiedOn == nil)
  }

  @Test("should hide a verification date the directory published in an unreadable form")
  func hidesAnUnreadableDate() async {
    fixture.givenDirectory(
      Fixture.organization(
        verification: OrganizationVerification(
          method: "manual", verifiedAt: "sometime in July", didWeb: nil)))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    // The date line is left out rather than printing raw text; the method still shows.
    #expect(vm.state.organization != nil)
    #expect(vm.state.organization?.verifiedOn == nil)
    #expect(vm.state.organization?.verificationMethod == .manual)
  }

  @Test("should not fetch a single organisation when the directory is already cached")
  func fetchesNothingWhenCached() async {
    // A verified document already on the device.
    fixture.givenDirectory(Fixture.organization())

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    // Nothing at all goes to the mediator — no per-entry request, and not even a revalidation,
    // because a request timed to this screen is itself the leak.
    #expect(fixture.repository.calls == [.observeDirectory])
  }

  @Test("should ask for the whole directory, unforced, when nothing is cached")
  func asksForTheWholeDirectory() async {
    // A stream that has never produced a verified document.
    fixture.givenRefresh(.success(WhistleFixtures.directory([Fixture.organization()])))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    // The whole list is requested — never `GET /orgs/{id}` — and unforced, so the repository's
    // own throttle decides whether it costs a request.
    #expect(fixture.refreshes == [false])
    #expect(
      !fixture.repository.calls.contains {
        if case .getOrganization = $0 { return true }
        return false
      })
    #expect(vm.state.showContent)
  }

  @Test("should ask for the directory only once while it stays empty")
  func asksOnlyOnce() async {
    // A refresh that resolves without ever producing this organisation.
    fixture.givenRefresh(.success(WhistleFixtures.directory([])))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    // The screen does not loop: one request, not one per emission.
    #expect(fixture.refreshes.count == 1)
  }

  @Test("should surface the failure when nothing is cached and the refresh fails")
  func surfacesTheRefreshFailure() async {
    fixture.givenRefresh(.error(.directorySignatureInvalid()))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(vm.state.showError)
    #expect(!vm.state.showContent)
    #expect(vm.state.error == .signatureInvalid)
  }

  @Test("should treat an organisation missing from the verified list as unavailable")
  func treatsAMissingEntryAsUnavailable() async {
    // A directory that no longer carries this entry.
    fixture.givenDirectory(Fixture.organization(id: Fixture.otherId))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    // A withdrawn entry must not render from a stale copy, and must not be described as a
    // network problem when the network is fine.
    #expect(vm.state.showError)
    #expect(vm.state.organization == nil)
    #expect(vm.state.error == .orgNotListed)
  }

  @Test("should end the retry spinner when the refresh returns an unchanged directory")
  func retryEndsOnAnUnchangedDirectory() async {
    // A document that already carries the organisation…
    fixture.givenDirectory(Fixture.organization())
    let vm = await ready()
    // …and a revalidation that comes back with the very same document, as a 304 does.
    fixture.givenRefresh(.success(WhistleFixtures.directory([Fixture.organization()])))

    vm.onRetry()
    #expect(await settled(vm))

    // The result is used directly. Waiting on the cache's stream would wait forever: an equal
    // value emits nothing, and the spinner would never come down.
    #expect(!vm.state.isLoading)
    #expect(vm.state.showContent)
    #expect(vm.state.error == nil)
  }

  @Test("should end the retry spinner when an unchanged directory still omits the organisation")
  func retryEndsWhenStillOmitted() async {
    fixture.givenDirectory(Fixture.organization(id: Fixture.otherId))
    let vm = await ready()
    fixture.givenRefresh(
      .success(WhistleFixtures.directory([Fixture.organization(id: Fixture.otherId)])))

    vm.onRetry()
    #expect(await settled(vm))

    #expect(!vm.state.isLoading)
    #expect(vm.state.showError)
    #expect(vm.state.error == .orgNotListed)
  }

  @Test("should recover when a later document carries the organisation")
  func recoversOnALaterDocument() async {
    // A verified document that does not list this organisation.
    fixture.givenRefresh(.success(WhistleFixtures.directory([])))
    let vm = await ready()
    #expect(vm.state.error == .orgNotListed)

    // It reappears in a later document.
    fixture.givenDirectory(Fixture.organization())
    #expect(await settled(vm))

    #expect(vm.state.showContent)
    #expect(vm.state.error == nil)
  }

  @Test("should force a full revalidation on retry")
  func forcesOnRetry() async {
    fixture.givenDirectory(Fixture.organization(id: Fixture.otherId))
    fixture.givenRefresh(.success(WhistleFixtures.directory([])))
    let vm = await ready()

    vm.onRetry()
    #expect(await settled(vm))

    #expect(fixture.refreshes.contains(true))
  }

  @Test("should allow starting a whistle when the organisation is accepting")
  func startsAWhistle() async {
    fixture.givenDirectory(Fixture.organization())
    let vm = await ready()
    let log = EventLog(vm.events)

    vm.onStartWhistleClicked()

    #expect(vm.state.canStartWhistle)
    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.navigateToStartWhistle(orgId: Fixture.orgId)])
  }

  @Test("should refuse to start a whistle when the organisation is not accepting")
  func refusesAnInactiveOrganisation() async {
    fixture.givenDirectory(Fixture.organization(active: false))
    var vm: OrgDetailViewModel? = await ready()
    let log = EventLog(vm!.events)

    vm!.onStartWhistleClicked()

    #expect(vm!.state.canStartWhistle == false)
    // The log ends with the view model, so every event it sent is in it by then.
    vm!.clear()
    vm = nil
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
  }

  @Test("should fail without touching the network when no organisation id was supplied")
  func failsWithoutAnId() async {
    let vm = fixture.makeViewModel(orgId: "")
    #expect(await settled(vm))

    #expect(vm.state.showError)
    #expect(vm.state.error == .generic)
    #expect(fixture.repository.calls.isEmpty)
  }

  @Test("should hold a link for confirmation rather than opening it")
  func holdsALinkForConfirmation() async {
    fixture.givenDirectory(Fixture.organization())
    let vm = await ready()

    vm.onLinkClicked("https://example.org/policy")

    // Following it hands the source's IP to the organisation, so it asks first.
    #expect(vm.state.pendingLinkUrl == "https://example.org/policy")
  }

  @Test("should refuse a directory link that is not https")
  func refusesAPlainLink() async {
    fixture.givenDirectory(Fixture.organization())
    let vm = await ready()

    vm.onLinkClicked("http://example.org/policy")

    #expect(vm.state.pendingLinkUrl == nil)
  }

  @Test("should drop the pending link when the confirmation is dismissed")
  func dropsTheDismissedLink() async {
    fixture.givenDirectory(Fixture.organization())
    let vm = await ready()
    vm.onLinkClicked("https://example.org/policy")

    vm.onLinkDismissed()

    #expect(vm.state.pendingLinkUrl == nil)
  }

  // MARK: The port's own cases

  @Test("drops the links that are not https before the screen draws them")
  func dropsPlainLinksFromTheModel() {
    let organization = OrgDetailUi(
      Fixture.organization(website: "http://example.org", policyUrl: "ftp://example.org/policy"))
    #expect(organization.website == nil)
    #expect(organization.policyUrl == nil)

    let secure = OrgDetailUi(Fixture.organization())
    #expect(secure.website == "https://example.org")
    #expect(secure.policyUrl == "https://example.org/policy")
  }

  @Test("describes a failed retry by its own failure when nothing is shown")
  func describesAFailedRetry() async {
    fixture.givenDirectory(Fixture.organization(id: Fixture.otherId))
    let vm = await ready()
    fixture.givenRefresh(.error(.networkError()))

    vm.onRetry()
    // The spinner is up and the last failure gone inside the call.
    #expect(vm.state.isLoading)
    #expect(vm.state.error == nil)
    #expect(await settled(vm))

    #expect(!vm.state.isLoading)
    #expect(vm.state.showError)
    #expect(vm.state.error == .network)
  }

  @Test("observes the directory once however often the screen appears, and goes back on Back")
  func observesOnceAndGoesBack() async {
    fixture.givenDirectory(Fixture.organization())
    let vm = await ready()
    let log = EventLog(vm.events)

    vm.onAppear()
    #expect(await settled(vm))
    vm.onBackClicked()

    #expect(fixture.repository.calls == [.observeDirectory])
    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.navigateBack])
  }
}
