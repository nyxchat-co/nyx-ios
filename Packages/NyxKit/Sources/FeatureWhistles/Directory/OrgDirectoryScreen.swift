import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The signed organisation directory, where a source picks who to whistle to.
///
/// Everything on this screen — the search box and the filters — runs against the list already on
/// the device. No query, no filter and no tap ever tells the mediator which organisation the
/// source is looking at (`docs/protocols/whistles.md`, "Signed directory").
///
/// A row calls `onOpenOrganization` with the organisation's id, and the back button and
/// VoiceOver's escape gesture call `onBack`: Android's `navigate(orgDetailRoute(id))` and
/// `navigateUp()`. The screen draws its own header, as Android has no app bar here, so it hides
/// the navigation bar. It keeps the first view model it is given and starts it as it first
/// appears (`OrgDirectoryViewModel.onAppear()`, Android's `init`).
public struct OrgDirectoryScreen: View {
  @State private var viewModel: OrgDirectoryViewModel
  private let onOpenOrganization: (String) -> Void
  private let onBack: () -> Void

  public init(
    viewModel: OrgDirectoryViewModel,
    onOpenOrganization: @escaping (String) -> Void,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onOpenOrganization = onOpenOrganization
    self.onBack = onBack
  }

  public var body: some View {
    OrgDirectoryContent(state: viewModel.state, actions: OrgDirectoryActions(viewModel: viewModel))
      .onAppear { viewModel.onAppear() }
      .task {
        for await event in viewModel.events {
          switch event {
          case .navigateToOrgDetail(let orgId): onOpenOrganization(orgId)
          case .navigateBack: onBack()
          }
        }
      }
  }
}

/// What the directory's controls call: the view model's handlers, or nothing in a preview.
@MainActor
struct OrgDirectoryActions {
  var onBack: () -> Void = {}
  var onSearchQueryChange: (String) -> Void = { _ in }
  var onFilterToggle: (DirectoryFacet, String) -> Void = { _, _ in }
  var onAllKindsClick: () -> Void = {}
  var onFiltersClear: () -> Void = {}
  /// The pull gesture: refreshes, and returns once the refresh has landed, so the spinner stays
  /// for as long as Android's `isRefreshing` does.
  var onPullToRefresh: @MainActor () async -> Void = {}
  var onRetry: () -> Void = {}
  var onOrganizationClick: (String) -> Void = { _ in }

  init() {}

  init(viewModel: OrgDirectoryViewModel) {
    onBack = viewModel.onBackClicked
    onSearchQueryChange = viewModel.onSearchQueryChanged
    onFilterToggle = viewModel.onFilterToggled
    onAllKindsClick = viewModel.onAllKindsSelected
    onFiltersClear = viewModel.onFiltersCleared
    onPullToRefresh = viewModel.pulledToRefresh
    onRetry = viewModel.onRetry
    onOrganizationClick = viewModel.onOrganizationClicked
  }
}

/// Which body the directory draws under its filters, in the order Android's `when` tries them.
enum OrgDirectoryRenderPath: Hashable {
  case loading
  case fullScreenError
  case emptyDirectory
  case noMatches
  case list

  init(_ state: OrgDirectoryUiState) {
    if state.isLoading {
      self = .loading
    } else if state.showFullScreenError {
      self = .fullScreenError
    } else if state.showEmptyDirectory {
      self = .emptyDirectory
    } else if state.showNoMatches {
      self = .noMatches
    } else {
      self = .list
    }
  }
}

/// The strip between the filters and the list.
///
/// A rejected signature keeps its own wording, because "you seem to be offline" would bury the one
/// failure that says the directory could not be trusted.
struct DirectoryBannerModel: Hashable {
  let messageKey: L10nKey
  let isRetryable: Bool

  /// The banner of `state`, or nil when it shows none.
  init?(_ state: OrgDirectoryUiState) {
    guard state.showErrorBanner, let error = state.error else { return nil }
    messageKey = state.showOfflineHint ? .whistlesDirectoryOfflineHint : error.directoryMessageKey
    isRetryable = error.isRetryable
  }
}

/// `OrgDirectoryScreen` drawn from a state, so a preview can show any.
struct OrgDirectoryContent: View {
  let state: OrgDirectoryUiState
  let actions: OrgDirectoryActions

  @Environment(\.nyxTheme) private var theme
  /// The safe area's insets, which the top spacing is measured against.
  @State private var safeAreaInsets = EdgeInsets()
  @State private var showsFilters = false

