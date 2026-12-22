import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureWhistles

/// The repository the directory's use cases run on, as nyx-android's test mocks its use cases: a
/// directory that has verified nothing yet, and a refresh that is not stubbed.
@MainActor
struct OrgDirectoryFixture {
  static let newsId = "org_demo_news"
  static let ngoId = "org_watchdog"
  static let pausedId = "org_paused"

  let feed = DirectoryFeed()
  let repository = FakeOrgDirectoryRepository()
  let clock = TestClock()

  init() {
    let feed = feed
    repository.stub { $0.observeDirectory = { feed.stream() } }
  }

  /// Android's `givenDirectory`: a verified document on the device, which a refresh returns too.
  func givenDirectory(_ orgs: Organization...) {
    givenRefresh(.success(WhistleFixtures.directory(orgs)))
    feed.set(WhistleFixtures.directory(orgs))
  }

  func givenRefresh(_ result: AppResult<OrgDirectory>) {
    repository.stub { $0.refresh = { _ in result } }
  }

  /// A view model over the repository, on screen.
  func makeViewModel() -> OrgDirectoryViewModel {
    let viewModel = OrgDirectoryViewModel(
      observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase(orgDirectoryRepository: repository),
      refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase(orgDirectoryRepository: repository),
      clock: clock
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

  static func news() -> Organization {
    organization(
      id: newsId,
      name: "Demo News",
      description: "An investigative desk covering public procurement.",
      kind: "media",
      topics: ["corruption", "public_procurement"],
      languages: ["en", "sr"],
      countries: ["RS"]
    )
  }

  static func ngo() -> Organization {
    organization(
      id: ngoId,
      name: "Watchdog",
      description: "Tracks local government spending.",
      kind: "ngo",
      topics: ["corruption"],
      languages: ["sr"],
      countries: []
    )
  }

  static func paused() -> Organization {
    organization(
      id: pausedId,
      name: "Northern Labour Bureau",
      description: "Workplace safety reporting.",
      kind: "union",
      topics: ["labour"],
      languages: ["en", "de"],
      countries: ["DE", "AT"],
      active: false
    )
  }

  static func organization(
    id: String,
    name: String,
    description: String = "",
    kind: String,
    topics: [String] = [],
    languages: [String] = ["en"],
    countries: [String] = [],
    verified: Bool = true,
    active: Bool = true
  ) -> Organization {
    WhistleFixtures.organization(
      id: id,
      name: name,
      description: description,
      kind: kind,
      topics: topics,
      did: "did:peer:\(id)",
      verified: verified,
      languages: languages,
      countries: countries,
      active: active
    )
  }
}

/// The organisation directory: nyx-android's `OrgDirectoryViewModelTest`, case for case, with the
/// same names.
///
/// What reaches the list, how search and the filters narrow it, and which failure produces
/// which of the three distinct states — a full-screen error, an offline hint over a cached list,
/// or a signature rejection that must not be dressed up as either. Where Android verifies the
/// navigation handler, these read the view model's events. The cases after Android's pin what the
/// port adds.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct OrgDirectoryViewModelTests {
  typealias Fixture = OrgDirectoryFixture
  let fixture = OrgDirectoryFixture()

  private func ready() async -> OrgDirectoryViewModel {
    let vm = fixture.makeViewModel()
    await settle(vm, feed: fixture.feed, clock: fixture.clock)
    return vm
  }

  private func settled(_ vm: OrgDirectoryViewModel) async -> Bool {
    await settle(vm, feed: fixture.feed, clock: fixture.clock)
  }

  @Test("should list every organisation when the directory emits")
  func listsEveryOrganisation() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    let ids = [Fixture.newsId, Fixture.pausedId, Fixture.ngoId]
    #expect(!vm.state.isLoading)
    #expect(vm.state.organizations.map(\.id) == ids)
    #expect(vm.state.visibleOrganizations.map(\.id) == ids)
  }

  @Test("should stay loading while the directory has never verified")
  func staysLoadingUntilVerified() {
    // A stream that has emitted nothing but nil, and a refresh still in flight.
    fixture.givenRefresh(.success(WhistleFixtures.directory([])))

    let vm = fixture.makeViewModel()

    // Before the refresh settles, an empty screen must not read as an empty directory.
    #expect(vm.state.isLoading)
  }

