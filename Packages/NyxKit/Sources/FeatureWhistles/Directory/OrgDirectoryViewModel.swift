import NyxDomain
import NyxProtocol
import Observation

/// Where the directory sends the user, for the composition root to carry out: the
/// `navigationHandler` calls of Android's view model.
public enum OrgDirectoryEvent: Sendable, Hashable {
  /// Opens the organisation's detail, once on the back stack (`launchSingleTop`):
  /// `Destinations.orgDetailRoute(orgId)`.
  case navigateToOrgDetail(orgId: String)
  /// Leaves the directory: `navigateUp()`.
  case navigateBack
}

/// The organisation directory a source picks from before opening a whistle: nyx-android's
/// `OrgDirectoryViewModel`.
///
/// Two independent inputs feed the screen: the verified document streamed out of the repository,
/// and the search-and-filter state the user drives. They are combined here so the list the screen
/// draws is always the intersection of the two: Android's `combine` of the organisations, the
/// search query after its pause, and the two filters, rebuilt whenever one of them changes.
///
/// Nothing about the user is read on this path — no display name, no profile, no contact list.
/// `docs/protocols/whistles.md`, "Handshake messages" makes that a hard rule for the whole whistle
/// flow.
///
/// What a handler changes before its job's first suspension it changes inside the call, as
/// Android's `Dispatchers.Main.immediate` runs a job up to there at once. The screen starts as it
/// first appears (`onAppear()`, Android's `init`).
@MainActor
@Observable
public final class OrgDirectoryViewModel: BaseViewModel {
  /// `SEARCH_DEBOUNCE_DELAY`: the pause after the last keystroke before the list follows.
  static let searchDebounceDelay = Duration.milliseconds(300)

  public private(set) var state = OrgDirectoryUiState()

  private let observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase
  private let refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase
  private let eventSource = ViewModelEvents<OrgDirectoryEvent>()

  /// Android's `allOrganizations` flow.
  @ObservationIgnored private var allOrganizations: [OrgListItemUi] = []
  /// Android's `searchQuery` flow and its pause.
  @ObservationIgnored private let searchQuery: SearchQueryDebounce
  @ObservationIgnored private var filters = DirectoryFilters()
  /// Whether the screen has appeared, so the directory is being observed.
  @ObservationIgnored private var hasAppeared = false

