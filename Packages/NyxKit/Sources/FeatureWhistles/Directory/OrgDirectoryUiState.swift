import NyxDomain
import NyxProtocol

/// One organisation as the directory list draws it.
///
/// A UI mirror of `Organization` rather than the domain model itself, as on Android, so a row
/// holds only what it draws and filters on.
public struct OrgListItemUi: Sendable, Hashable, Identifiable {
  public var id: String
  public var name: String
  public var description: String
  public var logoUrl: String?
  public var verified: Bool
  public var active: Bool
  public var responseTimeHint: String?
  public var kind: String
  public var topics: [String]
  /// Lowercase BCP 47 primary tags, for the language filter.
  public var languages: [String]
  /// Uppercase ISO 3166-1 alpha-2 codes, for the country filter.
  public var countries: [String]

  public init(
    id: String,
    name: String,
    description: String,
    logoUrl: String?,
    verified: Bool,
    active: Bool,
    responseTimeHint: String?,
    kind: String,
    topics: [String],
    languages: [String],
    countries: [String]
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.logoUrl = logoUrl
    self.verified = verified
    self.active = active
    self.responseTimeHint = responseTimeHint
    self.kind = kind
    self.topics = topics
    self.languages = languages
    self.countries = countries
  }

  /// Maps a verified directory entry onto the row model: `Organization.toListItemUi()`.
  public init(_ organization: Organization) {
    self.init(
      id: organization.id,
      name: organization.name,
      description: organization.description,
      logoUrl: organization.logoUrl,
      verified: organization.verified,
      active: organization.active,
      responseTimeHint: organization.responseTimeHint,
      kind: organization.kind,
      topics: organization.topics,
      languages: organization.languages,
      countries: organization.countries
    )
  }
}

/// The facets a source narrows the directory by.
public enum DirectoryFacet: Sendable, Hashable {
  case kind
  case topic
  case language
  case country
}

/// The values picked in each facet: a row of the directory matches when it holds one of the values
/// of every facet that has any, so the facets narrow each other and the values within one widen.
public struct DirectoryFilters: Sendable, Hashable {
  public var kinds: Set<String> = []
  public var topics: Set<String> = []
  public var languages: Set<String> = []
  public var countries: Set<String> = []

  public init() {}

  public var isEmpty: Bool {
    kinds.isEmpty && topics.isEmpty && languages.isEmpty && countries.isEmpty
  }

  public func selected(_ facet: DirectoryFacet) -> Set<String> {
    switch facet {
    case .kind: kinds
    case .topic: topics
    case .language: languages
    case .country: countries
    }
  }

  mutating func toggle(_ facet: DirectoryFacet, _ value: String) {
    switch facet {
    case .kind: kinds.formSymmetricDifference([value])
    case .topic: topics.formSymmetricDifference([value])
    case .language: languages.formSymmetricDifference([value])
    case .country: countries.formSymmetricDifference([value])
    }
  }

  func matches(_ organization: OrgListItemUi) -> Bool {
    (kinds.isEmpty || kinds.contains(organization.kind))
      && (topics.isEmpty || !topics.isDisjoint(with: organization.topics))
      && (languages.isEmpty || !languages.isDisjoint(with: organization.languages))
      && (countries.isEmpty || !countries.isDisjoint(with: organization.countries))
  }

  /// The number of values picked in the Filters sheet, for the count on its button.
  public var sheetCount: Int { topics.count + languages.count + countries.count }

  /// The filters with every value `state` no longer offers taken out: a facet it offers no control
  /// for is emptied whole, so no hidden filter keeps narrowing the list.
  func pruned(to state: OrgDirectoryUiState) -> DirectoryFilters {
    func kept(_ facet: DirectoryFacet) -> Set<String> {
      guard state.offers(facet) else { return [] }
      return selected(facet).intersection(state.facets.options(facet).map(\.key))
    }

    var result = DirectoryFilters()
    result.kinds = kept(.kind)
    result.topics = kept(.topic)
    result.languages = kept(.language)
    result.countries = kept(.country)
    return result
  }
}

/// One value a facet offers and how many organisations hold it.
public struct DirectoryFacetOption: Sendable, Hashable, Identifiable {
  public var key: String
  public var count: Int
  public var id: String { key }
}

/// What the directory offers to filter by, counted over every organisation in it. A kind or topic
/// this app has no name for is not offered.
public struct DirectoryFacets: Sendable, Hashable {
  public var kinds: [DirectoryFacetOption] = []
  public var topics: [DirectoryFacetOption] = []
  public var languages: [DirectoryFacetOption] = []
  public var countries: [DirectoryFacetOption] = []