  var body: some View {
    VStack(spacing: 0) {
      DirectoryHeader(
        topSafeAreaInset: safeAreaInsets.top, canPick: !state.showEmptyDirectory,
        onBack: actions.onBack)

      if !state.showEmptyDirectory {
        DirectorySearchField(query: state.searchQuery, onQueryChange: actions.onSearchQueryChange)
      }

      if state.offers(.kind) || state.offersFilterSheet {
        FilterChipRow {
          if state.offersFilterSheet {
            FilterButton(
              state.hasSheetFilters
                ? L10n.string(.whistlesFiltersButtonCount, state.filters.sheetCount)
                : L10n.string(.whistlesFiltersButton),
              isSelected: state.hasSheetFilters
            ) { showsFilters = true }
          }

          if state.offers(.kind) {
            // Tapping it while it is already on is a no-op rather than a toggle: there is no
            // meaningful "no kinds at all" state to switch into.
            WhistleFilterChip(
              label: L10n.string(.whistlesFilterAllKinds),
              selected: state.filters.kinds.isEmpty
            ) { _ in actions.onAllKindsClick() }

            ForEach(state.facets.kinds) { kind in
              WhistleFilterChip(
                label: DirectoryFacet.kind.label(kind.key),
                selected: state.filters.kinds.contains(kind.key)
              ) { _ in actions.onFilterToggle(.kind, kind.key) }
            }
          }
        }
      }

      if let banner = DirectoryBannerModel(state) {
        if banner.isRetryable {
          WhistleBanner(message: L10n.string(banner.messageKey)) {
            WhistleBannerAction(label: L10n.string(.errorActionRetry), onClick: actions.onRetry)
          }
        } else {
          WhistleBanner(message: L10n.string(banner.messageKey))
        }
      }

      directoryBody
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .modalBlur(showsFilters)
    .background(theme.colorScheme.background.color.ignoresSafeArea())
    .onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { safeAreaInsets = $0 }
    .overlay {
      if showsFilters {
        DirectoryFiltersSheet(
          state: state, onToggle: actions.onFilterToggle, onClear: actions.onFiltersClear
        ) { showsFilters = false }
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, actions.onBack)
  }

  /// Android's `PullToRefreshBox`: every body but the spinner scrolls, so the pull reaches it
  /// whether or not there is a list. The pull's own spinner is the only sign of loading: the first
  /// load and the automatic refreshes show nothing extra, and the empty and error bodies appear
  /// once loading ends.
  @ViewBuilder
  private var directoryBody: some View {
    switch OrgDirectoryRenderPath(state) {
    case .loading:
      refreshableScroll { Color.clear.frame(maxWidth: .infinity, minHeight: 1) }
    case .fullScreenError:
      refreshableScroll { DirectoryError(state: state, onRetry: actions.onRetry) }
    case .emptyDirectory:
      refreshableScroll { DirectoryEmpty() }
    case .noMatches:
      refreshableScroll { DirectoryNoMatches(state: state) }
    case .list:
      refreshableScroll {
        LazyVStack(spacing: NyxDimensions.spacingSmall) {
          ForEach(state.visibleOrganizations) { organization in
            OrgListItem(
              name: organization.name,
              description: organization.description,
              logoUrl: organization.logoUrl,
              verified: organization.verified,
              active: organization.active,
              responseTimeHint: organization.responseTimeHint
            ) { actions.onOrganizationClick(organization.id) }
          }
        }
        .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        .padding(.vertical, NyxDimensions.spacingSmall)
      }
      .accessibilityIdentifier(NyxTestTags.orgDirectoryList)
    }
  }

  private func refreshableScroll<Content: View>(@ViewBuilder _ content: () -> Content)
    -> some View
  {
    ScrollView(.vertical) {
      content()
    }
    .scrollBounceBehavior(.always)
    .refreshable { await actions.onPullToRefresh() }
  }
}

extension DirectoryFacet {
  /// The name of `key` in this facet, in the reader's locale; the key itself for one this app has
  /// no name for.
  func label(_ key: String) -> String {
    switch self {
    case .kind: WhistleVocabulary.kindLabel(key) ?? key
    case .topic: WhistleVocabulary.topicLabel(key) ?? key
    case .language: languageDisplayName(key)
    case .country: countryDisplayName(key)
    }
  }
}

/// The Filters sheet: the topics, languages and countries the directory holds, each with how many
/// organisations hold it, in the sections that have at least two to choose between.
struct DirectoryFiltersSheet: View {
  let state: OrgDirectoryUiState
  let onToggle: (DirectoryFacet, String) -> Void
  let onClear: () -> Void
  let onDismiss: () -> Void

  private struct Section: Identifiable {
    let facet: DirectoryFacet
    let title: L10nKey
    var id: DirectoryFacet { facet }
  }

  private static let sections = [
    Section(facet: .topic, title: .whistlesFiltersTopics),
    Section(facet: .language, title: .whistlesFiltersLanguage),
    Section(facet: .country, title: .whistlesFiltersCountry),
  ]

  var body: some View {
    BottomSheetModal(title: L10n.string(.whistlesFiltersTitle), onDismiss: onDismiss) {
      VStack(alignment: .leading, spacing: NyxDimensions.spacingLarge) {
        ForEach(Self.sections.filter { state.offers($0.facet) }) { section in
          DetailSection(title: L10n.string(section.title)) {
            ForEach(options(section.facet)) { option in
              row(section.facet, option)
            }
          }
        }

        HStack(spacing: NyxDimensions.spacingMedium) {
          FlatButton(
            L10n.string(.whistlesFiltersClear), size: .medium, enabled: state.hasSheetFilters,
            action: onClear)
          WhistleWideButton(
            text: L10n.string(.whistlesFiltersDone), enabled: true, action: onDismiss)
        }
      }
    }
  }

  /// Topics in the directory's order, languages and countries by name.
  private func options(_ facet: DirectoryFacet) -> [DirectoryFacetOption] {
    let options = state.facets.options(facet)
    guard facet != .topic else { return options }
    return options.sorted {
      facet.label($0.key).localizedStandardCompare(facet.label($1.key)) == .orderedAscending
    }
  }

  private func row(_ facet: DirectoryFacet, _ option: DirectoryFacetOption) -> some View {
    let selected = state.filters.selected(facet).contains(option.key)
    let toggle = { onToggle(facet, option.key) }
    return SelectablePickerRow(
      name: L10n.string(.whistlesFilterOptionCount, facet.label(option.key), option.count),
      isSelected: selected,
      accessibilityState: L10n.string(
        selected ? .whistlesFilterStateSelected : .whistlesFilterStateNotSelected),
      accessibilityAction: "",
      horizontalPadding: NyxDimensions.paddingSmall,
      onToggle: toggle
    ) {
      EmptyView()
    }
  }
}

/// A row of filter chips that scrolls sideways: Android's `LazyRow` with the screen's horizontal
/// padding as content padding.
struct FilterChipRow<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: NyxDimensions.chipSpacing) {
        content()
      }
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    }
  }
}

