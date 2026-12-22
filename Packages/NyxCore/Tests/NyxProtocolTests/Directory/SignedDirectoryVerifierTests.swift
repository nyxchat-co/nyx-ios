import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// A stand-in for `Ed25519Verifier` that gives one answer whatever it is asked, as the Mockito mock
/// of nyx-android's tests does.
struct StubEd25519Verifier: Ed25519Verifying {
  let answer: Bool

  func verify(keyId: String, message: Data, signatureB64Url: String) -> Bool { answer }
}

/// `SignedDirectoryVerifier`'s field-shape rules: the port of nyx-android's
/// `SignedDirectoryVerifierTest`, case for case, then what the Swift port keeps on its own. Each
/// rejection names the case Android's message names.
///
/// The signature check is stubbed to pass on purpose. Verification runs first in production, so
/// with a real verifier a malformed document would be refused for its broken signature and these
/// rules would never run, which is the correct behaviour but useless coverage. Stubbing the
/// signature isolates the second line of defence: what happens if a document is genuinely signed
/// and still says something the app must not act on.
struct SignedDirectoryVerifierTests {
  static let origin = "https://mediator.example.org"
  /// The fixture's `expires_at`, 2026-09-22T08:30:00Z.
  static let fixtureExpiresAt: Int64 = 1_790_065_800_000

  let verifier = SignedDirectoryVerifier(ed25519Verifier: StubEd25519Verifier(answer: true))

  // MARK: - The happy path

  @Test("should map a verified document onto domain organisations")
  func mapsTheDocument() throws {
    let directory = try verify(DirectoryFixture.directoryBody()).directory

    #expect(directory.version == 7)
    #expect(directory.generatedAt == "2026-08-23T08:30:00Z")
    #expect(directory.keyId == (try DirectoryFixture.keyId()))
    #expect(directory.orgs.count == 2)

    let demo = try #require(directory.orgs.first)
    #expect(demo.id == "org_demo_news")
    #expect(demo.name == "Demo News \"Desk\"")
    #expect(demo.languages == ["en", "sr", "de"])
    #expect(demo.logoUrl == "\(Self.origin)/orgs/org_demo_news/logo.png")
    #expect(demo.retentionDays == 90)
    #expect(demo.verified)
    #expect(demo.active)
    #expect(demo.verification?.method == "manual")
    #expect(demo.verification?.didWeb == nil)
  }

  @Test("should keep the raw bytes that verified so the cache can re-check them")
  func keepsTheRawBytes() throws {
    let body = try DirectoryFixture.directoryBody()

    let document = try verify(body)

    #expect(document.rawBytes == Data(body.utf8))
  }

  @Test("should carry nulls through for an entry with nothing optional filled in")
  func carriesNulls() throws {
    let zero = try verify(DirectoryFixture.directoryBody()).directory.orgs[1]

    #expect(zero.id == "org_zero")
    #expect(zero.logoUrl == nil)
    #expect(zero.website == nil)
    #expect(zero.verification == nil)
    #expect(zero.retentionDays == nil)
    #expect(zero.description == "")
    #expect(!zero.active)
  }

  // MARK: - Field shapes

  @Test("should reject an organisation id that is not lowercase alphanumeric")
  func rejectsAnIdWithTheWrongCharacters() throws {
    try expectRejected(mutateFirstOrg { $0.put("id", "Org Demo News") }, .organizationIdShape)
  }

  @Test("should reject an organisation id that is too short")
  func rejectsAShortId() throws {
    try expectRejected(mutateFirstOrg { $0.put("id", "ab") }, .organizationIdShape)
  }

  @Test("an organisation id is 3 to 64 lowercase ASCII letters, digits and underscores, whole")
  func organizationIdShape() {
    for id in ["abc", "org_demo_news", "a1_", String(repeating: "z", count: 64)] {
      #expect(SignedDirectoryVerifier.isOrganizationId(id), "\(id)")
    }
    for id in [
      "", "ab", String(repeating: "z", count: 65), "Org", "org-demo", "org/../x", "org ",
      "org\n", "or\u{E9}", "ore\u{301}", "\u{FF41}bc",
    ] {
      #expect(!SignedDirectoryVerifier.isOrganizationId(id), "\(id)")
    }
  }

  @Test("should reject a DID that is not a did peer 2")
  func rejectsAnotherDIDMethod() throws {
    try expectRejected(mutateFirstOrg { $0.put("did", "did:web:evil.example") }, .didNotPeer2)
  }