  public init() {}

  init(_ organizations: [OrgListItemUi]) {
    kinds = Self.options(WhistleVocabulary.kinds, organizations.map { [$0.kind] })
    topics = Self.options(WhistleVocabulary.topics, organizations.map(\.topics))
    languages = Self.options(nil, organizations.map(\.languages))
    countries = Self.options(nil, organizations.map(\.countries))
  }

  public func options(_ facet: DirectoryFacet) -> [DirectoryFacetOption] {
    switch facet {
    case .kind: kinds
    case .topic: topics
    case .language: languages
    case .country: countries
    }
  }

  /// The values held, each with the number of organisations holding it: in `order` when given,
  /// else sorted by key.
  private static func options(_ order: [String]?, _ held: [[String]]) -> [DirectoryFacetOption] {
    var counts: [String: Int] = [:]
    for values in held {
      for value in Set(values) { counts[value, default: 0] += 1 }
    }
    let keys = order?.filter { counts[$0] != nil } ?? counts.keys.sorted()
    return keys.map { DirectoryFacetOption(key: $0, count: counts[$0] ?? 0) }
  }
}

/// State of the organisation directory.
///
/// Search and both filters run entirely on the device. `docs/protocols/whistles.md`, "Signed
/// directory" forbids a server-side search: a query naming the organisation a source is about to
/// whistle to must never leave the phone, so the whole verified list is fetched and narrowed
/// locally.
public struct OrgDirectoryUiState: Sendable, Hashable {
  public var isLoading: Bool
  public var isRefreshing: Bool
  /// Every organisation in the last verified document.
  public var organizations: [OrgListItemUi]
  /// What survives the search box and the filters.
  public var visibleOrganizations: [OrgListItemUi]
  public var searchQuery: String
  public var facets: DirectoryFacets
  public var filters: DirectoryFilters
  public var error: WhistleError?

  public init(
    isLoading: Bool = true,
    isRefreshing: Bool = false,
    organizations: [OrgListItemUi] = [],
    visibleOrganizations: [OrgListItemUi] = [],
    searchQuery: String = "",
    facets: DirectoryFacets = DirectoryFacets(),
    filters: DirectoryFilters = DirectoryFilters(),
    error: WhistleError? = nil
  ) {
    self.isLoading = isLoading
    self.isRefreshing = isRefreshing
    self.organizations = organizations
    self.visibleOrganizations = visibleOrganizations
    self.searchQuery = searchQuery
    self.facets = facets
    self.filters = filters
    self.error = error
  }

  public var hasSearchQuery: Bool { !KotlinText.isBlank(searchQuery) }

  /// The document verified but holds nothing.
  public var showEmptyDirectory: Bool { !isLoading && error == nil && organizations.isEmpty }

  /// Nothing to show and nothing cached to fall back on, so the failure owns the screen.
  public var showFullScreenError: Bool { !isLoading && error != nil && organizations.isEmpty }

  /// There is a verified list to show, but the last refresh did not land.
  public var showErrorBanner: Bool { error != nil && !organizations.isEmpty }

  /// The cached list is being served because the mediator could not be reached.
  ///
  /// A rejected signature is deliberately excluded: `docs/protocols/whistles.md`, "Signed
  /// directory" discards such a document whole, and calling that "you are offline" would hide the
  /// one failure a source most needs to see. An expired document is excluded too: the mediator
  /// answered, and the source has to learn that new whistles are paused and to check the device
  /// clock.
  public var showOfflineHint: Bool {
    showErrorBanner && error?.isRetryable == true && error != .directoryExpired
  }

  /// There are organisations, but the query or the filters exclude all of them.
  public var showNoMatches: Bool {
    !isLoading && !organizations.isEmpty && visibleOrganizations.isEmpty
  }

  /// A directory this small is read whole, so it offers no facets.
  static let minOrganizationsForFacets = 8

  /// The facets worth a control: a facet with fewer than two values has nothing to choose
  /// between, and a small directory has no facets at all.
  public func offers(_ facet: DirectoryFacet) -> Bool {
    organizations.count >= Self.minOrganizationsForFacets && facets.options(facet).count >= 2
  }

  /// Whether a filter picked in the Filters sheet is on.
  public var hasSheetFilters: Bool { filters.sheetCount > 0 }

  /// Whether the Filters sheet has any section to show.
  public var offersFilterSheet: Bool {
    [DirectoryFacet.topic, .language, .country].contains(where: offers)
  }
}
