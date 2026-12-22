import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI
import UIKit

/// Everything the directory publishes about one organisation, plus the decision to whistle to it.
///
/// Links leave the app for the system's browser rather than a web view: a policy page rendered
/// inside Nyx would put the organisation's site inside the app's process, and a source following
/// a link should be able to see, in their own browser, exactly where it went. A link opens only
/// once the source has confirmed it (`ExternalLinkConfirmationModal`), only when it is https, and
/// through `openURL`, `UIApplication.open(_:)` by default; one that does not open fails quietly,
/// as the link is a courtesy.
///
/// The call to action calls `onStartWhistle` with the organisation's id, and the back button and
/// VoiceOver's escape gesture call `onBack`: Android's `navigate(startWhistleRoute(id))` and
/// `navigateUp()`. The screen draws its own header, so it hides the navigation bar. It keeps the
/// first view model it is given and starts it as it first appears (`OrgDetailViewModel.onAppear()`,
/// Android's `init`).
public struct OrgDetailScreen: View {
  @State private var viewModel: OrgDetailViewModel
  private let openURL: @MainActor (URL) async -> Bool
  private let onStartWhistle: (String) -> Void
  private let onBack: () -> Void

  public init(
    viewModel: OrgDetailViewModel,
    openURL: @escaping @MainActor (URL) async -> Bool = { await UIApplication.shared.open($0) },
    onStartWhistle: @escaping (String) -> Void,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.openURL = openURL
    self.onStartWhistle = onStartWhistle
    self.onBack = onBack
  }

  public var body: some View {
    OrgDetailContent(
      state: viewModel.state,
      actions: OrgDetailActions(viewModel: viewModel, openURL: openURL)
    )
    .onAppear { viewModel.onAppear() }
    .task {
      for await event in viewModel.events {
        switch event {
        case .navigateToStartWhistle(let orgId): onStartWhistle(orgId)
        case .navigateBack: onBack()
        }
      }
    }
  }
}

/// What the detail's controls call: the view model's handlers, or nothing in a preview.
@MainActor
struct OrgDetailActions {
  var onBack: () -> Void = {}
  var onRetry: () -> Void = {}
  var onStartWhistle: () -> Void = {}
  /// A link was tapped: only raises the confirmation.
  var onLinkClick: (String) -> Void = { _ in }
  var onLinkDismiss: () -> Void = {}
  /// The confirmation's Open.
  var onLinkConfirmed: (String) -> Void = { _ in }

  init() {}

  init(viewModel: OrgDetailViewModel, openURL: @escaping @MainActor (URL) async -> Bool) {
    onBack = viewModel.onBackClicked
    onRetry = viewModel.onRetry
    onStartWhistle = viewModel.onStartWhistleClicked
    onLinkClick = viewModel.onLinkClicked
    onLinkDismiss = viewModel.onLinkDismissed
    onLinkConfirmed = { link in
      viewModel.onLinkDismissed()
      ExternalLinkOpener.open(link, openURL: openURL)
    }
  }
}

/// Opens a confirmed directory link: the `onLinkConfirmed` of Android's `OrgDetailScreen`.
enum ExternalLinkOpener {
  private static let log = NyxLog(.whistles)

  /// Hands `link` to `openURL` when it is an https URL, and does nothing otherwise. A link that
  /// does not open, a malformed one or one no app takes, fails quietly: the link is a courtesy.
  /// Nothing about the link is logged.
  ///
  /// - Returns: the job that opens it, or nil when the link is not one to open.
  @MainActor
  @discardableResult
  static func open(_ link: String, openURL: @escaping @MainActor (URL) async -> Bool)
    -> Task<Void, Never>?
  {
    guard let url = ExternalLink.urlToOpen(link) else {
      log.warning("Could not open link")
      return nil
    }
    return Task { @MainActor in
      if !(await openURL(url)) {
        log.warning("Could not open link")
      }
    }
  }
}

/// Which body the detail draws under its header.
enum OrgDetailRenderPath: Hashable {
  case loading
  case error
  case content
  /// Not loading, no organisation and no error: nothing, as Android's `when` falls through.
  case nothing

  init(_ state: OrgDetailUiState) {
    if state.isLoading {
      self = .loading
    } else if state.showError {
      self = .error
    } else if state.organization != nil {
      self = .content
    } else {
      self = .nothing
    }
  }
}

/// `OrgDetailScreen` drawn from a state, so a preview can show any.
struct OrgDetailContent: View {
  let state: OrgDetailUiState
  let actions: OrgDetailActions

