/// One entry of the signed organisation directory (`docs/protocols/whistles.md`, "Signed
/// directory"): nyx-android's domain model `domain/whistle/model/Organization.kt`.
///
/// Every instance comes from a document whose Ed25519 signature verified against an embedded trust
/// anchor (`SignedDirectoryVerifier`). The type lives beside the verifier that builds it, as
/// NyxProtocol cannot import the domain; NyxDomain takes it from here.
public struct Organization: Sendable, Hashable {
  public var id: String
  public var name: String
  public var description: String
  /// One of `media`, `ngo`, `public_body`, `company`, `union`, `legal`; a newer directory may
  /// carry a key this app does not know.
  public var kind: String
  public var topics: [String]
  /// The opener DID the source addresses the `whistle-open` to.
  public var did: String
  /// Absolute logo URL on the mediator origin (the verifier resolves the directory's relative
  /// path), or nil when the organisation has no logo. Logos never load from any other host.
  public var logoUrl: String?
  public var website: String?
  public var verified: Bool
  public var verification: OrganizationVerification?
  /// BCP 47 primary language tags, lowercase, of the languages the organisation reads.
  public var languages: [String]
  /// ISO 3166-1 alpha-2 codes, uppercase; empty means international.
  public var countries: [String]
  public var responseTimeHint: String?
  /// False when the organisation is not accepting new whistles.
  public var active: Bool
  public var policyUrl: String?
  public var retentionDays: Int?

  public init(
    id: String,
    name: String,
    description: String,
    kind: String,
    topics: [String],
    did: String,
    logoUrl: String?,
    website: String?,
    verified: Bool,
    verification: OrganizationVerification?,
    languages: [String],
    countries: [String],
    responseTimeHint: String?,
    active: Bool,
    policyUrl: String?,
    retentionDays: Int?
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.kind = kind
    self.topics = topics
    self.did = did
    self.logoUrl = logoUrl
    self.website = website
    self.verified = verified
    self.verification = verification
    self.languages = languages
    self.countries = countries
    self.responseTimeHint = responseTimeHint
    self.active = active
    self.policyUrl = policyUrl
    self.retentionDays = retentionDays
  }
}

/// How an organisation was verified, as the directory publishes it.
public struct OrganizationVerification: Sendable, Hashable {
  public var method: String
  public var verifiedAt: String?
  public var didWeb: String?

  public init(method: String, verifiedAt: String?, didWeb: String?) {
    self.method = method
    self.verifiedAt = verifiedAt
    self.didWeb = didWeb
  }
}

/// A verified directory document: the full list plus what rollback protection, freshness and cache
/// revalidation need.
public struct OrgDirectory: Sendable, Hashable {
  /// How far a device clock may run ahead of the signer's before a document counts as expired: 24 h.
  static let clockSkewMillis: Int64 = 24 * 60 * 60 * 1_000

  public var version: Int64
  public var generatedAt: String
  /// Epoch millis of the signed `expires_at`.
  public var expiresAt: Int64
  public var orgs: [Organization]
  /// `sig.key_id` of the trust anchor that verified this document.
  public var keyId: String

  public init(
    version: Int64, generatedAt: String, expiresAt: Int64, orgs: [Organization], keyId: String
  ) {
    self.version = version
    self.generatedAt = generatedAt
    self.expiresAt = expiresAt
    self.orgs = orgs
    self.keyId = keyId
  }

  /// True once `nowMillis` is past `expiresAt` by more than the clock skew a device may have.
  public func isExpired(nowMillis: Int64) -> Bool {
    nowMillis > expiresAt + Self.clockSkewMillis
  }
}