  @Test("should count what the directory holds in each facet")
  func countsEachFacet() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    func counts(_ facet: DirectoryFacet) -> [String: Int] {
      Dictionary(uniqueKeysWithValues: vm.state.facets.options(facet).map { ($0.key, $0.count) })
    }
    #expect(vm.state.facets.kinds.map(\.key) == ["media", "ngo", "union"])
    #expect(counts(.topic) == ["corruption": 2, "public_procurement": 1, "labour": 1])
    #expect(vm.state.facets.topics.map(\.key) == ["corruption", "public_procurement", "labour"])
    #expect(counts(.language) == ["de": 1, "en": 2, "sr": 2])
    #expect(counts(.country) == ["AT": 1, "DE": 1, "RS": 1])
  }

  @Test("should not offer a kind or topic this app has no name for")
  func leavesOutUnknownKeys() async {
    fixture.givenDirectory(
      Fixture.organization(
        id: "org_future", name: "Future", kind: "cooperative", topics: ["space", "finance"]))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(vm.state.facets.kinds.isEmpty)
    #expect(vm.state.facets.topics.map(\.key) == ["finance"])
  }

  @Test("should list verified organisations first, then by name")
  func listsVerifiedFirstThenByName() async {
    fixture.givenDirectory(
      Fixture.organization(id: "org_c", name: "Charlie", kind: "ngo", verified: false),
      Fixture.organization(id: "org_b", name: "bravo", kind: "ngo"),
      Fixture.organization(id: "org_a", name: "Alpha", kind: "ngo", verified: false),
      Fixture.organization(id: "org_d", name: "Delta", kind: "ngo"))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(vm.state.visibleOrganizations.map(\.id) == ["org_b", "org_d", "org_a", "org_c"])
  }

  @Test("should narrow the list to organisations matching the search query")
  func narrowsBySearch() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()

    vm.onSearchQueryChanged("procurement")
    #expect(await settled(vm))

    // The query matched the description, not the name.
    #expect(vm.state.visibleOrganizations.map(\.id) == [Fixture.newsId])
  }

  @Test("should not match the search query against kinds or topics")
  func doesNotSearchTopics() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()

    vm.onSearchQueryChanged("corruption")
    #expect(await settled(vm))

    #expect(vm.state.showNoMatches)
  }

  @Test("should widen rather than narrow when a second kind is picked")
  func widensOnASecondKind() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()

    vm.onFilterToggled(.kind, "media")
    #expect(await settled(vm))
    #expect(vm.state.visibleOrganizations.map(\.id) == [Fixture.newsId])

    vm.onFilterToggled(.kind, "union")
    #expect(await settled(vm))

    // Within one facet the values are a union, so both kinds are now in the list.
    #expect(vm.state.visibleOrganizations.map(\.id) == [Fixture.newsId, Fixture.pausedId])
  }

  @Test("should clear the kind filter when all is picked")
  func allKindsClearsTheFilter() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()
    vm.onFilterToggled(.kind, "media")
    await settled(vm)

    vm.onAllKindsSelected()
    #expect(await settled(vm))

    #expect(vm.state.filters.kinds.isEmpty)
    #expect(vm.state.visibleOrganizations.count == 3)
  }

  @Test("should clear the sheet facets and keep the kind chips when the filters are cleared")
  func clearsTheSheetFacets() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()
    vm.onFilterToggled(.kind, "media")
    vm.onFilterToggled(.language, "sr")
    await settled(vm)

    vm.onFiltersCleared()
    #expect(await settled(vm))

    #expect(vm.state.filters.kinds == ["media"])
    #expect(vm.state.filters.sheetCount == 0)
    #expect(vm.state.visibleOrganizations.map(\.id) == [Fixture.newsId])
  }

  @Test("should clear a value when it is picked again")
  func reselectedValueClearsTheFilter() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()
    vm.onFilterToggled(.language, "sr")
    await settled(vm)
    #expect(vm.state.visibleOrganizations.map(\.id) == [Fixture.newsId, Fixture.ngoId])

    vm.onFilterToggled(.language, "sr")
    #expect(await settled(vm))

    #expect(vm.state.filters.languages.isEmpty)
    #expect(vm.state.visibleOrganizations.count == 3)
  }

  private nonisolated static let combinations:
    [(picks: [(DirectoryFacet, String)], ids: [String])] = [
      ([(.topic, "corruption")], ["org_demo_news", "org_watchdog"]),
      (
        [(.topic, "corruption"), (.topic, "labour")],
        ["org_demo_news", "org_paused", "org_watchdog"]
      ),
      ([(.topic, "corruption"), (.country, "RS")], ["org_demo_news"]),
      ([(.country, "DE"), (.country, "RS")], ["org_demo_news", "org_paused"]),
      ([(.country, "DE"), (.language, "sr")], []),
      ([(.kind, "union"), (.language, "en"), (.country, "AT")], ["org_paused"]),
    ]

  @Test("should narrow across facets and widen within one", arguments: combinations)
  func combinesFacets(picks: [(DirectoryFacet, String)], ids: [String]) async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()

    for (facet, value) in picks { vm.onFilterToggled(facet, value) }
    #expect(await settled(vm))

    #expect(vm.state.visibleOrganizations.map(\.id) == ids)
  }

  @Test(
    "should offer a facet only in a directory of eight and only with two values to choose from",
    arguments: [
      (count: 7, kinds: 3, offered: false),
      (count: 8, kinds: 3, offered: true),
      (count: 8, kinds: 1, offered: false),
      (count: 50, kinds: 2, offered: true),
    ])
  func offersFacetsByThreshold(count: Int, kinds: Int, offered: Bool) {
    let kindKeys = Array(WhistleVocabulary.kinds.prefix(kinds))
    let organizations = (0..<count).map {
      OrgListItemUi(
        Fixture.organization(id: "org_\($0)", name: "Org \($0)", kind: kindKeys[$0 % kinds]))
    }
    let state = OrgDirectoryUiState(
      isLoading: false, organizations: organizations, facets: DirectoryFacets(organizations))

    #expect(state.offers(.kind) == offered)
  }

  @Test("should offer the Filters sheet only when a section has two values")
  func offersTheSheetBySection() {
    let organizations = (0..<8).map {
      OrgListItemUi(
        Fixture.organization(
          id: "org_\($0)", name: "Org \($0)", kind: "ngo", topics: ["finance"],
          languages: $0 == 0 ? ["en", "sr"] : ["en"]))
    }
    var state = OrgDirectoryUiState(
      isLoading: false, organizations: organizations, facets: DirectoryFacets(organizations))

    #expect(state.offers(.language))
    #expect(!state.offers(.topic))
    #expect(!state.offers(.country))
    #expect(state.offersFilterSheet)

    state.facets.languages = [DirectoryFacetOption(key: "en", count: 8)]
    #expect(!state.offersFilterSheet)
  }

  @Test("should report no matches rather than an empty directory when the filters exclude everyone")
  func reportsNoMatches() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()

    vm.onSearchQueryChanged("nothing matches this")
    #expect(await settled(vm))

    #expect(vm.state.showNoMatches)
    #expect(!vm.state.showEmptyDirectory)
  }

  @Test("should read as an empty directory when every organisation is paused")
  func onlyPausedIsEmpty() async {
    fixture.givenDirectory(Fixture.paused())
    let vm = await ready()

    #expect(vm.state.showEmptyDirectory)
  }

  @Test("should flag an organisation that is not accepting whistles")
  func flagsAnInactiveOrganisation() async {
    fixture.givenDirectory(Fixture.news(), Fixture.paused())

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    let organizations = Dictionary(
      uniqueKeysWithValues: vm.state.organizations.map { ($0.id, $0) })
    #expect(organizations[Fixture.newsId]?.active == true)
    #expect(organizations[Fixture.pausedId]?.active == false)
  }

  @Test("should show the offline hint when a refresh fails but a verified list is cached")
  func showsTheOfflineHint() async {
    // A cached document, and a refresh that cannot reach the mediator.
    fixture.givenRefresh(.error(.directoryUnavailable()))
    fixture.feed.set(WhistleFixtures.directory([Fixture.news()]))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(vm.state.error == .directoryUnavailable)
    #expect(vm.state.showErrorBanner)
    #expect(vm.state.showOfflineHint)
    #expect(!vm.state.showFullScreenError)
    #expect(vm.state.visibleOrganizations.count == 1)
  }

  @Test("should take over the screen when a refresh fails and nothing is cached")
  func takesOverTheScreen() async {
    fixture.givenRefresh(.error(.directoryUnavailable()))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(!vm.state.isLoading)
    #expect(vm.state.showFullScreenError)
    #expect(!vm.state.showErrorBanner)
    #expect(vm.state.error == .directoryUnavailable)
  }

  @Test("should keep an expired document out of the offline hint, with a retry offered")
  func keepsAnExpiredDocumentOutOfTheHint() async {
    fixture.givenRefresh(.error(.directoryExpired()))
    fixture.feed.set(WhistleFixtures.directory([Fixture.news()]))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(vm.state.error == .directoryExpired)
    #expect(vm.state.showErrorBanner)
    #expect(!vm.state.showOfflineHint)
    #expect(vm.state.error?.isRetryable == true)
  }

  @Test("should keep a rejected signature out of the offline hint")
  func keepsARejectedSignatureOutOfTheHint() async {
    // A cached list plus a document that arrived and did not verify.
    fixture.givenRefresh(.error(.directorySignatureInvalid()))
    fixture.feed.set(WhistleFixtures.directory([Fixture.news()]))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    // The banner shows, but not as "you are offline", and no retry is offered.
    #expect(vm.state.error == .signatureInvalid)
    #expect(vm.state.showErrorBanner)
    #expect(!vm.state.showOfflineHint)
    #expect(vm.state.error?.isRetryable == false)
  }

  @Test("should map an unrecognised failure to the generic message")
  func mapsAnUnknownFailure() async {
    fixture.givenRefresh(.error(.unknownError()))

    let vm = fixture.makeViewModel()
    #expect(await settled(vm))

    #expect(vm.state.error == .generic)
  }

  @Test("should clear the error once a document verifies")
  func clearsTheErrorOnAVerifiedDocument() async {
    // A first refresh that failed with nothing cached.
    fixture.givenRefresh(.error(.directoryUnavailable()))
    let vm = await ready()
    #expect(vm.state.error == .directoryUnavailable)

    // A document finally arrives.
    fixture.feed.set(WhistleFixtures.directory([Fixture.news()]))
    #expect(await settled(vm))

    #expect(vm.state.error == nil)
    #expect(vm.state.organizations.count == 1)
  }

  @Test("should revalidate without forcing on first show and force on pull to refresh")
  func revalidatesThenForces() async {
    fixture.givenDirectory(Fixture.news())
    let vm = await ready()

    // The repository's own throttle decides whether the first call costs a request.
    #expect(fixture.refreshes == [false])

    vm.onRefresh()
    #expect(await settled(vm))

    #expect(fixture.refreshes == [false, true])
  }

  @Test("should drop a filter whose value has left the directory")
  func dropsAWithdrawnValue() async {
    // A filter on a kind only the paused organisation carries.
    fixture.givenDirectory(Fixture.news(), Fixture.paused())
    let vm = await ready()
    vm.onFilterToggled(.kind, "union")
    await settled(vm)
    #expect(vm.state.filters.kinds == ["union"])

    // That organisation leaves the directory.
    fixture.feed.set(WhistleFixtures.directory([Fixture.news()]))
    #expect(await settled(vm))

    // The filter goes with it, rather than silently emptying the list.
    #expect(vm.state.filters.isEmpty)
    #expect(vm.state.visibleOrganizations.map(\.id) == [Fixture.newsId])
  }

  @Test("should clear a filter once the directory is too small to offer it")
  func dropsAFilterTheDirectoryNoLongerOffers() async {
    // Eight organisations offer the language facet; the filter picks one of its two values.
    let eight = (0..<8).map {
      Fixture.organization(
        id: "org_\($0)", name: "Org \($0)", kind: "ngo", languages: $0 < 4 ? ["en"] : ["sr"])
    }
    fixture.givenRefresh(.success(WhistleFixtures.directory(eight)))
    fixture.feed.set(WhistleFixtures.directory(eight))
    let vm = await ready()
    vm.onFilterToggled(.language, "sr")
    await settled(vm)
    #expect(vm.state.filters.languages == ["sr"])

    // One leaves and seven are read whole, so no control is left to undo the filter.
    fixture.feed.set(WhistleFixtures.directory(Array(eight.dropLast())))
    #expect(await settled(vm))

    #expect(vm.state.filters.isEmpty)
    #expect(vm.state.visibleOrganizations.count == 7)
  }

  @Test("should navigate to the organisation detail when a row is tapped")
  func opensTheDetail() async {
    fixture.givenDirectory(Fixture.news())
    let vm = await ready()
    let log = EventLog(vm.events)

    vm.onOrganizationClicked(Fixture.newsId)

    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.navigateToOrgDetail(orgId: Fixture.newsId)])
  }

  @Test("should ignore a tap carrying no organisation id")
  func ignoresATapWithoutAnId() async {
    fixture.givenDirectory(Fixture.news())
    var vm: OrgDirectoryViewModel? = await ready()
    let log = EventLog(vm!.events)

    vm!.onOrganizationClicked("")

    // The log ends with the view model, so every event it sent is in it by then.
    vm!.clear()
    vm = nil
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
  }

  // MARK: The port's own cases

  @Test("waits 300 ms before filtering by a typed query, and not at all for a cleared one")
  func pausesOnlyForATypedQuery() async {
    fixture.givenDirectory(Fixture.news(), Fixture.ngo(), Fixture.paused())
    let vm = await ready()

    vm.onSearchQueryChanged("procurement")
    #expect(vm.state.searchQuery == "procurement")
    #expect(await runCurrent(vm, feed: fixture.feed, clock: fixture.clock))
    fixture.clock.advance(by: .milliseconds(299))
    #expect(await runCurrent(vm, feed: fixture.feed, clock: fixture.clock))
    #expect(vm.state.visibleOrganizations.count == 3)
    fixture.clock.advance(by: .milliseconds(1))
    #expect(await settled(vm))
    #expect(vm.state.visibleOrganizations.map(\.id) == [Fixture.newsId])

    // A blank query is the clear button, and a pause would flash "no matches" over a fine list.
    vm.onSearchCleared()
    #expect(vm.state.searchQuery == "")
    #expect(vm.state.visibleOrganizations.count == 3)
  }

  @Test("does nothing before the screen first appears, and observes once however often it does")
  func observesOnFirstAppearance() async {
    fixture.givenDirectory(Fixture.news())
    let vm = OrgDirectoryViewModel(
      observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase(
        orgDirectoryRepository: fixture.repository),
      refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase(
        orgDirectoryRepository: fixture.repository),
      clock: fixture.clock
    )
    #expect(fixture.repository.calls.isEmpty)

    vm.onAppear()
    // The revalidation's spinner is up inside the call.
    #expect(vm.state.isRefreshing)
    vm.onAppear()
    #expect(await settled(vm))

    // The revalidation starts once the stream's current value is in.
    #expect(fixture.repository.calls == [.observeDirectory, .refresh(force: false)])
    #expect(!vm.state.isRefreshing)
  }

  @Test("forces the revalidation on retry, and the pull gesture returns once it has landed")
  func retryAndPullForce() async {
    fixture.givenRefresh(.error(.directoryUnavailable()))
    let vm = await ready()
    fixture.givenDirectory(Fixture.news())

    vm.onRetry()
    #expect(await settled(vm))
    #expect(vm.state.error == nil)

    await vm.pulledToRefresh()
    #expect(!vm.state.isRefreshing)
    #expect(fixture.refreshes == [false, true, true])
  }

  @Test("keeps the banner of a failed revalidation that returns before the cached list")
  func keepsTheBannerOfAFastFailure() async {
    // A revalidation that fails at once, before the stream has handed over the cached list.
    fixture.givenRefresh(.error(.directoryUnavailable()))
    fixture.feed.set(WhistleFixtures.directory([Fixture.news()]))

    for _ in 0..<20 {
      let vm = fixture.makeViewModel()
      #expect(await settled(vm))

      #expect(vm.state.showOfflineHint)
      vm.clear()
    }
  }

  @Test("goes back on the back button")
  func goesBack() async {
    let vm = await ready()
    let log = EventLog(vm.events)

    vm.onBackClicked()

    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.navigateBack])
  }

  @Test("matches name and description without regard to case")
  func matchesWithoutCase() {
    let news = OrgListItemUi(Fixture.news())

    #expect(OrgDirectoryViewModel.matchesQuery(news, "DEMO"))
    #expect(OrgDirectoryViewModel.matchesQuery(news, "Procurement"))
    #expect(OrgDirectoryViewModel.matchesQuery(news, "  "))
    #expect(!OrgDirectoryViewModel.matchesQuery(news, "labour"))
  }
}
