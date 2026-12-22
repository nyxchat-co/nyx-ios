import Foundation

/// A directory document that has been verified and is safe to render or cache.
///
/// `rawBytes` are the exact bytes that verified, kept so the cache can persist the signed form and
/// re-verify it on the way back out instead of trusting its own disk.
public struct VerifiedDirectoryDocument: Sendable {
  public let directory: OrgDirectory
  public let rawBytes: Data

  public init(directory: OrgDirectory, rawBytes: Data) {
    self.directory = directory
    self.rawBytes = rawBytes
  }
}

/// A document that must not be rendered, cached, or used to open a whistle: nyx-android's
/// `DirectoryRejectedException`, one case per message it throws, which `description` writes.
///
/// `docs/protocols/whistles.md`, "Signed directory" rejects a failing document as a whole: there is
/// no partial acceptance, because a directory entry is the DID a source's first message gets
/// encrypted for. No case carries the offending value, which is attacker-controlled text; a field
/// is named only by the verifier's own constant.
public enum DirectoryRejectedError: Error, Equatable, Sendable, CustomStringConvertible {
  case notAJSONObject
  case noSignatureEnvelope
  case unsupportedSignatureAlgorithm
  case noKeyId
  case noSignatureValue
  case notCanonicalizable(JsonCanonicalizationError)
  case signatureDidNotVerify
  case versionNotAnInteger
  case negativeVersion
  case versionWentBackwards
  case noGeneratedAt
  case noExpiresAt
  case notATimestamp(field: String)
  case validityOutOfRange
  case expired
  case noOrgsArray
  case entryNotAnObject
  case duplicateOrganizationIds
  case noOrganizationId
  case organizationIdShape
  case noDID
  case didNotPeer2
  case noName
  case noVerificationMethod
  case logoNotMediatorRelative
  case notAWebURL(field: String)
  case notABoolean(field: String)
  case notAnArray(field: String)
  case nonStringElement(field: String)

  public var description: String {
    switch self {
    case .notAJSONObject: "Directory body is not a JSON object"
    case .noSignatureEnvelope: "Directory has no signature envelope"
    case .unsupportedSignatureAlgorithm: "Unsupported signature algorithm"
    case .noKeyId: "Signature has no key id"
    case .noSignatureValue: "Signature has no value"
    case .notCanonicalizable(let error): "Directory cannot be canonicalised: \(error.description)"
    case .signatureDidNotVerify: "Directory signature did not verify"
    case .versionNotAnInteger: "Directory version is missing or not an integer"
    case .negativeVersion: "Directory version is negative"
    case .versionWentBackwards: "Directory version went backwards"
    case .noGeneratedAt: "Directory has no generated_at"
    case .noExpiresAt: "Directory has no expires_at"
    case .notATimestamp(let field): "Field '\(field)' is not a timestamp"
    case .validityOutOfRange: "Directory validity is out of range"
    case .expired: "Directory has expired"
    case .noOrgsArray: "Directory has no orgs array"
    case .entryNotAnObject: "Directory entry is not an object"
    case .duplicateOrganizationIds: "Directory has duplicate organisation ids"
    case .noOrganizationId: "Organisation has no id"
    case .organizationIdShape: "Organisation id has the wrong shape"
    case .noDID: "Organisation has no DID"
    case .didNotPeer2: "Organisation DID is not a did:peer:2"
    case .noName: "Organisation has no name"
    case .noVerificationMethod: "Verification block has no method"
    case .logoNotMediatorRelative: "Organisation logo is not a mediator-relative path"
    case .notAWebURL(let field): "Field '\(field)' is not an http or https URL"
    case .notABoolean(let field): "Field '\(field)' is not a boolean"
    case .notAnArray(let field): "Field '\(field)' is not an array"
    case .nonStringElement(let field): "Field '\(field)' has a non-string element"
    }
  }
}

/// Turns the bytes the mediator served into a verified `OrgDirectory`, or refuses.
///
/// The order is load-bearing:
///
/// 1. parse, with the org.json port as Android parses with org.json, and read the `sig` envelope;
/// 2. canonicalise the document without `sig` (this is also where a float anywhere in the document
///    is caught, before any of its values have been looked at);
/// 3. check the Ed25519 signature against a compiled-in trust anchor;
/// 4. only then look at field shapes and build the models.
///
/// Nothing that arrives unsigned is ever inspected for meaning, so a hostile mediator cannot reach
/// the parsing of `did` or `logo_url` at all. The verifier never reads a clock: the caller says
/// what "now" is, or that expiry does not apply.
public struct SignedDirectoryVerifier: Sendable {
  private let ed25519Verifier: any Ed25519Verifying