/// Back and title.
struct DirectoryHeader: View {
  let topSafeAreaInset: CGFloat
  let canPick: Bool
  let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: NyxDimensions.spacingSmall) {
        NyxIconButton(size: NyxDimensions.minTouchTarget, action: onBack) {
          NyxIconView(
            icon: .chevronLeft, size: NyxDimensions.iconSizeMedium,
            label: L10n.string(.contentDescBack)
          )
          .foregroundStyle(theme.colorScheme.onBackground)
        }

        Text(L10n.string(.whistlesDirectoryTitle))
          .nyxTextStyleInLineBox(NyxTypography.titleLarge)
          .foregroundStyle(theme.colorScheme.onBackground)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
      }

      if canPick {
        Text(L10n.string(.whistlesDirectorySubtitle))
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(
            theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.supportingAlpha)
          )
          .padding(.horizontal, NyxDimensions.listItemSpacing)
          .padding(.bottom, NyxDimensions.spacingSmall)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, NyxDimensions.spacingSmall)
    // Android places this header at the top of the screen, under the status bar, so its spacing
    // is measured from the screen's edge.
    .padding(
      .top,
      EdgeToEdge.spacing(
        fromScreenEdge: NyxDimensions.spacingSmall, safeAreaInset: topSafeAreaInset))
  }
}

/// The search box.
///
/// The query names an organisation the user is considering whistling to, so it gets the same
/// treatment as the composers: no autocorrection, no capitalisation, and no keyboards of other
/// apps while the field is on screen. iOS has no request that keeps a keyboard from learning what
/// is typed in a plain field (Android's `NoPersonalizedLearning`), as parity.md says, so it
/// refuses them (`ThirdPartyKeyboardPolicy`). The field keeps its label for VoiceOver once the
/// placeholder has gone, and the keyboard's Search key closes the keyboard.
struct DirectorySearchField: View {
  let query: String
  let onQueryChange: (String) -> Void

  @FocusState private var isFocused: Bool

  var body: some View {
    GlassTextField(
      placeholder: L10n.string(.whistlesDirectorySearchHint),
      text: Binding(get: { query }, set: { onQueryChange($0) }),
      showsSearchIcon: true,
      capitalization: .never,
      autocorrects: false,
      blocksKeyboards: true,
      submitLabel: .search,
      focus: $isFocused,
      identifier: NyxTestTags.orgDirectorySearch
    )
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.spacingSmall)
  }
}