  @Test("should reject a protocol-relative logo that would leave the mediator host")
  func rejectsAProtocolRelativeLogo() throws {
    // A `//host/path` logo resolves against the page scheme, not the origin, and would tell a
    // third party which organisation this device is looking at.
    try expectRejected(
      mutateFirstOrg { $0.put("logo_url", "//evil.example/logo.png") }, .logoNotMediatorRelative)
  }

  @Test("should reject an absolute logo URL on another host")
  func rejectsAnAbsoluteLogo() throws {
    try expectRejected(
      mutateFirstOrg { $0.put("logo_url", "https://evil.example/logo.png") },
      .logoNotMediatorRelative)
  }

  @Test("should reject an entry with no name")
  func rejectsANullName() throws {
    try expectRejected(mutateFirstOrg { try $0.put("name", .null) }, .noName)
  }

  @Test("should reject a field that holds the wrong JSON type")
  func rejectsTheWrongType() throws {
    // `did` as a boolean: optString would happily coerce this to the text "false"
    try expectRejected(mutateFirstOrg { $0.put("did", false) }, .noDID)
  }

  @Test("should read the kind, the topics and the countries of an entry")
  func readsKindTopicsAndCountries() throws {
    let org = try #require(
      try verify(
        mutateFirstOrg {
          $0.put("kind", "media")
          $0.put("topics", JSONArray(["corruption", "not_a_topic_yet"]))
          $0.put("countries", JSONArray(["RS", "DE"]))
        }
      ).directory.orgs.first)

