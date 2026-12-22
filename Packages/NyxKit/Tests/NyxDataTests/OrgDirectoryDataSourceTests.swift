import Foundation
import NyxFixtures
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `OrgDirectoryDataSource` against a local HTTPS server standing in for the onion service, with the
/// real verifier and the fixture signed under the shipped trust anchor: what the app will and will
/// not accept from the mediator. The port of nyx-android's `OrgDirectoryDataSourceTest`, case for
/// case, with the paths and headers it asks with and a cancelled caller.
///
/// The mediator is not trusted here. Every case below is something a compromised or buggy mediator
/// could send, and the assertion is always the same shape: a document that does not verify produces
/// no organisations at all, because a forged entry is a forged DID for a source's first message.
///
/// The server presents a certificate made for this run (`TestTls`), which the transport's session
/// trusts as its only anchor; Android's test hands the data source a plain `OkHttpClient` against an
/// HTTP `MockWebServer`.
@Suite(.timeLimit(.minutes(1)))
final class OrgDirectoryDataSourceTests: Sendable {
  private static let etag = "\"sha256:2b1c0f\""

  private let tls: TestTls
  private let server: LoopbackHTTPServer
  private let session: URLSession
  private let transport: LocalDirectoryTransport
  private let logs = RecordingLogSink()
  /// Reads the fixture's `generated_at`, 2026-08-23T08:30:00Z, a month before its `expires_at`.
  private let clock = ManualClock(wallMillis: 1_787_473_800_000)

  init() throws {
    tls = try TestTls.localhost()
    server = try LoopbackHTTPServer(tls: tls)
    session = tls.trustingSession(configuration: .ephemeral, followsRedirects: false)
    transport = LocalDirectoryTransport(base: { [server] in server.origin }, session: session)
  }

  deinit {
    server.stop()
    session.invalidateAndCancel()
  }

  private var origin: String { server.origin }

  /// The data source over the transport, against the started server.
  private func dataSource() async throws -> OrgDirectoryDataSource {
    try await server.start()
    return OrgDirectoryDataSource(
      transport: transport, verifier: SignedDirectoryVerifier(),
      originConfig: MediatorOriginConfig(origin: origin), clock: clock, log: logs.log(.whistles))
  }

  private func respond(
    _ code: Int, headers: [(name: String, value: String)] = [], body: String = "",
    _ configure: (inout LoopbackHTTPServer.Response) -> Void = { _ in }
  ) {
    var response = LoopbackHTTPServer.Response(code, headers: headers, body: Array(body.utf8))
    configure(&response)
    server.enqueue(response)
  }

  // MARK: The happy path