  /// A verifier that checks every signature against the compiled-in trust anchors.
  public init() {
    self.init(ed25519Verifier: Ed25519Verifier())
  }

  /// Tests only: a stub signature check. Internal, so no code outside this module can build a
  /// verifier that skips the signature.
  init(ed25519Verifier: any Ed25519Verifying) {
    self.ed25519Verifier = ed25519Verifier
  }

  #if DEBUG
    /// Debug builds only: a verifier that checks every signature as `init()` does, against the key
    /// the shared directory fixture is signed with (`DirectoryTrustAnchors.fixtureAnchors`) and no
    /// other. The UI tests' launch hook (`UITestLaunch` in NyxAppCore) seeds the fixture with it,
    /// so the seed does not depend on the development key staying in the shipped trust anchors. A
    /// release build compiles none of it.
    public static let fixture = SignedDirectoryVerifier(
      ed25519Verifier: Ed25519Verifier(anchors: DirectoryTrustAnchors.fixtureAnchors))
  #endif

  /// Verifies `bodyBytes` and maps it to the models.
  ///
  /// - Parameters:
  ///   - mediatorOrigin: the origin every `logo_url` is resolved against; logos never load from
  ///     anywhere else (`docs/protocols/whistles.md`, "Signed directory").
  ///   - minVersion: the highest `version` this device has already verified. A verified document
  ///     that is older is a rollback attempt and is refused: the mediator could otherwise replay a
  ///     stale signed document to resurrect an organisation that has since been suspended.
  ///   - freshAt: epoch millis a fetched document must still be valid at. Nil for a document read
  ///     back from the cache, which has to survive its expiry: threads already open read the
  ///     organisation's DID from it.
  /// - Throws: `DirectoryRejectedError.expired` when `freshAt` is past `expires_at` plus the clock
  ///   skew, and the other cases on any parse, signature, rollback or shape failure.
  public func verify(
    bodyBytes: Data, mediatorOrigin: String, minVersion: Int64, freshAt: Int64?
  ) throws(DirectoryRejectedError) -> VerifiedDirectoryDocument {
    // `String(bytes, UTF_8)`: an ill-formed sequence reads as U+FFFD.
    var root: JSONObject
    do {
      root = try JSONObject(parsing: String(decoding: bodyBytes, as: UTF8.self))
    } catch {
      throw .notAJSONObject
    }

    guard let signature = root.optJSONObject(Field.sig) else { throw .noSignatureEnvelope }
    guard let algorithm = Self.string(signature, Field.alg),
      JavaText.equals(algorithm, Self.algEd25519)
    else { throw .unsupportedSignatureAlgorithm }
    guard let keyId = Self.string(signature, Field.keyId) else { throw .noKeyId }
    guard let signatureValue = Self.string(signature, Field.value) else {
      throw .noSignatureValue
    }

    // Removing `sig` is what the signer signed over; every other member survives and is read
    // below.
    root.remove(Field.sig)

    let canonical: Data
    do throws(JsonCanonicalizationError) {
      canonical = try JsonCanonicalizer.canonicalize(root)
    } catch {
      throw .notCanonicalizable(error)
    }

    guard
      ed25519Verifier.verify(keyId: keyId, message: canonical, signatureB64Url: signatureValue)
    else { throw .signatureDidNotVerify }

    return VerifiedDirectoryDocument(
      directory: try Self.parseVerified(
        root, keyId: keyId, mediatorOrigin: mediatorOrigin, minVersion: minVersion,
        freshAt: freshAt),
      rawBytes: bodyBytes
    )
  }

  private static func parseVerified(
    _ root: JSONObject, keyId: String, mediatorOrigin: String, minVersion: Int64,
    freshAt: Int64?
  ) throws(DirectoryRejectedError) -> OrgDirectory {
    guard let version = root.opt(Field.version)?.integerValue else { throw .versionNotAnInteger }
    if version < 0 { throw .negativeVersion }
    if version < minVersion { throw .versionWentBackwards }

    guard let generatedAt = string(root, Field.generatedAt) else { throw .noGeneratedAt }
    guard let generatedAtMillis = parseDirectoryTimestamp(generatedAt) else {
      throw .notATimestamp(field: Field.generatedAt)
    }
    guard let expiresAtText = string(root, Field.expiresAt) else { throw .noExpiresAt }
    guard let expiresAt = parseDirectoryTimestamp(expiresAtText) else {
      throw .notATimestamp(field: Field.expiresAt)
    }
    guard expiresAt > generatedAtMillis, expiresAt <= generatedAtMillis + maxValidityMillis else {
      throw .validityOutOfRange
    }

    guard let orgsArray = root.optJSONArray(Field.orgs) else { throw .noOrgsArray }

    var orgs: [Organization] = []
    for element in orgsArray {
      guard case .object(let entry) = element else { throw .entryNotAnObject }
      orgs.append(try parseOrganization(entry, mediatorOrigin: mediatorOrigin))
    }

    // Two entries under one id would make "re-fetch the entry before opening" ambiguous, which is
    // exactly the check that stops a suspended organisation being whistled to. Ids are ASCII by
    // `isOrganizationId`, so `String` equality is Kotlin's here.
    if Set(orgs.map(\.id)).count != orgs.count { throw .duplicateOrganizationIds }

    let directory = OrgDirectory(
      version: version, generatedAt: generatedAt, expiresAt: expiresAt, orgs: orgs, keyId: keyId)
    if let freshAt, directory.isExpired(nowMillis: freshAt) { throw .expired }
    return directory
  }

