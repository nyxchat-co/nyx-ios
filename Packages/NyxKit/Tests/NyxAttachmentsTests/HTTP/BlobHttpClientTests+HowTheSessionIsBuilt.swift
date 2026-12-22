import Foundation
import NyxBlobCrypto
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The tests of `BlobHttpClientTests` on how the session is built; what reaches a log or a string; iOS: URLSession's reading of the headers.
extension BlobHttpClientTests {
  // MARK: - How the session is built

  @Test(
    "should build its own client with no logging interceptor, no redirects, no cookies, no cache and explicit timeouts"
  )
  func appSession() {
    let built = BlobHttpClient(
      policy: BlobUrlPolicy(originConfig: MediatorOriginConfig(origin: Self.appMediator)),
      gate: ClearnetGate(torRoute: { false }))
    let session = built.blobSession.urlSession
    let configuration = session.configuration

    #expect(session.delegate == nil)
    #expect(
      configuration.httpAdditionalHeaders as? [String: String] == [
        "User-Agent": "nyx", "Accept-Language": "en",
      ])
    #expect(configuration.httpCookieStorage == nil)
    #expect(!configuration.httpShouldSetCookies)
    #expect(configuration.httpCookieAcceptPolicy == .never)
    #expect(configuration.urlCache == nil)
    #expect(configuration.urlCredentialStorage == nil)
    #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    #expect(!configuration.waitsForConnectivity)
    #expect(BlobHttpClientFactory.connectTimeout == .seconds(15))
    #expect(BlobHttpClientFactory.writeTimeout == .seconds(30))
    #expect(
      configuration.timeoutIntervalForRequest
        == BlobHttpClientFactory.seconds(BlobHttpClientFactory.readTimeout))
    // No call timeout: the resource timeout stays the system's seven days
    #expect(configuration.timeoutIntervalForResource == 7 * 24 * 60 * 60)
    // The system's protocols, behind the one that refuses an onion name before the resolver
    #expect(
      protocolClassNames(configuration)
        == [Self.onionRefusal] + protocolClassNames(URLSessionConfiguration.ephemeral))
  }

  @Test("should refuse a request for an onion name before the system resolver is asked")
  func refusesOnionNames() async throws {
    let built = BlobHttpClientFactory.create(
      policy: policy,
      pins: BlobHttpClientFactory.BlobPins(pinner: CertificatePinner(), enforced: false),
      gate: ClearnetGate(torRoute: { false }))
    let url = try #require(
      URL(string: "http://fc5cbqcbiwv3tdg4gt57zrsagc776cg4xsrfsprjg4lbhmouniuc6iid.onion/x"))

    do {
      _ = try await built.urlSession.data(from: url)
      Issue.record("an onion name was fetched")
    } catch let error as URLError {
      #expect(error.code == .cannotFindHost)
    }
  }

  @Test(
    "should pin the client the app builds to the mediator's set in a release build, and to nothing in a debug one"
  )
  func appPins() {
    let built = BlobHttpClient(
      policy: BlobUrlPolicy(originConfig: MediatorOriginConfig(origin: Self.appMediator)),
      gate: ClearnetGate(torRoute: { false }))
    let pins = built.blobSession.hostGuard.pins
    #expect(!CertificatePins.mediatorConfig.validPins().isEmpty)

    // Enforced in every build on iOS, where the app's session pins in every build
    #expect(pins.enforced == NetworkConfig.shouldEnableCertificatePinning())
    #expect(pins.enforced)
    #expect(
      Set(pins.pinner.findMatchingPins("mediator.nyxchat.co").map(\.description))
        == Set(CertificatePins.mediatorConfig.validPins()))
    #expect(pins.pinner.findMatchingPins("storage.googleapis.com").isEmpty)
  }

  @Test("should send the relay requests the app's client makes to the pinned mediator host")
  func appRelayHostIsPinned() throws {
    let built = BlobHttpClient(
      policy: BlobUrlPolicy(originConfig: MediatorOriginConfig(origin: Self.appMediator)),
      gate: ClearnetGate(torRoute: { false }))
    let relayURL = try #require(
      URL(string: "\(Self.appMediator)/blob/v1/Zq3k_9LmNoPqRsTuVwXy12"))

    // The guard lets the relay URL of the configured mediator through, where its host has a pin,
    // and no other origin of that host
    try built.blobSession.hostGuard.check(relayURL)
    #expect(throws: BlobHostRefusedError(reason: .notAllowed)) {
      try built.blobSession.hostGuard.check(URL(string: "http://mediator.nyxchat.co/blob/v1/x"))
    }
    #expect(throws: BlobHostRefusedError(reason: .notAllowed)) {
      try built.blobSession.hostGuard.check(
        URL(string: "https://navia-abc.example.net/blob/v1/x"))
    }
  }

  @Test(
    "should refuse in the client the app builds an allowed host without a pin in a release build, before connecting"
  )
  func appRefusesUnpinnedHost() async throws {
    try await start()
    // The local server is the mediator origin, and no pin names it. The app's client enforces its
    // pins in every build, so it refuses the host before a connection opens
    let built = BlobHttpClient(
      policy: BlobUrlPolicy(mediatorOrigin: origin), gate: ClearnetGate(torRoute: { false }))

    let result = try await built.queryUpload(target: relay, ciphertextSize: Self.ctSize)

    #expect(result == .failed(.refused))
    #expect(server.requestCount == 0)
  }

  @Test("should drop every interceptor the builder it is given carries")
  func dropsConfiguration() {
    let given = URLSessionConfiguration.ephemeral
    given.protocolClasses = [RecordingURLProtocol.self] + (given.protocolClasses ?? [])
    given.httpAdditionalHeaders = ["X-Debug": "1"]
    given.httpCookieStorage = .shared
    given.httpShouldSetCookies = true
    given.urlCache = .shared
    given.urlCredentialStorage = .shared

    let built = BlobHttpClientFactory.create(
      policy: policy,
      pins: BlobHttpClientFactory.BlobPins(pinner: CertificatePinner(), enforced: true),
      gate: ClearnetGate(torRoute: { false }), configuration: given)
    let configuration = built.urlSession.configuration

    #expect(
      protocolClassNames(configuration) == [Self.onionRefusal] + protocolClassNames(.ephemeral))
    #expect(
      !protocolClassNames(configuration).contains(String(reflecting: RecordingURLProtocol.self)))
    #expect(
      configuration.httpAdditionalHeaders as? [String: String] == [
        "User-Agent": "nyx", "Accept-Language": "en",
      ])
    #expect(configuration.httpCookieStorage == nil)
    #expect(!configuration.httpShouldSetCookies)
    #expect(configuration.urlCache == nil)
    #expect(configuration.urlCredentialStorage == nil)
  }

  @Test("should pin the mediator to the ISRG roots in a release build, and nothing else")
  func releasePins() {
    let pins = BlobHttpClientFactory.pins(debug: false, log: sink.log(.attachments))
    let isrg = Set(CertificatePins.mediatorConfig.validPins())

    #expect(pins.enforced)
    #expect(isrg.count == 4)
    #expect(Set(pins.pinner.findMatchingPins("mediator.nyxchat.co").map(\.description)) == isrg)
    for host in [
      "www.googleapis.com", "storage.googleapis.com.evil.example", "evil.example",
      "a.mediator.nyxchat.co", "navia-abc.example.net",
    ] {
      #expect(pins.pinner.findMatchingPins(host).isEmpty, "\(host)")
    }
  }

  @Test(
    "should enforce pins in a debug build only for hosts that ask for it, as the app client does")
  func debugPins() {
    let pins = BlobHttpClientFactory.pins(debug: true, log: sink.log(.attachments))

    #expect(!pins.enforced)
    #expect(pins.pinner.findMatchingPins("storage.googleapis.com").isEmpty)
    let app = BlobHttpClient(
      policy: BlobUrlPolicy(originConfig: MediatorOriginConfig(origin: Self.appMediator)),
      gate: ClearnetGate(torRoute: { false }))
    #expect(
      app.blobSession.hostGuard.pins.enforced == NetworkConfig.shouldEnableCertificatePinning())
  }

  // MARK: - What reaches a log or a string

  @Test(
    "should write nothing to the log and carry no URL, handle or token in a target or a result")
  func nothingLogged() async throws {
    try await start()
    respond(308, headers: [("Range", "bytes=0-99")])
    respond(429, headers: [("Retry-After", "3")])
    let client = try client()
    let results: [String] = [
      try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize).description,
      try await client.put(
        target: relay, ciphertextSize: Self.ctSize, file: file, offset: 0, length: Self.ctSize
      ).description,
      try await client.get(
        target: .relay(handle: "bad", token: Self.token), blobId: Self.blob,
        ciphertextSize: Self.ctSize, offset: 0, sink: DataByteSink()
      ).description,
    ]

    #expect(sink.entries.isEmpty)
    let targets = [relay]
    let strings =
      results + targets.map(\.description) + targets.map { String(reflecting: $0) }
      + targets.map { target in
        var dumped = ""
        dump(target, to: &dumped)
        return dumped
      }
    for text in strings {
      for secret in [Self.handle, Self.token, Self.blob, "127.0.0.1:"] {
        #expect(!text.contains(secret), "\(secret) in \(text)")
      }
    }
  }

  // MARK: - iOS: URLSession's reading of the headers

  @Test("reads Range, Content-Range and Retry-After in ASCII digits only")
  func asciiDigitsOnly() {
    #expect(BlobHttpClient.storedRangeLast("bytes=0-99") == 99)
    #expect(BlobHttpClient.storedRangeLast("bytes=0-\u{0669}\u{0669}") == nil)
    #expect(BlobHttpClient.storedRangeLast("bytes=0-\u{FF19}") == nil)
    #expect(BlobHttpClient.servedRange("bytes 50-199/200")?.total == 200)
    #expect(BlobHttpClient.servedRange("bytes \u{0665}0-199/200") == nil)
    #expect(BlobHttpClient.servedRange("bytes 50-199/2\u{0660}\u{0660}") == nil)
    #expect(BlobHttpClient.digits("7", maxCount: 9) == 7)
    #expect(BlobHttpClient.digits("\u{0667}", maxCount: 9) == nil)
    #expect(BlobHttpClient.digits("+7", maxCount: 9) == nil)
    #expect(BlobHttpClient.digits("", maxCount: 9) == nil)
  }

  @Test("reads a Retry-After of more than nine digits as none")
  func longRetryAfter() async throws {
    try await start()
    respond(503, headers: [("Retry-After", "1234567890")])
    respond(503, headers: [("Retry-After", "123456789")])
    let client = try client()

    #expect(
      try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize)
        == .failed(.status(code: 503, retryAfterSeconds: nil)))
    #expect(
      try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize)
        == .failed(.status(code: 503, retryAfterSeconds: 123_456_789)))
  }

  @Test("maps a session failure to the failure Android's exception maps to")
  func failureMapping() {
    #expect(BlobHttpClient.failure(of: BlobHostRefusedError(reason: .notPinned)) == .refused)
    #expect(BlobHttpClient.failure(of: BlobLocalIoError()) == .localIo)
    #expect(BlobHttpClient.failure(of: BlobTrustRejectedError()) == .tls)
    #expect(BlobHttpClient.failure(of: URLError(.serverCertificateUntrusted)) == .tls)
    #expect(BlobHttpClient.failure(of: URLError(.secureConnectionFailed)) == .tls)
    #expect(BlobHttpClient.failure(of: URLError(.timedOut)) == .timeout)
    #expect(BlobHttpClient.failure(of: URLError(.networkConnectionLost)) == .network)
    #expect(BlobHttpClient.failure(of: TestFailure("other")) == .network)
  }

  /// The protocol that fails an onion name before the system resolver is asked (`NyxOnion`).
  static let onionRefusal = "NyxOnion.OnionNameRefusal"

  func protocolClassNames(_ configuration: URLSessionConfiguration) -> [String] {
    (configuration.protocolClasses ?? []).map { String(reflecting: $0) }
  }
}