  @Test("should return a verified directory when the signature checks out")
  func returnsVerifiedDirectory() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(200, headers: [("ETag", Self.etag)], body: try DirectoryFixture.directoryBody())

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    guard case .fetched(let document, let etag) = try #require(result.successValue) else {
      Issue.record("Expected a fetched document, got \(result)")
      return
    }
    #expect(etag == Self.etag)
    #expect(document.directory.version == 7)
    #expect(document.directory.orgs.map(\.id) == ["org_demo_news", "org_zero"])
    #expect(document.directory.keyId == (try DirectoryFixture.keyId()))
  }

  @Test("should resolve a relative logo path against the mediator origin")
  func resolvesLogo() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(200, body: try DirectoryFixture.directoryBody())

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then the URL is absolute and on the pinned host, never on the organisation's own domain
    guard case .fetched(let document, _) = try #require(result.successValue) else {
      Issue.record("Expected a fetched document, got \(result)")
      return
    }
    let orgs = document.directory.orgs
    #expect(orgs[0].logoUrl == "\(origin)/orgs/org_demo_news/logo.png")
    #expect(orgs[1].logoUrl == nil)
  }

  @Test("should send If-None-Match when it has an ETag")
  func sendsIfNoneMatch() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(304)

    // When
    _ = await dataSource.fetchDirectory(etag: Self.etag, minVersion: 0)

    // Then
    let recorded = try await server.takeRequest()
    #expect(recorded.header("If-None-Match") == Self.etag)
    #expect(recorded.path == "/orgs")
  }

  @Test("should report not modified so the caller keeps its cache")
  func reportsNotModified() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(304)

    // When
    let result = await dataSource.fetchDirectory(etag: Self.etag, minVersion: 0)

    // Then
    guard case .notModified = try #require(result.successValue) else {
      Issue.record("Expected not modified, got \(result)")
      return
    }
  }

  // MARK: Rejections

  @Test("should refuse a list and an entry past their expiry as expired, not as forged")
  func rejectsExpiredDocuments() async throws {
    let dataSource = try await dataSource()
    respond(200, body: try DirectoryFixture.directoryBody())
    respond(200, body: try DirectoryFixture.entryBody())
    // A second past `expires_at` plus the 24 hours of clock skew
    clock.setWall(Date(timeIntervalSince1970: 1_790_065_800 + 24 * 60 * 60 + 1))

    let list = await dataSource.fetchDirectory(etag: nil, minVersion: 0)
    let entry = await dataSource.fetchOrganization("org_demo_news", minVersion: 0)

    #expect(list.appError?.kind == .directoryExpired)
    #expect(entry.appError?.kind == .directoryExpired)
  }

  @Test("should reject a document whose signature does not match the body")
  func rejectsTamperedBody() async throws {
    let dataSource = try await dataSource()
    // Given a document with one character of the description changed after signing
    let tampered = try DirectoryFixture.directoryBody {
      $0.put("description", "Edited after signing")
    }
    respond(200, body: tampered)

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
  }

  @Test("should reject a document signed under a key id this build does not trust")
  func rejectsUntrustedKeyId() async throws {
    let dataSource = try await dataSource()
    // Given a valid signature relabelled with somebody else's key id
    let relabelled = try signedDocument { $0.put("key_id", "nyx-dir-attacker-2026") }
    respond(200, body: relabelled)

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
  }

  @Test("should reject a document that names an algorithm other than Ed25519")
  func rejectsOtherAlgorithm() async throws {
    let dataSource = try await dataSource()
    // Given
    let downgraded = try signedDocument { $0.put("alg", "none") }
    respond(200, body: downgraded)

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
  }

  @Test("should reject a document with no signature envelope at all")
  func rejectsUnsigned() async throws {
    let dataSource = try await dataSource()
    // Given
    var unsigned = try DirectoryFixture.directorySigned()
    _ = unsigned.remove("sig")
    respond(200, body: try DirectoryFixture.text(of: unsigned))

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
  }

  @Test("should reject a body that is not JSON")
  func rejectsNonJSON() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(200, body: "<html>gateway error</html>")

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
  }

  @Test("should reject a verified document whose version went backwards")
  func rejectsRollback() async throws {
    let dataSource = try await dataSource()
    // Given the genuine, correctly signed document replayed at a device that has already seen a
    // newer one: this is how a suspended organisation gets resurrected
    respond(200, body: try DirectoryFixture.directoryBody())

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 8)

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
  }

  @Test("should accept a verified document at exactly the version already seen")
  func acceptsSameVersion() async throws {
    let dataSource = try await dataSource()
    // Given a revalidation that returns the same version rather than a newer one
    respond(200, body: try DirectoryFixture.directoryBody())

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 7)

    // Then
    #expect(result.successValue != nil)
  }

  @Test("should map a server error onto directory unavailable")
  func mapsServerError() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(503)

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then a retryable failure, distinct from a document that did not verify
    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.message == "Directory request failed with status 503")
  }

  @Test("should map a transport failure onto directory unavailable")
  func mapsTransportFailure() async throws {
    let dataSource = try await dataSource()
    // Given a server that is not there any more
    server.stop()

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.message == "Could not reach the organisation directory")
    #expect(result.appError?.cause is URLError)
  }

  // MARK: Single entry

  @Test("should return the single verified entry for a known organisation")
  func returnsSingleEntry() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(200, body: try DirectoryFixture.entryBody())

    // When
    let result = await dataSource.fetchOrganization("org_demo_news", minVersion: 0)

    // Then
    let organization = try #require(result.successValue)
    #expect(organization.id == "org_demo_news")
    #expect(organization.active)

    let recorded = try await server.takeRequest()
    #expect(recorded.path == "/orgs/org_demo_news")
  }

  @Test("should reject a single-entry document that answers with a different organisation")
  func rejectsDifferentOrganisation() async throws {
    let dataSource = try await dataSource()
    // Given the genuine entry document, requested under a different id
    respond(200, body: try DirectoryFixture.entryBody())

    // When
    let result = await dataSource.fetchOrganization("org_zero", minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
    #expect(result.appError?.message == "Single-entry document is for a different organisation")
  }

  @Test("should map an unknown organisation onto directory unavailable")
  func mapsUnknownOrganisation() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(404)

    // When
    let result = await dataSource.fetchOrganization("org_missing", minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.message == "Directory entry does not exist")
  }

  @Test("should refuse an organisation id that could escape the orgs path")
  func refusesEscapingId() async throws {
    let dataSource = try await dataSource()

    // When: never reaches the network
    let result = await dataSource.fetchOrganization("../admin/orgs", minVersion: 0)

    // Then
    #expect(result.appError?.kind == .validationError)
    #expect(server.requestCount == 0)
  }

  // MARK: Body size cap

  @Test("should refuse a response larger than the size cap")
  func refusesOversized() async throws {
    let dataSource = try await dataSource()
    // Given a body well past 2 MiB. A directory this size is not a directory; without the cap a
    // hostile or misconfigured host could answer with an endless stream and run the process out of
    // memory.
    respond(200, body: String(repeating: "x", count: 3 * 1_024 * 1_024))

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then a transport-shaped failure, not a signature one: nothing was verified
    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.message == "Directory response is too large")
  }

  @Test("should refuse an oversized response that declares no length")
  func refusesOversizedChunked() async throws {
    let dataSource = try await dataSource()
    // Given a chunked body, which arrives with no Content-Length at all. This is the case the
    // cheap header check cannot see and the bounded read has to catch on its own, and it is also
    // the shape a host would use to stream at the client indefinitely.
    respond(200, body: String(repeating: "x", count: 3 * 1_024 * 1_024)) {
      $0.chunkBytes = 64 * 1_024
    }

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.message == "Directory response is too large")
  }

  @Test("should accept a normal-sized document")
  func acceptsNormalSize() async throws {
    let dataSource = try await dataSource()
    // Given the real fixture, comfortably under the cap
    respond(200, body: try DirectoryFixture.directoryBody())

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.successValue != nil)
  }

  // MARK: Unconfigured origin

  @Test("should report the directory unavailable when no mediator origin was resolved")
  func reportsUnconfiguredOrigin() async throws {
    // Given a build whose WebSocket URL could not be parsed into an origin
    let unconfigured = OrgDirectoryDataSource(
      transport: transport, verifier: SignedDirectoryVerifier(),
      originConfig: MediatorOriginConfig(origin: nil), clock: clock, log: logs.log(.whistles))

    // When
    let list = await unconfigured.fetchDirectory(etag: nil, minVersion: 0)
    let entry = await unconfigured.fetchOrganization("org_demo_news", minVersion: 0)

    // Then it degrades to a handled state instead of failing the app's graph
    #expect(list.appError?.kind == .directoryUnavailable)
    #expect(entry.appError?.kind == .directoryUnavailable)
    #expect(list.appError?.message == "Mediator origin is not configured")
  }

  // MARK: Conditional requests

  @Test("should refuse a 304 answer to a request that asked no question")
  func refusesUnconditional304() async throws {
    let dataSource = try await dataSource()
    // Given a mediator answering the unconditional single-entry fetch with "not modified".
    // Treating that as a cache hit would hand an empty body to the verifier.
    respond(304)

    // When
    let result = await dataSource.fetchOrganization("org_demo_news", minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.message == "Directory answered 304 to an unconditional request")
  }

  @Test("should send no If-None-Match on the pre-open entry fetch")
  func sendsNoIfNoneMatchForEntry() async throws {
    let dataSource = try await dataSource()
    // Given
    respond(200, body: try DirectoryFixture.entryBody())

    // When
    _ = await dataSource.fetchOrganization("org_demo_news", minVersion: 0)

    // Then this call exists to learn whether the entry changed; revalidating would answer the
    // wrong question
    let recorded = try await server.takeRequest()
    #expect(recorded.header("If-None-Match") == nil)
  }

  // MARK: Body mutation

  @Test("should refuse a document whose body was edited after signing")
  func refusesEditedBody() async throws {
    let dataSource = try await dataSource()
    // Given a logo URL redirected to another host after the signature was produced. The signature
    // check catches it before any field is even looked at, which is the point: shape validation
    // never runs on bytes that did not verify.
    let edited = try DirectoryFixture.directoryBody {
      $0.put("logo_url", "//evil.example/logo.png")
    }
    respond(200, body: edited)

    // When
    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    // Then
    #expect(result.appError?.kind == .directorySignatureInvalid)
  }

  // MARK: iOS only

  @Test(
    "a redirect is not followed: the 302 maps onto directory unavailable and nothing else is asked")
  func refusesRedirect() async throws {
    // Plain HTTP; the redirect names `localhost`, which reaches the same server under another host
    // name, so a followed redirect would show up as a second request.
    let plain = try LoopbackHTTPServer()
    defer { plain.stop() }
    try await plain.start()
    let dataSource = OrgDirectoryDataSource(
      transport: LocalDirectoryTransport(base: { plain.origin }),
      originConfig: MediatorOriginConfig(origin: plain.origin), clock: clock)
    plain.enqueue(
      LoopbackHTTPServer.Response(
        302, headers: [("Location", "http://localhost:\(plain.portNumber)/orgs")]))
    plain.enqueue(
      LoopbackHTTPServer.Response(200, body: Array(try DirectoryFixture.directoryBody().utf8)))

    let result = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.message == "Directory request failed with status 302")
    #expect(try await plain.takeRequest().path == "/orgs")
    #expect(plain.requestCount == 1)
  }

  @Test(
    "the list and an entry are asked for by path, with If-None-Match only when asked to revalidate")
  func pathsAndHeaders() async throws {
    let dataSource = try await dataSource()
    respond(200, body: try DirectoryFixture.directoryBody())
    respond(200, body: try DirectoryFixture.entryBody())

    _ = await dataSource.fetchDirectory(etag: Self.etag, minVersion: 0)
    _ = await dataSource.fetchOrganization("org_demo_news", minVersion: 0)

    #expect(transport.paths == ["/orgs", "/orgs/org_demo_news"])
    let list = try await server.takeRequest()
    #expect(list.method == "GET")
    #expect(list.header("If-None-Match") == Self.etag)
    #expect(try await server.takeRequest().header("If-None-Match") == nil)
  }

  @Test("the list and an entry reach the onion transport, and never the mediator's clearnet origin")
  func clearnetNeverContacted() async throws {
    let clearnet = try LoopbackHTTPServer()
    defer { clearnet.stop() }
    try await clearnet.start()
    try await server.start()
    respond(200, body: try DirectoryFixture.directoryBody())
    respond(200, body: try DirectoryFixture.entryBody())
    let dataSource = OrgDirectoryDataSource(
      transport: transport, verifier: SignedDirectoryVerifier(),
      originConfig: MediatorOriginConfig(origin: clearnet.origin), clock: clock,
      log: logs.log(.whistles))

    let list = await dataSource.fetchDirectory(etag: nil, minVersion: 0)
    let entry = await dataSource.fetchOrganization("org_demo_news", minVersion: 0)

    #expect(list.successValue != nil)
    #expect(entry.successValue != nil)
    #expect(server.requestCount == 2)
    #expect(clearnet.requestCount == 0)
  }

  @Test("a blank ETag asks no question")
  func blankETag() async throws {
    let dataSource = try await dataSource()
    respond(200, body: try DirectoryFixture.directoryBody())

    _ = await dataSource.fetchDirectory(etag: "  ", minVersion: 0)

    #expect(try await server.takeRequest().header("If-None-Match") == nil)
  }

  @Test(
    "a transport that Tor could not serve is directory unavailable, with its reason alone logged")
  func torFailure() async throws {
    struct NoTor: DirectoryTransport {
      func get<T>(
        path: String, headers: [String: String],
        read: (HTTPURLResponse, URLSession.AsyncBytes) async throws -> T
      ) async throws -> T {
        throw DirectoryTorError("Tor is not ready")
      }
    }
    let dataSource = OrgDirectoryDataSource(
      transport: NoTor(), verifier: SignedDirectoryVerifier(),
      originConfig: MediatorOriginConfig(origin: origin), clock: clock, log: logs.log(.whistles))

    let result = await dataSource.fetchOrganization("org_demo_news", minVersion: 0)

    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.cause is DirectoryTorError)
    #expect(logs.entries.map(\.message) == ["Directory request failed: Tor is not ready"])
  }

  @Test(
    """
    a cancelled caller gets directory unavailable with the cancellation as its cause, and no log \
    line
    """)
  func cancellation() async throws {
    let dataSource = try await dataSource()
    respond(200, body: try DirectoryFixture.directoryBody()) { $0.withholdsHead = true }

    let call = Task { await dataSource.fetchDirectory(etag: nil, minVersion: 0) }
    try #require(await waitUntil { self.server.requestCount == 1 })
    call.cancel()
    let result = await call.value

    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.cause is CancellationError)
    #expect(logs.entries.isEmpty)
  }

  @Test(
    """
    a rejected document is a security event in the verifier's own words, and a transport failure \
    a warning that names neither the organisation nor the host
    """)
  func logsWithoutValues() async throws {
    let dataSource = try await dataSource()
    respond(200, body: try signedDocument { $0.put("key_id", "nyx-dir-attacker-2026") })

    let rejected = await dataSource.fetchDirectory(etag: nil, minVersion: 0)

    #expect(rejected.appError?.message == "Directory signature did not verify")
    #expect(
      logs.entries == [
        RecordingLogSink.Entry(
          level: .warning, category: "SECURITY_\(NyxLog.Category.whistles.name)",
          message: "Rejected an organisation directory document: Directory signature did not verify"
        )
      ])

    server.stop()
    let unreachable = await dataSource.fetchOrganization("org_demo_news", minVersion: 0)

    #expect(unreachable.appError?.kind == .directoryUnavailable)
    let warnings = logs.entries.dropFirst().map(\.message)
    #expect(warnings.count == 1)
    #expect(warnings.allSatisfy { $0.hasPrefix("Directory request failed: URLError ") })
    #expect(warnings.allSatisfy { !$0.contains("org_demo_news") && !$0.contains("127.0.0.1") })
  }

  /// The fixture's signed document with its `sig` envelope changed by `mutate`, as org.json's
  /// text.
  private func signedDocument(_ mutate: (inout JSONObject) -> Void) throws -> String {
    var document = try DirectoryFixture.directorySigned()
    var signature = try #require(document.optJSONObject("sig"))
    mutate(&signature)
    document.put("sig", signature)
    return try DirectoryFixture.text(of: document)
  }
}