  /// The fields in Kotlin's order: the id, the DID and the name first, then the constructor's
  /// arguments as written, so a document with two faults fails on the one Android names.
  private static func parseOrganization(
    _ entry: JSONObject, mediatorOrigin: String
  ) throws(DirectoryRejectedError) -> Organization {
    guard let id = string(entry, Field.id) else { throw .noOrganizationId }
    guard isOrganizationId(id) else { throw .organizationIdShape }

    guard let did = string(entry, Field.did) else { throw .noDID }
    // Kotlin's `startsWith` compares code units; Swift's `hasPrefix` would refuse a DID whose
    // prefix ends in a combining mark.
    guard did.utf8.starts(with: didPeer2Prefix.utf8) else { throw .didNotPeer2 }

    guard let name = string(entry, Field.name), !JavaText.isKotlinBlank(name) else {
      throw .noName
    }

    let description = string(entry, Field.description) ?? ""
    let kind = string(entry, Field.kind) ?? ""
    let topics = try stringList(entry, Field.topics)
    let logoUrl: String? =
      if let path = string(entry, Field.logoUrl) {
        try resolveLogoUrl(path, mediatorOrigin: mediatorOrigin)
      } else { nil }
    let website: String? =
      if let link = string(entry, Field.website) {
        try requireWebUrl(link, field: Field.website)
      } else { nil }
    let verified = try boolean(entry, Field.verified, default: false)
    // A `verification` that is not an object reads as none, as `optJSONObject` reads it.
    let verification: OrganizationVerification? =
      if let block = entry.optJSONObject(Field.verification) {
        try parseVerification(block)
      } else { nil }
    let languages = try stringList(entry, Field.languages).map(JavaText.kotlinLowercase)
    let countries = try stringList(entry, Field.countries)
    let responseTimeHint = string(entry, Field.responseTimeHint)
    let active = try boolean(entry, Field.active, default: false)
    let policyUrl: String? =
      if let link = string(entry, Field.policyUrl) {
        try requireWebUrl(link, field: Field.policyUrl)
      } else { nil }
    // Kotlin's `Long.toInt()` keeps the low 32 bits.
    let retentionDays = entry.opt(Field.retentionDays)?.integerValue.map {
      Int(Int32(truncatingIfNeeded: $0))
    }

    return Organization(
      id: id,
      name: name,
      description: description,
      kind: kind,
      topics: topics,
      did: did,
      logoUrl: logoUrl,
      website: website,
      verified: verified,
      verification: verification,
      languages: languages,
      countries: countries,
      responseTimeHint: responseTimeHint,
      active: active,
      policyUrl: policyUrl,
      retentionDays: retentionDays
    )
  }

  private static func parseVerification(
    _ entry: JSONObject
  ) throws(DirectoryRejectedError) -> OrganizationVerification {
    guard let method = string(entry, Field.method) else { throw .noVerificationMethod }
    return OrganizationVerification(
      method: method,
      verifiedAt: string(entry, Field.verifiedAt),
      didWeb: string(entry, Field.didWeb)
    )
  }

  /// `^[a-z0-9_]{3,64}$`, matched whole: 3 to 64 ASCII lowercase letters, digits and underscores.
  /// The shape of a directory entry's `id`, and of the id `OrgDirectoryDataSource` puts in the
  /// path of a single-entry fetch.
  public static func isOrganizationId(_ id: String) -> Bool {
    (3...64).contains(id.utf16.count)
      && id.utf16.allSatisfy { unit in
        switch unit {
        case 0x61...0x7A, 0x30...0x39, 0x5F: true  // a-z 0-9 _
        default: false
        }
      }
  }