  @Environment(\.nyxTheme) private var theme
  /// The safe area's insets, which the top spacing is measured against.
  @State private var safeAreaInsets = EdgeInsets()

  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        BackHeader(topSafeAreaInset: safeAreaInsets.top, onBack: actions.onBack)
          .padding(.bottom, NyxDimensions.spacingSmall)

        Group {
          switch OrgDetailRenderPath(state) {
          case .loading:
            WhistleSpinner()
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          case .error:
            if let error = state.error {
              ErrorState(
                title: L10n.string(.errorStateOrgTitle),
                message: L10n.string(error.organizationMessageKey),
                onRetry: error.isRetryable ? actions.onRetry : nil)
            }
          case .content:
            if let organization = state.organization {
              DetailBody(organization: organization, onLinkClick: actions.onLinkClick)
            }
          case .nothing:
            Color.clear
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        if state.showContent {
          StartWhistleFooter(enabled: state.canStartWhistle, onClick: actions.onStartWhistle)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .background(theme.colorScheme.background.color.ignoresSafeArea())
      // The page is blurred behind the link confirmation, as behind every modal.
      .modalBlur(state.isModalVisible)

      if let url = state.pendingLinkUrl {
        ExternalLinkConfirmationModal(
          url: url,
          onConfirm: { actions.onLinkConfirmed(url) },
          onDismiss: actions.onLinkDismiss
        )
      }
    }
    .onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { safeAreaInsets = $0 }
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, actions.onBack)
  }
}

/// The back button alone at the top of the detail and the form: Android's `DetailHeader` and
/// `StartWhistleHeader`.
struct BackHeader: View {
  let topSafeAreaInset: CGFloat
  /// The small title that fades in beside the arrow once a large one has scrolled away, if the
  /// screen has one.
  var title: String?
  var showsTitle = false
  let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    ScrollTitleBar(title: title ?? "", showsTitle: showsTitle) {
      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onBack) {
        NyxIconView(
          icon: .chevronLeft, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.contentDescBack)
        )
        .foregroundStyle(theme.colorScheme.onBackground)
      }
    }
    .padding(.horizontal, NyxDimensions.spacingSmall)
    // Android places this header at the top of the screen, under the status bar, so its spacing
    // is measured from the screen's edge.
    .padding(
      .top,
      EdgeToEdge.spacing(
        fromScreenEdge: NyxDimensions.spacingSmall, safeAreaInset: topSafeAreaInset))
  }
}

/// What the detail body draws of an organisation, line by line: Android's `DetailBody` and
/// `OrganizationIdentity` decide each.
struct OrgDetailLines: Hashable {
  /// "Verified organisation" or "Not verified", stated rather than left blank.
  let verificationStatusKey: L10nKey
  let description: String?
  /// The kind's name, or nil for a kind this app has no name for.
  let kind: String?
  /// The topics this app has names for, joined with `listSeparator`.
  let topics: String?
  /// The languages by their names in the reader's locale, joined with `listSeparator`.
  let languages: String?
  /// The countries by their names in the reader's locale, joined with `listSeparator`, or
  /// "International" when the directory names none.
  let countries: String
  let responseTimeHint: String?
  /// The days a whistle is kept, when the directory published a positive number.
  let retentionDays: Int?
  let policyUrl: String?
  let website: String?

  init(_ organization: OrgDetailUi, locale: Locale = L10n.locale) {
    verificationStatusKey =
      organization.verified ? .whistlesOrgVerified : .whistlesOrgUnverified
    description = WhistleText.nonBlank(organization.description)
    kind = WhistleVocabulary.kindLabel(organization.kind)
    let topicLabels = organization.topics.compactMap(WhistleVocabulary.topicLabel)
    topics = topicLabels.isEmpty ? nil : topicLabels.joined(separator: Self.listSeparator)
    languages =
      organization.languages.isEmpty
      ? nil
      : organization.languages.map { languageDisplayName($0, locale: locale) }
        .joined(separator: Self.listSeparator)
    countries =
      organization.countries.isEmpty
      ? L10n.string(.whistlesOrgInternational)
      : organization.countries.map { countryDisplayName($0, locale: locale) }
        .joined(separator: Self.listSeparator)
    responseTimeHint = organization.responseTimeHint.flatMap(WhistleText.nonBlank)
    retentionDays = organization.retentionDays.flatMap { $0 > 0 ? $0 : nil }
    policyUrl = organization.policyUrl.flatMap(WhistleText.nonBlank)
    website = organization.website.flatMap(WhistleText.nonBlank)
  }