  /// `clock` times the search pause.
  public init(
    observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase,
    refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.observeOrgDirectoryUseCase = observeOrgDirectoryUseCase
    self.refreshOrgDirectoryUseCase = refreshOrgDirectoryUseCase
    // A blank query is not typing, it is the initial state and the clear button, and making
    // either wait 300ms shows a "no matches" flash over a list that is fine.
    searchQuery = SearchQueryDebounce(clock: clock) { query in
      KotlinText.isBlank(query) ? .zero : Self.searchDebounceDelay
    }
    super.init(logCategory: .whistles, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot instructions. Each read subscribes anew; an event sent with no
  /// subscriber is dropped.
  public var events: AsyncStream<OrgDirectoryEvent> { eventSource.stream }

  /// The screen has appeared: observes the directory, starts the search pipeline and revalidates,
  /// the first time, as Android's `init` does, and does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    // The revalidation's spinner is up from the first frame, as on Android.
    state.isRefreshing = true
    observeDirectory()
    setupFiltering()
  }

  /// Takes the stream's current value first, and only then revalidates, without forcing: the
  /// repository's own throttle decides whether that costs a request. Pull-to-refresh is the
  /// gesture that means "now, regardless".
  ///
  /// On Android the state flow hands over its value inside `init`, before `refresh` starts, so a
  /// failed revalidation always lands after the cached list and stays on it as a banner. Here the
  /// stream delivers its value a hop later; starting the revalidation on that value keeps the
  /// order, where a revalidation started beside it could fail first and see its banner cleared by
  /// the cached list arriving after it.
  private func observeDirectory() {
    launchWithErrorHandling { [self] in
      var revalidated = false
      for await directory in observeOrgDirectoryUseCase() {
        onDirectory(directory)
        if !revalidated {
          revalidated = true
          refresh(force: false)
        }
      }
      if !revalidated { refresh(force: false) }
    }
  }

  /// A nil document means nothing has verified yet, which is a loading state rather than an empty
  /// directory — the two look identical on screen and mean opposite things.
  private func onDirectory(_ directory: OrgDirectory?) {
    guard let directory else { return }

    // Paused organisations are worth a row beside one that answers, not a list of their own.
    let listed = directory.orgs.contains(where: \.active) ? directory.orgs : []
    let organizations = listed.map(OrgListItemUi.init).sorted(by: Self.listsBefore)
    setAllOrganizations(organizations)

    state.isLoading = false
    state.organizations = organizations
    state.facets = DirectoryFacets(organizations)
    // A document that verified clears whatever the previous attempt complained about.
    state.error = nil

    // A value that has left the directory must stop filtering, or the list silently narrows to
    // nothing against a control the user can no longer see.
    setFilters(filters.pruned(to: state))
  }

  /// Verified organisations first, then by name.
  static func listsBefore(_ a: OrgListItemUi, _ b: OrgListItemUi) -> Bool {
    if a.verified != b.verified { return a.verified }
    return a.name.localizedStandardCompare(b.name) == .orderedAscending
  }

  // MARK: Filtering

  private func setupFiltering() {
    searchQuery.start(
      launch: { [weak self] block in self?.launchWithErrorHandling(block) },
      onQuery: { [weak self] _ in self?.applyFilter() }
    )
  }

  /// Android's `combine` block and its collector. It carries the filters this list was actually
  /// built from, so a list filtered by one set of chips never stands beside a different set.
  /// Nothing is published before the paused query first comes out.
  private func applyFilter() {
    guard let query = searchQuery.debouncedQuery else { return }
    let filters = filters
    state.visibleOrganizations = allOrganizations.filter { organization in
      Self.matchesQuery(organization, query) && filters.matches(organization)
    }
    state.filters = filters
  }

  /// Android's `allOrganizations.value =`: an equal list changes nothing, as a state flow drops
  /// it.
  private func setAllOrganizations(_ organizations: [OrgListItemUi]) {
    guard organizations != allOrganizations else { return }
    allOrganizations = organizations
    applyFilter()
  }

  private func setFilters(_ filters: DirectoryFilters) {
    guard filters != self.filters else { return }
    self.filters = filters
    applyFilter()
  }

  /// Name and description, matched by `SearchText`. Never sent anywhere.
  static func matchesQuery(_ organization: OrgListItemUi, _ query: String) -> Bool {
    if KotlinText.trim(query).isEmpty { return true }
    let matches = SearchText.matcher(for: query)
    return matches(organization.name) || matches(organization.description)
  }

  // MARK: Search and filters

  public func onSearchQueryChanged(_ query: String) {
    searchQuery.set(query)
    state.searchQuery = query
  }

  public func onSearchCleared() {
    onSearchQueryChanged("")
  }

  /// Picking a second value of a facet widens the list; picking one of another facet narrows it.
  public func onFilterToggled(_ facet: DirectoryFacet, _ value: String) {
    var toggled = filters
    toggled.toggle(facet, value)
    setFilters(toggled)
    state.filters = filters
  }

  public func onAllKindsSelected() {
    var cleared = filters
    cleared.kinds = []
    setFilters(cleared)
    state.filters = filters
  }

  /// Clears what the Filters sheet holds and leaves the kind chips as they are.
  public func onFiltersCleared() {
    var cleared = DirectoryFilters()
    cleared.kinds = filters.kinds
    setFilters(cleared)
    state.filters = filters
  }

  // MARK: Refreshing

  public func onRefresh() {
    refresh(force: true)
  }

  public func onRetry() {
    refresh(force: true)
  }

  /// `onRefresh()` for the pull gesture, which returns once the refresh has landed, so the
  /// gesture's spinner stays for as long as `isRefreshing` does.
  func pulledToRefresh() async {
    await refresh(force: true).value
  }

  @discardableResult
  private func refresh(force: Bool) -> Task<Void, Never> {
    state.isRefreshing = true

    return launchWithErrorHandling { [self] in
      switch await refreshOrgDirectoryUseCase(force: force) {
      case .success:
        state.isRefreshing = false
        state.isLoading = false
        state.error = nil
      case .error(let error):
        // Nothing identifying is logged: the error is a transport or verification detail, and
        // the organisations themselves never reach a log.
        log.warning("Directory refresh failed")
        state.isRefreshing = false
        // The stream, not the refresh, decides whether there is a list. If one has already
        // arrived the screen stays on it and the failure becomes a banner.
        state.isLoading = false
        state.error = WhistleError(error)
      case .loading:
        // The use case returns a settled result; loading is not a state it gives.
        state.isRefreshing = true
      }
    }
  }

  // MARK: Navigation

  public func onOrganizationClicked(_ orgId: String) {
    guard !KotlinText.isBlank(orgId) else { return }
    eventSource.send(.navigateToOrgDetail(orgId: orgId))
  }

  public func onBackClicked() {
    eventSource.send(.navigateBack)
  }
}
