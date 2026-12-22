import NyxProtocol

/// Everything the organisation detail screen draws.
///
/// A UI mirror of `Organization`, as `OrgListItemUi` is, which flattens the nested
/// `OrganizationVerification` into the two fields the screen renders.
public struct OrgDetailUi: Sendable, Hashable {
  public var id: String
  public var name: String
  public var description: String
  public var logoUrl: String?
  public var verified: Bool
  /// How the directory verified the organisation, mapped onto a label the screen can explain. Nil
  /// for an unverified organisation or one whose entry names no method.
  public var verificationMethod: OrgVerificationMethod?
  /// Calendar day of the verification, in the offset the directory published. Nil for an
  /// unverified organisation or a date the directory published in an unreadable form.
  public var verifiedOn: OrgVerificationDay?
  public var kind: String
  public var topics: [String]
  public var languages: [String]
  public var countries: [String]
  public var responseTimeHint: String?
  public var active: Bool
  /// https-only; see `init(_:)`. Nil when the entry published nothing usable.
  public var policyUrl: String?
  /// https-only; see `init(_:)`.
  public var website: String?
  public var retentionDays: Int?

  public init(
    id: String,
    name: String,
    description: String,
    logoUrl: String?,
    verified: Bool,
    verificationMethod: OrgVerificationMethod?,
    verifiedOn: OrgVerificationDay?,
    kind: String,
    topics: [String],
    languages: [String],
    countries: [String],
    responseTimeHint: String?,
    active: Bool,
    policyUrl: String?,
    website: String?,
    retentionDays: Int?
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.logoUrl = logoUrl
    self.verified = verified
    self.verificationMethod = verificationMethod
    self.verifiedOn = verifiedOn
    self.kind = kind
    self.topics = topics
    self.languages = languages
    self.countries = countries
    self.responseTimeHint = responseTimeHint
    self.active = active
    self.policyUrl = policyUrl
    self.website = website
    self.retentionDays = retentionDays
  }

  /// Maps a verified directory entry onto the detail model: `Organization.toDetailUi()`.
  ///
  /// Links are dropped unless they are https. The directory schema admits plain http, and a row
  /// the screen draws but the view model then refuses to open is a dead control — the user taps
  /// it, nothing happens, and there is nothing to explain that. Dropping it here means the only
  /// links rendered are links that will open.
  public init(_ organization: Organization) {
    // Verification details accompany a verified entry only, so the method line always agrees
    // with the badge. The directory records a method independently of `verified`.
    let shownVerification = organization.verified ? organization.verification : nil

    self.init(
      id: organization.id,
      name: organization.name,
      description: organization.description,
      logoUrl: organization.logoUrl,
      verified: organization.verified,
      verificationMethod: verificationMethodOf(shownVerification?.method),
      verifiedOn: parseVerificationDate(shownVerification?.verifiedAt),
      kind: organization.kind,
      topics: organization.topics,
      languages: organization.languages,
      countries: organization.countries,
      responseTimeHint: organization.responseTimeHint,
      active: organization.active,
      policyUrl: organization.policyUrl.flatMap(ExternalLink.httpsOnly),
      website: organization.website.flatMap(ExternalLink.httpsOnly),
      retentionDays: organization.retentionDays
    )
  }
}

/// State of the organisation detail screen.
///
/// Four render paths: loading, the organisation, the load failure, and — inside the success path
/// — the disabled call to action for an organisation that is not accepting whistles. There is no
/// empty state: the screen is always addressed by a concrete organisation id, so "nothing to
/// show" is a failure rather than an emptiness.
public struct OrgDetailUiState: Sendable, Hashable {
  public var isLoading: Bool
  public var organization: OrgDetailUi?
  public var error: WhistleError?
  /// A policy or website link the user tapped and has not yet confirmed.
  ///
  /// Held rather than opened, because following it leaves the app and gives the organisation's
  /// own server the source's IP address. Non-nil means the confirmation is on screen.
  public var pendingLinkUrl: String?

  public init(
    isLoading: Bool = true,
    organization: OrgDetailUi? = nil,
    error: WhistleError? = nil,
    pendingLinkUrl: String? = nil
  ) {
    self.isLoading = isLoading
    self.organization = organization
    self.error = error
    self.pendingLinkUrl = pendingLinkUrl
  }

  public var showContent: Bool { !isLoading && organization != nil }

  /// The link confirmation is on screen, which the page is blurred behind.
  public var isModalVisible: Bool { pendingLinkUrl != nil }

  public var showError: Bool { !isLoading && organization == nil && error != nil }

  /// The call to action is live only for an organisation that is currently taking whistles.
  public var canStartWhistle: Bool { organization?.active == true }
}