  /// What the topics, the language names and the country names are joined with, in every language: Android's
  /// `LIST_SEPARATOR`, a literal outside the string catalog as on Android.
  static let listSeparator = ", "
}

/// The organisation itself, scrolling.
struct DetailBody: View {
  let organization: OrgDetailUi
  let onLinkClick: (String) -> Void

  var body: some View {
    let lines = OrgDetailLines(organization)
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: NyxDimensions.spacingLarge) {
        OrganizationIdentity(organization: organization, statusKey: lines.verificationStatusKey)

        if let description = lines.description {
          DetailSection(title: L10n.string(.whistlesOrgAbout)) {
            SectionText(description, style: NyxTypography.bodyLarge)
          }
        }
        if let kind = lines.kind {
          DetailSection(title: L10n.string(.whistlesOrgKind)) {
            SectionText(kind, style: NyxTypography.bodyMedium)
          }
        }
        if let topics = lines.topics {
          DetailSection(title: L10n.string(.whistlesOrgTopics)) {
            SectionText(topics, style: NyxTypography.bodyMedium)
          }
        }
        if let languages = lines.languages {
          DetailSection(title: L10n.string(.whistlesOrgLanguages)) {
            SectionText(languages, style: NyxTypography.bodyMedium)
          }
        }
        DetailSection(title: L10n.string(.whistlesOrgCountries)) {
          SectionText(lines.countries, style: NyxTypography.bodyMedium)
        }
        if let hint = lines.responseTimeHint {
          DetailSection(title: L10n.string(.whistlesOrgResponseTime)) {
            SectionText(hint, style: NyxTypography.bodyMedium)
          }
        }
        if let days = lines.retentionDays {
          DetailSection(title: L10n.string(.whistlesOrgRetention)) {
            SectionText(
              L10n.plural(.whistlesOrgRetentionDays, count: days), style: NyxTypography.bodyMedium)
          }
        }
        if let url = lines.policyUrl {
          ExternalLinkRow(label: L10n.string(.whistlesOrgPolicyLink)) { onLinkClick(url) }
        }
        if let url = lines.website {
          ExternalLinkRow(label: L10n.string(.whistlesOrgWebsite)) { onLinkClick(url) }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.bottom, NyxDimensions.paddingLarge)
    }
  }
}

/// Logo, name, and how far the verification goes.
///
/// "Not verified" is stated rather than left blank: the absence of a badge is easy to miss, and it
/// is the difference between an organisation the directory vouched for and one it did not.
struct OrganizationIdentity: View {
  let organization: OrgDetailUi
  let statusKey: L10nKey

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let supporting = theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.supportingAlpha)
    HStack(spacing: NyxDimensions.listItemSpacing) {
      OrgLogo(
        name: organization.name, logoURL: OrgLogo.safeLogoURL(organization.logoUrl),
        size: NyxDimensions.orgLogoSizeLarge)

      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        HStack(spacing: NyxDimensions.spacingXSmall) {
          Text(organization.name)
            .nyxTextStyleInLineBox(NyxTypography.titleLarge)
            .foregroundStyle(theme.colorScheme.onBackground)
            .accessibilityAddTraits(.isHeader)
          if organization.verified {
            VerifiedBadge()
          }
        }

        Text(L10n.string(statusKey))
          .nyxTextStyleInLineBox(NyxTypography.bodySmall)
          .foregroundStyle(supporting)

        if let method = organization.verificationMethod {
          Text(L10n.string(method.labelKey))
            .nyxTextStyleInLineBox(NyxTypography.bodySmall)
            .foregroundStyle(supporting)
        }

        if let day = organization.verifiedOn {
          // Read from the app's language, so it re-resolves when the user changes it.
          Text(
            L10n.string(
              .whistlesOrgVerificationDate, formatVerificationDate(day, locale: L10n.locale))
          )
          .nyxTextStyleInLineBox(NyxTypography.bodySmall)
          .foregroundStyle(supporting)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// A heading and whatever belongs under it.
struct DetailSection<Content: View>: View {
  let title: String
  @ViewBuilder let content: () -> Content

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: NyxDimensions.textGap) {
      Text(title)
        .nyxTextStyleInLineBox(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
        .accessibilityAddTraits(.isHeader)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A section's text, at the screens' secondary alpha.
struct SectionText: View {
  let text: String
  let style: NyxTextStyle

  @Environment(\.nyxTheme) private var theme

  init(_ text: String, style: NyxTextStyle) {
    self.text = text
    self.style = style
  }

  var body: some View {
    Text(text)
      .nyxTextStyleInLineBox(style)
      .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha))
  }
}

/// A link out to the organisation's own site.
///
/// The label already says where it goes, so it doubles as the spoken hint; the glyph is
/// decorative.
struct ExternalLinkRow: View {
  let label: String
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let onSurface = theme.colorScheme.onSurface
    let shape = WhistleGlassCard.shape
    Button(action: onClick) {
      HStack(spacing: NyxDimensions.spacingMedium) {
        Text(label)
          .nyxTextStyleInLineBox(NyxTypography.titleMedium)
          .foregroundStyle(onSurface)
          .frame(maxWidth: .infinity, alignment: .leading)
        NyxIconView(icon: .externalLink, size: NyxDimensions.settingsRowTrailingIconSize)
          .foregroundStyle(onSurface.copy(alpha: WhistleDefaults.supportingAlpha))
      }
      .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
      .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.settingsRowMinHeight)
      .whistleGlassCard()
      .contentShape(shape)
    }
    .buttonStyle(NyxPressStyle(shape: AnyShape(shape)))
    .accessibilityHint(label)
  }
}