  /// Resolves a directory `logo_url` against the mediator origin.
  ///
  /// Only a host-relative path is accepted. A protocol-relative path (`//evil.example`) or an
  /// absolute URL would move the request off the pinned mediator host and turn a logo fetch into a
  /// beacon that tells a third party which organisation a device is looking at.
  private static func resolveLogoUrl(
    _ path: String, mediatorOrigin: String
  ) throws(DirectoryRejectedError) -> String {
    let units = path.utf16
    guard units.first == 0x2F, !units.starts(with: [0x2F, 0x2F]) else {  // / and //
      throw .logoNotMediatorRelative
    }
    // `mediatorOrigin.trimEnd('/')`
    var origin = Substring(mediatorOrigin).unicodeScalars
    while origin.last == "/" { origin.removeLast() }
    return String(origin) + path
  }

  /// A link the UI will hand to the system browser, restricted to `http` and `https`.
  ///
  /// `website` and `policy_url` are the only two directory values that become a tappable outbound
  /// link. Without this check a signed entry could carry `javascript:`, `file:` or a custom scheme
  /// and turn a directory listing into a way to open arbitrary handlers on the source's device.
  /// Rejecting the whole document rather than dropping the field keeps the rule consistent with
  /// every other shape violation here: a document that says something the app must not act on is
  /// not partially usable.
  ///
  /// The scheme is the text before the first `:`, lowercased as Kotlin's `lowercase()` does, so
  /// `HTTPS` passes and `httpſ` (a long s, which uppercases to `S`) does not.
  private static func requireWebUrl(
    _ value: String, field: String
  ) throws(DirectoryRejectedError) -> String {
    let scalars = value.unicodeScalars
    let scheme = scalars.firstIndex(of: ":").map { String(scalars[..<$0]) } ?? ""
    let lowered = JavaText.kotlinLowercase(scheme)
    guard JavaText.equals(lowered, schemeHttp) || JavaText.equals(lowered, schemeHttps) else {
      throw .notAWebURL(field: field)
    }
    return value
  }

  /// A member that is genuinely a non-empty JSON string, or nil.
  ///
  /// `optString` is unusable here: it turns numbers, booleans and `null` into text, so a `did` of
  /// `false` would sail through as `"false"`.
  private static func string(_ object: JSONObject, _ name: String) -> String? {
    guard let text = object.opt(name)?.stringValue, !text.isEmpty else { return nil }
    return text
  }

  /// A member that is genuinely a boolean; `default` when absent or `null`, fatal otherwise.
  private static func boolean(
    _ object: JSONObject, _ name: String, default fallback: Bool
  ) throws(DirectoryRejectedError) -> Bool {
    switch object.opt(name) {
    case .bool(let value): return value
    case nil, .null: return fallback
    default: throw .notABoolean(field: name)
    }
  }

  /// An array of non-empty strings; an absent or `null` member is an empty list, a wrong shape is
  /// fatal, an absent element (`[,"x"]`) included.
  private static func stringList(
    _ object: JSONObject, _ name: String
  ) throws(DirectoryRejectedError) -> [String] {
    let array: JSONArray
    switch object.opt(name) {
    case nil, .null: return []
    case .array(let value): array = value
    default: throw .notAnArray(field: name)
    }
    var strings: [String] = []
    for element in array {
      guard let text = element?.stringValue, !text.isEmpty else {
        throw .nonStringElement(field: name)
      }
      strings.append(text)
    }
    return strings
  }

  /// `expires_at` may lie at most this far after `generated_at`: 45 days.
  private static let maxValidityMillis: Int64 = 45 * 24 * 60 * 60 * 1_000

  private static let didPeer2Prefix = "did:peer:2"
  private static let algEd25519 = "Ed25519"
  private static let schemeHttp = "http"
  private static let schemeHttps = "https"

  /// The member names of the directory document.
  private enum Field {
    static let sig = "sig"
    static let alg = "alg"
    static let keyId = "key_id"
    static let value = "value"
    static let version = "version"
    static let generatedAt = "generated_at"
    static let expiresAt = "expires_at"
    static let orgs = "orgs"
    static let id = "id"
    static let name = "name"
    static let description = "description"
    static let kind = "kind"
    static let topics = "topics"
    static let did = "did"
    static let logoUrl = "logo_url"
    static let website = "website"
    static let verified = "verified"
    static let verification = "verification"
    static let languages = "languages"
    static let countries = "countries"
    static let responseTimeHint = "response_time_hint"
    static let active = "active"
    static let policyUrl = "policy_url"
    static let retentionDays = "retention_days"
    static let method = "method"
    static let verifiedAt = "verified_at"
    static let didWeb = "did_web"
  }
}