/// The failure that owns the screen when nothing is cached.
struct DirectoryError: View {
  let state: OrgDirectoryUiState
  let onRetry: () -> Void

  var body: some View {
    if let error = state.error {
      ErrorState(
        title: L10n.string(.errorStateOrgsTitle),
        message: L10n.string(error.directoryMessageKey),
        onRetry: error.isRetryable ? onRetry : nil)
    }
  }
}

/// Nobody takes whistles: the screen says what a whistle is instead, with nothing to search or pick.
struct DirectoryEmpty: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      NyxIconView(icon: .bellSchoolOff, size: .ui(40))
        .foregroundStyle(theme.colorScheme.onBackground)
      Text(L10n.string(.whistlesDirectoryEmpty))
        .nyxTextStyleInLineBox(NyxTypography.titleLarge)
        .foregroundStyle(theme.colorScheme.onBackground)
      Text(L10n.string(.whistlesDirectoryEmptySubtitle))
        .nyxTextStyleInLineBox(NyxTypography.bodyLarge)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha))
      Text(L10n.string(.whistlesDirectoryEmptyAbout))
        .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.supportingAlpha)
        )
        .padding(.top, NyxDimensions.spacingMedium)
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(NyxDimensions.paddingXLarge)
  }
}

/// Separate from `DirectoryEmpty`: "nobody is listed" and "your filters exclude everyone" look the
/// same on screen and mean entirely different things.
struct DirectoryNoMatches: View {
  let state: OrgDirectoryUiState

  @Environment(\.nyxTheme) private var theme

  static func message(_ state: OrgDirectoryUiState) -> String {
    state.hasSearchQuery
      ? L10n.string(.whistlesDirectoryNoMatches, KotlinText.trim(state.searchQuery))
      : L10n.string(.whistlesDirectoryNoMatchesFilters)
  }

  var body: some View {
    Text(Self.message(state))
      .nyxTextStyleInLineBox(NyxTypography.bodyLarge)
      .foregroundStyle(
        theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha)
      )
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(NyxDimensions.paddingXLarge)
  }
}

private enum OrgDirectoryPreview {
  static let organizations = [
    OrgListItemUi(
      id: "org_demo_news", name: "Demo News",
      description: "An investigative desk covering public procurement.", logoUrl: nil,
      verified: true, active: true, responseTimeHint: "Usually replies within 2 days",
      kind: "media", topics: ["corruption", "public_procurement"], languages: ["en", "sr"],
      countries: ["RS"]),
    OrgListItemUi(
      id: "org_watchdog", name: "Watchdog", description: "Tracks local government spending.",
      logoUrl: nil, verified: true, active: true, responseTimeHint: nil, kind: "ngo",
      topics: ["corruption"], languages: ["sr"], countries: []),
    OrgListItemUi(
      id: "org_paused", name: "Northern Labour Bureau", description: "Workplace safety reporting.",
      logoUrl: nil, verified: false, active: false, responseTimeHint: nil,
      kind: "union", topics: ["labour"], languages: ["en", "de"], countries: ["DE", "AT"]),
  ]

  static func state(
    error: WhistleError? = nil, isRefreshing: Bool = false,
    filters: DirectoryFilters = DirectoryFilters()
  ) -> OrgDirectoryUiState {
    OrgDirectoryUiState(
      isLoading: false, isRefreshing: isRefreshing, organizations: organizations,
      visibleOrganizations: organizations,
      facets: DirectoryFacets(organizations), filters: filters, error: error)
  }
}

#Preview("OrgDirectoryScreen") {
  OrgDirectoryContent(state: OrgDirectoryPreview.state(), actions: OrgDirectoryActions())
    .nyxTheme()
}

#Preview("OrgDirectoryScreen, offline") {
  OrgDirectoryContent(
    state: OrgDirectoryPreview.state(error: .directoryUnavailable), actions: OrgDirectoryActions()
  )
  .nyxTheme()
}

#Preview("OrgDirectoryScreen, loading") {
  OrgDirectoryContent(state: OrgDirectoryUiState(), actions: OrgDirectoryActions())
    .nyxTheme()
}

#Preview("OrgDirectoryScreen, error") {
  OrgDirectoryContent(
    state: OrgDirectoryUiState(isLoading: false, error: .directoryUnavailable),
    actions: OrgDirectoryActions()
  )
  .nyxTheme()
}

#Preview("OrgDirectoryScreen, empty") {
  OrgDirectoryContent(state: OrgDirectoryUiState(isLoading: false), actions: OrgDirectoryActions())
    .nyxTheme()
}