/// The call to action, and — when the organisation is closed to new whistles — the reason it is
/// not available.
///
/// The explanation is spoken as it appears, in place of a working button; without it a screen
/// reader user would find a disabled control and no account of why.
struct StartWhistleFooter: View {
  let enabled: Bool
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
      if !enabled {
        let explanation = L10n.string(.whistlesOrgInactiveExplanation)
        Text(explanation)
          .nyxTextStyleInLineBox(NyxTypography.bodySmall)
          .foregroundStyle(
            theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha)
          )
          .liveRegion(explanation, .polite)
      }

      WhistleWideButton(
        text: L10n.string(.whistlesStartCta), enabled: enabled, action: onClick
      )
      .accessibilityIdentifier(NyxTestTags.orgDetailStartWhistle)
    }
    .padding(.horizontal, NyxDimensions.bottomActionHorizontal)
    .padding(.top, NyxDimensions.sectionGap)
    .padding(.bottom, NyxDimensions.bottomActionBottom)
  }
}

/// The full-width call to action of the detail and the form: a `GlassButton` with no icon, in
/// `titleMedium`, at least `minTouchTarget` tall.
struct WhistleWideButton: View {
  let text: String
  let enabled: Bool
  let action: () -> Void

  var body: some View {
    GlassButton(
      text,
      size: .medium,
      fillsWidth: true,
      enabled: enabled,
      icon: nil,
      fitsOneLine: true,
      action: action
    )
  }
}

private enum OrgDetailPreview {
  static func organization(active: Bool = true, verified: Bool = true) -> OrgDetailUi {
    OrgDetailUi(
      id: "org_demo_news", name: "Demo News",
      description: "An investigative desk covering public procurement.", logoUrl: nil,
      verified: verified, verificationMethod: verified ? .manual : nil,
      verifiedOn: verified ? OrgVerificationDay(year: 2026, month: 8, day: 23) : nil,
      kind: "media", topics: ["corruption", "public_procurement"], languages: ["en", "sr"],
      countries: ["RS"],
      responseTimeHint: "Usually replies within 2 days", active: active,
      policyUrl: "https://example.org/policy", website: "https://example.org",
      retentionDays: 30)
  }
}

#Preview("OrgDetailScreen") {
  OrgDetailContent(
    state: OrgDetailUiState(isLoading: false, organization: OrgDetailPreview.organization()),
    actions: OrgDetailActions()
  )
  .nyxTheme()
}

#Preview("OrgDetailScreen, inactive") {
  OrgDetailContent(
    state: OrgDetailUiState(
      isLoading: false, organization: OrgDetailPreview.organization(active: false, verified: false)
    ),
    actions: OrgDetailActions()
  )
  .nyxTheme()
}

#Preview("OrgDetailScreen, link") {
  OrgDetailContent(
    state: OrgDetailUiState(
      isLoading: false, organization: OrgDetailPreview.organization(),
      pendingLinkUrl: "https://example.org/policy"),
    actions: OrgDetailActions()
  )
  .nyxTheme()
}

#Preview("OrgDetailScreen, error") {
  OrgDetailContent(
    state: OrgDetailUiState(isLoading: false, error: .orgNotListed), actions: OrgDetailActions()
  )
  .nyxTheme()
}