    #expect(org.kind == "media")
    #expect(org.topics == ["corruption", "not_a_topic_yet"])
    #expect(org.countries == ["RS", "DE"])
  }

  @Test("should reject a topics or countries array holding something other than strings")
  func rejectsANonStringTopicOrCountry() throws {
    try expectRejected(
      mutateFirstOrg { $0.put("topics", JSONArray([7])) }, .nonStringElement(field: "topics"))
    try expectRejected(
      mutateFirstOrg { $0.put("countries", JSONArray([7])) }, .nonStringElement(field: "countries"))
  }

  @Test("should reject an active flag that is not a boolean")
  func rejectsANonBooleanActive() throws {
    try expectRejected(mutateFirstOrg { $0.put("active", "yes") }, .notABoolean(field: "active"))
  }

  @Test("should reject a document carrying a float anywhere")
  func rejectsAFloat() throws {
    // The grammar is integers only, so a float is a document this client cannot reproduce the
    // canonical bytes for - and therefore cannot honestly claim to have verified.
    try expectRejected(
      mutateFirstOrg { try $0.put("retention_days", .double(1.5)) },
      .notCanonicalizable(.nonIntegralNumber))
  }

  @Test("should reject two entries sharing one organisation id")
  func rejectsDuplicateIds() throws {
    // Given a document where refreshing "org_demo_news" before opening would be ambiguous
    var document = try DirectoryFixture.directorySigned()
    var orgs = try #require(document.optJSONArray("orgs"))
    let first = try #require(orgs.opt(0))
    orgs.put(first)
    document.put("orgs", orgs)

    try expectRejected(DirectoryFixture.text(of: document), .duplicateOrganizationIds)
  }

  @Test("should reject a document with no orgs array")
  func rejectsMissingOrgs() throws {
    var document = try DirectoryFixture.directorySigned()
    document.remove("orgs")

    try expectRejected(DirectoryFixture.text(of: document), .noOrgsArray)
  }

  @Test("should reject a document whose version is not an integer")
  func rejectsANonIntegerVersion() throws {
    var document = try DirectoryFixture.directorySigned()
    document.put("version", "seven")

    try expectRejected(DirectoryFixture.text(of: document), .versionNotAnInteger)
  }

  @Test("should reject a website that is not an http or https URL")
  func rejectsAJavascriptWebsite() throws {
    // `website` becomes a tappable outbound link, so a scheme the system resolves to an arbitrary
    // handler turns a directory listing into a launcher.
    try expectRejected(
      mutateFirstOrg { $0.put("website", "javascript:alert(1)") }, .notAWebURL(field: "website"))
  }

  @Test(
    "should reject a link that is not an http or https URL",
    arguments: [
      ("policy_url", "intent://evil#Intent;scheme=x;end"),
      ("website", "file:///data/data/com.nyx.nyxchat/databases"),
      ("website", "example.org/news"),
    ])
  func rejectsANonWebLink(field: String, link: String) throws {
    try expectRejected(mutateFirstOrg { $0.put(field, link) }, .notAWebURL(field: field))
  }

  @Test("should accept http and https links whatever their case")
  func acceptsWebLinksInAnyCase() throws {
    let document = try verify(mutateFirstOrg { $0.put("website", "HTTPS://example.org/news") })

    // Then the scheme comparison is case-insensitive, as schemes are
    #expect(document.directory.orgs.first?.website == "HTTPS://example.org/news")
  }

  // MARK: - Rollback

  @Test("should reject a verified document older than the highest version already seen")
  func rejectsARollback() throws {
    let body = Data(try DirectoryFixture.directoryBody().utf8)

    #expect(throws: DirectoryRejectedError.versionWentBackwards) {
      try verifier.verify(bodyBytes: body, mediatorOrigin: Self.origin, minVersion: 8, freshAt: nil)
    }
  }

  // A revalidation returns the version already seen, so only an older one is a rollback
  @Test(
    "should accept a verified document newer than, or at exactly, the version already seen",
    arguments: [6, 7])
  func acceptsAVersionNotBehind(minVersion: Int64) throws {
    let body = Data(try DirectoryFixture.directoryBody().utf8)

    let document = try verifier.verify(
      bodyBytes: body, mediatorOrigin: Self.origin, minVersion: minVersion, freshAt: nil)

    #expect(document.directory.version == 7)
  }

  // MARK: - Freshness

  @Test("should refuse a document one millisecond after expires_at plus the 24 hour skew")
  func refusesAnExpiredDocument() throws {
    let body = Data(try DirectoryFixture.directoryBody().utf8)
    let lastFresh = Self.fixtureExpiresAt + OrgDirectory.clockSkewMillis

    let document = try verifier.verify(
      bodyBytes: body, mediatorOrigin: Self.origin, minVersion: 0, freshAt: lastFresh)

    #expect(document.directory.version == 7)
    #expect(throws: DirectoryRejectedError.expired) {
      try verifier.verify(
        bodyBytes: body, mediatorOrigin: Self.origin, minVersion: 0, freshAt: lastFresh + 1)
    }
  }

  @Test("should accept an expired document that is read back from the cache")
  func acceptsAnExpiredDocumentWithoutFreshAt() throws {
    let document = try verify(DirectoryFixture.directoryBody())

    let pastSkew = Self.fixtureExpiresAt + OrgDirectory.clockSkewMillis + 1
    #expect(document.directory.isExpired(nowMillis: pastSkew))
  }

  @Test("should accept a validity of exactly 45 days")
  func acceptsTheLongestValidity() throws {
    let body = timestampedBody(
      generatedAt: "2026-08-23T08:30:00Z", expiresAt: "2026-10-07T08:30:00Z", orgs: "[]")

    #expect(try verify(body).directory.expiresAt == 1_791_361_800_000)
  }

  // MARK: - Signature envelope

  @Test("should reject a document whose signature does not verify")
  func rejectsABadSignature() throws {
    // Given a verifier that says no, whatever the shape of the document
    let rejecting = SignedDirectoryVerifier(ed25519Verifier: StubEd25519Verifier(answer: false))
    let body = Data(try DirectoryFixture.directoryBody().utf8)

    #expect(throws: DirectoryRejectedError.signatureDidNotVerify) {
      try rejecting.verify(
        bodyBytes: body, mediatorOrigin: Self.origin, minVersion: 0, freshAt: nil)
    }
  }

  @Test("should reject a signature envelope with no key id")
  func rejectsAMissingKeyId() throws {
    var document = try DirectoryFixture.directorySigned()
    var signature = try #require(document.optJSONObject("sig"))
    signature.remove("key_id")
    document.put("sig", signature)

    try expectRejected(DirectoryFixture.text(of: document), .noKeyId)
  }

  // MARK: - What the Swift port keeps on its own

  @Test("verifies the fixture documents end to end against the compiled-in anchor")
  func verifiesEndToEnd() throws {
    // org.json's text of the document, `\/` and all, canonicalised and checked with CryptoKit
    let real = SignedDirectoryVerifier()

    let directory = try real.verify(
      bodyBytes: Data(try DirectoryFixture.directoryBody().utf8), mediatorOrigin: Self.origin,
      minVersion: 0, freshAt: nil)
    let entry = try real.verify(
      bodyBytes: Data(try DirectoryFixture.entryBody().utf8), mediatorOrigin: Self.origin,
      minVersion: 0, freshAt: nil)

    #expect(directory.directory.orgs.map(\.id) == ["org_demo_news", "org_zero"])
    #expect(entry.directory.orgs.map(\.id) == ["org_demo_news"])
    #expect(entry.directory.orgs.first == directory.directory.orgs.first)
  }

  @Test("rejects a signed document with any member changed, end to end")
  func rejectsATamperedDocumentEndToEnd() throws {
    let tampered = try mutateFirstOrg { $0.put("did", "did:peer:2.Ez6LSattacker") }

    #expect(throws: DirectoryRejectedError.signatureDidNotVerify) {
      try SignedDirectoryVerifier().verify(
        bodyBytes: Data(tampered.utf8), mediatorOrigin: Self.origin, minVersion: 0, freshAt: nil)
    }
  }

  @Test(
    "names each envelope fault as Android does",
    arguments: [
      (#"[1]"#, DirectoryRejectedError.notAJSONObject),
      ("", .notAJSONObject),
      (#"{"version":7}"#, .noSignatureEnvelope),
      (#"{"sig":"x"}"#, .noSignatureEnvelope),
      (#"{"sig":{"alg":"ed25519","key_id":"k","value":"v"}}"#, .unsupportedSignatureAlgorithm),
      (#"{"sig":{"key_id":"k","value":"v"}}"#, .unsupportedSignatureAlgorithm),
      (#"{"sig":{"alg":"Ed25519","key_id":"","value":"v"}}"#, .noKeyId),
      (#"{"sig":{"alg":"Ed25519","key_id":"k","value":7}}"#, .noSignatureValue),
      (#"{"sig":{"alg":"Ed25519","key_id":"k","value":"v"}}"#, .versionNotAnInteger),
      (#"{"version":-1,"sig":{"alg":"Ed25519","key_id":"k","value":"v"}}"#, .negativeVersion),
      (#"{"version":1,"sig":{"alg":"Ed25519","key_id":"k","value":"v"}}"#, .noGeneratedAt),
      (
        timestampedBody(generatedAt: "t", expiresAt: "2026-09-22T08:30:00Z"),
        .notATimestamp(field: "generated_at")
      ),
      (timestampedBody(expiresAt: nil), .noExpiresAt),
      (
        timestampedBody(generatedAt: "2026-08-23T08:30:00Z", expiresAt: "2026-09-22T08:30:00.000Z"),
        .notATimestamp(field: "expires_at")
      ),
      (
        timestampedBody(generatedAt: "2026-08-23T08:30:00Z", expiresAt: "2026-08-23T08:30:00Z"),
        .validityOutOfRange
      ),
      (
        timestampedBody(generatedAt: "2026-08-23T08:30:00Z", expiresAt: "2026-08-23T08:29:59Z"),
        .validityOutOfRange
      ),
      (
        timestampedBody(generatedAt: "2026-08-23T08:30:00Z", expiresAt: "2026-10-07T08:30:01Z"),
        .validityOutOfRange
      ),
      (timestampedBody(orgs: "[1]"), .entryNotAnObject),
      (timestampedBody(orgs: "[,]"), .entryNotAnObject),
    ]
  )
  func namesEnvelopeFaults(body: String, error: DirectoryRejectedError) {
    #expect(throws: error) {
      try verifier.verify(
        bodyBytes: Data(body.utf8), mediatorOrigin: Self.origin, minVersion: 0, freshAt: nil)
    }
  }

  @Test("writes Android's message for each rejection, with no value from the document")
  func writesAndroidsMessages() {
    #expect(
      DirectoryRejectedError.notCanonicalizable(.nonIntegralNumber).description
        == "Directory cannot be canonicalised: Non-integral number in a document that allows integers only"
    )
    #expect(
      DirectoryRejectedError.notAWebURL(field: "website").description
        == "Field 'website' is not an http or https URL")
    #expect(
      DirectoryRejectedError.nonStringElement(field: "languages").description
        == "Field 'languages' has a non-string element")
  }

  @Test("checks the id, the DID and the name before the other fields, as Android does")
  func checksFieldsInAndroidsOrder() throws {
    // An entry with a bad website and no name fails on the name, which Kotlin reads first
    let body = try mutateFirstOrg { entry in
      entry.put("website", "javascript:alert(1)")
      entry.remove("name")
    }

    try expectRejected(body, .noName)
  }

  @Test("matches the did:peer:2 prefix by code units, as Kotlin's startsWith does")
  func matchesTheDIDPrefixByCodeUnits() throws {
    // Swift's hasPrefix would refuse "2" followed by a combining acute, which forms one Character
    let did = "did:peer:2\u{301}.Ez6LSexample"

    let document = try verify(mutateFirstOrg { $0.put("did", did) })

    #expect(document.directory.orgs.first?.did.utf8.elementsEqual(did.utf8) == true)
  }

  @Test("refuses a name that is Kotlin-blank and an id with a trailing newline")
  func refusesBlankNamesAndPaddedIds() throws {
    try expectRejected(mutateFirstOrg { $0.put("name", " \u{A0}\u{3000}\t") }, .noName)
    try expectRejected(mutateFirstOrg { $0.put("id", "org_demo_news\n") }, .organizationIdShape)
    try expectRejected(
      mutateFirstOrg { $0.put("id", String(repeating: "a", count: 65)) }, .organizationIdShape)
    #expect(
      try verify(mutateFirstOrg { $0.put("id", String(repeating: "a", count: 64)) }).directory
        .orgs.first?.id.count == 64)
  }

  @Test("lowercases languages as Kotlin's lowercase() does on Android")
  func lowercasesLanguages() throws {
    let document = try verify(mutateFirstOrg { $0.put("languages", JSONArray(["EN", "ΟΔΟΣ"])) })

    // Kotlin writes the final sigma, where Swift's lowercased() writes σ
    let languages = try #require(document.directory.orgs.first?.languages)
    #expect(languages.map { Array($0.utf8) } == [Array("en".utf8), Array("οδος".utf8)])
  }

  @Test("refuses an http scheme spelled with a long s, which lowercase() leaves as it is")
  func refusesALongS() throws {
    // `equalsIgnoreCase` would take "httpſ" for "https"; Kotlin's lowercase() does not
    try expectRejected(
      mutateFirstOrg { $0.put("website", "httpſ://example.org") }, .notAWebURL(field: "website"))
  }

  @Test("keeps the low 32 bits of retention_days, as Kotlin's toInt() does")
  func truncatesRetentionDays() throws {
    let wrapped = try verify(mutateFirstOrg { $0["retention_days"] = 4_294_967_386 })
    let negative = try verify(mutateFirstOrg { $0["retention_days"] = 2_147_483_648 })

    #expect(wrapped.directory.orgs.first?.retentionDays == 90)
    #expect(negative.directory.orgs.first?.retentionDays == -2_147_483_648)
  }

  @Test("reads a verification that is not an object as none, and a list member's shape strictly")
  func readsOptionalShapes() throws {
    let document = try verify(mutateFirstOrg { $0.put("verification", "manual") })

    #expect(document.directory.orgs.first?.verification == nil)
    try expectRejected(
      mutateFirstOrg { try $0.put("verification", ["verified_at": "2026-08-01T00:00:00Z"]) },
      .noVerificationMethod)
    try expectRejected(
      mutateFirstOrg { $0.put("languages", "en") }, .notAnArray(field: "languages"))
    try expectRejected(
      mutateFirstOrg { $0.put("languages", JSONArray([""])) },
      .nonStringElement(field: "languages"))
    try expectRejected(
      mutateFirstOrg { $0.put("verified", "true") }, .notABoolean(field: "verified"))
  }

  @Test("resolves a logo against the origin without its trailing slashes")
  func resolvesLogos() throws {
    let body = Data(try DirectoryFixture.directoryBody().utf8)

    let document = try verifier.verify(
      bodyBytes: body, mediatorOrigin: Self.origin + "//", minVersion: 0, freshAt: nil)

    #expect(document.directory.orgs.first?.logoUrl == "\(Self.origin)/orgs/org_demo_news/logo.png")
  }

  // MARK: - Helpers

  private func verify(_ body: String) throws -> VerifiedDirectoryDocument {
    try verifier.verify(
      bodyBytes: Data(body.utf8), mediatorOrigin: Self.origin, minVersion: 0, freshAt: nil)
  }

  private func expectRejected(
    _ body: String, _ error: DirectoryRejectedError,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    #expect(throws: error, sourceLocation: sourceLocation) { try verify(body) }
  }

  /// The fixture's signed document, with its first organisation changed by `mutate`, as org.json's
  /// text.
  private func mutateFirstOrg(_ mutate: (inout JSONObject) throws -> Void) throws -> String {
    try DirectoryFixture.directoryBody(mutatingFirstOrg: mutate)
  }
}

/// A document with the two timestamps (a member left nil is left out), under the version and
/// signature envelope the other bodies of the table have.
private func timestampedBody(
  generatedAt: String? = "2026-08-23T08:30:00Z", expiresAt: String? = "2026-09-22T08:30:00Z",
  orgs: String = "[]"
) -> String {
  let members: [String?] = [
    #""version":1"#,
    generatedAt.map { #""generated_at":"\#($0)""# },
    expiresAt.map { #""expires_at":"\#($0)""# },
    #""orgs":\#(orgs)"#,
    #""sig":{"alg":"Ed25519","key_id":"k","value":"v"}"#,
  ]
  return "{" + members.compactMap { $0 }.joined(separator: ",") + "}"
}
