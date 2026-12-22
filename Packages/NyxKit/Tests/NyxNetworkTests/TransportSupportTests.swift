import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// The support of the transport: `AsyncOneShot`, `withTimeoutOrNil` and `StateBroadcast`, the
/// ports of the parts of `CompletableDeferred`, `withTimeoutOrNull` and `MutableStateFlow` it uses.
@Suite(.timeLimit(.minutes(1)))
struct TransportSupportTests {
  @Test("a one-shot is set once, and wakes every waiter with that value")
  func oneShot() async throws {
    let shot = AsyncOneShot<Int>()
    let first = Task { try await shot.value() }
    let second = Task { try await shot.value() }

    #expect(shot.complete(1))
    #expect(!shot.complete(2))

    #expect(try await first.value == 1)
    #expect(try await second.value == 1)
    #expect(try await shot.value() == 1)
    #expect(shot.completedValue == 1)
  }

  @Test("a waiter cancelled before the value is set throws, and leaves the value unset")
  func oneShotCancelled() async throws {
    let shot = AsyncOneShot<Int>()
    let waiting = Task { try await shot.value() }
    let other = Task { try await shot.value() }

    waiting.cancel()
    await #expect(throws: CancellationError.self) { try await waiting.value }
    #expect(!shot.isCompleted)

    shot.complete(3)
    #expect(try await other.value == 3)
  }

  @Test("a timeout returns the value that comes first, or nil once the time is up")
  func timeout() async throws {
    let clock = TestClock()
    let shot = AsyncOneShot<Int>()

    let answered = Task {
      try await withTimeoutOrNil(.seconds(1), clock: clock) { try await shot.value() }
    }
    try #require(await clock.waitForSleepers(1))
    shot.complete(7)
    #expect(try await answered.value == 7)

    let never = AsyncOneShot<Int>()
    let timedOut = Task {
      try await withTimeoutOrNil(.seconds(1), clock: clock) { try await never.value() }
    }
    try #require(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(1))
    #expect(try await timedOut.value == nil)
    #expect(!never.isCompleted)
  }

  @Test("a timeout throws what its operation throws, and its caller's cancellation")
  func timeoutThrows() async throws {
    let clock = TestClock()
    await #expect(throws: QuotingError.self) {
      try await withTimeoutOrNil(.seconds(1), clock: clock) { () -> Int in
        throw QuotingError(text: "failed")
      }
    }

    let never = AsyncOneShot<Int>()
    let waiting = Task {
      try await withTimeoutOrNil(.seconds(1), clock: clock) { try await never.value() }
    }
    try #require(await clock.waitForSleepers(1))
    waiting.cancel()
    await #expect(throws: CancellationError.self) { try await waiting.value }
  }

  @Test("a broadcast yields the current value, then every change, and no equal value")
  func broadcast() async {
    let broadcast = StateBroadcast(1)
    var first = broadcast.stream().makeAsyncIterator()

    #expect(broadcast.set(2))
    #expect(!broadcast.set(2))
    broadcast.update { $0 + 1 }
    var second = broadcast.stream().makeAsyncIterator()

    #expect(await first.next() == 1)
    #expect(await first.next() == 2)
    #expect(await first.next() == 3)
    #expect(await second.next() == 3)
    #expect(broadcast.value == 3)
  }
}

/// `MediatorEndpoint`: the mediator's WebSocket URL and DID, read from the app's `Info.plist`.
@Suite(.timeLimit(.minutes(1)))
struct MediatorEndpointTests {
  static let did = "did:peer:2.EzMediatorDid"

  @Test("a wss or ws URL with a host and a DID make an endpoint, trimmed")
  func valid() throws {
    let endpoint = try #require(
      MediatorEndpoint(
        webSocketURL: " wss://mediator.example.org/ws \n", mediatorDID: " \(Self.did) "))

    #expect(endpoint.webSocketURL.absoluteString == "wss://mediator.example.org/ws")
    #expect(endpoint.mediatorDID == Self.did)
    #expect(endpoint.originConfig == MediatorOriginConfig(origin: "https://mediator.example.org"))
    #expect(MediatorEndpoint(webSocketURL: "ws://10.0.2.2:8080/ws", mediatorDID: Self.did) != nil)
    #expect(
      MediatorEndpoint(webSocketURL: "ws://10.0.2.2:8080/ws", mediatorDID: Self.did)?.originConfig
        == MediatorOriginConfig(origin: "http://10.0.2.2:8080"))
  }

  @Test("the production mediator's wss URL with its /ws path and a did:peer:2 DID make an endpoint")
  func productionMediator() throws {
    // The shape of Config/Mediator.xcconfig's values: the mediator.nyxchat.co host, the /ws path,
    // and a did:peer:2 DID with its key and service parts
    let did = "did:peer:2.Vz6MkTestSigningKey.Ez6LSTestAgreementKey.SeyJ0IjoiZG0ifQ"
    let info: [String: Any] = [
      MediatorEndpoint.webSocketURLKey: "wss://mediator.nyxchat.co/ws",
      MediatorEndpoint.mediatorDIDKey: did,
    ]

    let endpoint = try #require(MediatorEndpoint(info: info))

    #expect(endpoint.webSocketURL.absoluteString == "wss://mediator.nyxchat.co/ws")
    #expect(endpoint.webSocketURL.path() == "/ws")
    #expect(endpoint.mediatorDID == did)
    #expect(endpoint.originConfig == MediatorOriginConfig(origin: "https://mediator.nyxchat.co"))
  }

  @Test("another scheme, no host or a blank DID make no endpoint")
  func invalid() {
    #expect(
      MediatorEndpoint(webSocketURL: "https://mediator.example.org/ws", mediatorDID: Self.did)
        == nil)
    #expect(MediatorEndpoint(webSocketURL: "wss:///ws", mediatorDID: Self.did) == nil)
    #expect(MediatorEndpoint(webSocketURL: "", mediatorDID: Self.did) == nil)
    #expect(
      MediatorEndpoint(webSocketURL: "wss://mediator.example.org/ws", mediatorDID: "  ") == nil)
  }

  @Test("the endpoint is read from Info.plist keys, and is nil without them")
  func infoPlist() {
    let info: [String: Any] = [
      MediatorEndpoint.webSocketURLKey: "wss://mediator.example.org/ws",
      MediatorEndpoint.mediatorDIDKey: Self.did,
    ]

    #expect(MediatorEndpoint(info: info)?.mediatorDID == Self.did)
    #expect(
      MediatorEndpoint(info: [MediatorEndpoint.webSocketURLKey: "wss://m.example.org"]) == nil)
    #expect(MediatorEndpoint(info: nil) == nil)
    #expect(MediatorEndpoint.webSocketURLKey == "NyxMediatorWebSocketURL")
    #expect(MediatorEndpoint.mediatorDIDKey == "NyxMediatorDID")
  }

  @Test("the endpoint's description and mirror name the origin, never the DID")
  func description() throws {
    let endpoint = try #require(
      MediatorEndpoint(webSocketURL: "wss://Mediator.example.org/ws?x=1", mediatorDID: Self.did))
    var dumped = ""
    dump(endpoint, to: &dumped)

    #expect(endpoint.description == "wss://mediator.example.org")
    for text in [String(describing: endpoint), String(reflecting: endpoint), dumped] {
      #expect(!text.contains("EzMediatorDid"), "\(text)")
    }
  }
}

/// `NetworkLogging` and `NetworkConfig`: the request log of the pinned session, which names the
/// origin and the header names only, and the session's configuration.
@Suite(.timeLimit(.minutes(1)))
struct NetworkLoggingTests {
  private func request() throws -> URLRequest {
    let url = try #require(
      URL(string: "https://Storage.googleapis.com/bucket/blobid?X-Goog-Signature=abc123"))
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    request.setValue("Bearer grant-token", forHTTPHeaderField: "Authorization")
    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    return request
  }

  @Test("an origin is the scheme, the host and the port, in lower case")
  func origin() {
    #expect(
      NetworkLogging.origin(of: URL(string: "HTTPS://Host.Example:8443/p?q=1"))
        == "https://host.example:8443")
    #expect(
      NetworkLogging.origin(of: URL(string: "wss://m.example.org/ws")) == "wss://m.example.org")
    #expect(NetworkLogging.origin(of: URL(string: "file:///tmp/x")) == "?")
    #expect(NetworkLogging.origin(of: nil) == "?")
  }

  @Test("a request is logged by method and origin, its headers by name, at debug and verbose")
  func requestLine() throws {
    let sink = RecordingLogSink()

    NetworkLogging.logRequest(try request(), log: sink.log(.network))

    #expect(
      sink.entries == [
        .init(level: .debug, category: "network", message: "→ PUT https://storage.googleapis.com"),
        .init(level: .verbose, category: "network", message: "→ Header: Authorization"),
        .init(level: .verbose, category: "network", message: "→ Header: Content-Type"),
      ])
  }

  @Test("a response is logged by status, method and origin, with a timing line past 1 s")
  func responseLine() throws {
    let sink = RecordingLogSink()
    let url = try #require(URL(string: "https://storage.googleapis.com/bucket/blobid?sig=1"))
    let response = try #require(
      HTTPURLResponse(
        url: url, statusCode: 308, httpVersion: nil,
        headerFields: ["Location": "https://storage.googleapis.com/upload?upload_id=session-1"]))

    NetworkLogging.logResponse(
      response, to: try request(), duration: .milliseconds(85), log: sink.log(.network))
    NetworkLogging.logResponse(
      response, to: try request(), duration: .milliseconds(1_500), log: sink.log(.network))

    #expect(sink.messages.contains("← 308 PUT https://storage.googleapis.com (85ms)"))
    #expect(sink.messages.contains("← Header: Location"))
    #expect(
      sink.entries.contains(
        .init(
          level: .debug, category: "PERF_network",
          message: "PUT https://storage.googleapis.com took 1500ms")))
    #expect(sink.entries.filter { $0.category == "PERF_network" }.count == 1)
  }

  @Test("a failure is logged as an error by its domain and code, without the URL")
  func failureLine() throws {
    let sink = RecordingLogSink()
    let error = URLError(
      .timedOut,
      userInfo: [NSURLErrorFailingURLStringErrorKey: "https://storage.googleapis.com/bucket/blobid"]
    )

    NetworkLogging.logFailure(
      try request(), error: error, duration: .milliseconds(30_000), log: sink.log(.network))

    #expect(
      sink.entries == [
        .init(
          level: .error, category: "network",
          message: "← FAILED PUT https://storage.googleapis.com (30000ms): URLError -1001")
      ])
  }

  @Test("no line carries a path, a query, a header value or a body")
  func noSecrets() throws {
    let sink = RecordingLogSink()
    let log = sink.log(.network)
    let request = try request()
    let url = try #require(request.url)
    let response = try #require(
      HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": "session=1"]))

    NetworkLogging.logRequest(request, log: log)
    NetworkLogging.logResponse(response, to: request, duration: .seconds(2), log: log)
    NetworkLogging.logFailure(request, error: URLError(.cancelled), duration: .zero, log: log)

    for line in sink.messages {
      for secret in [
        "bucket", "blobid", "Signature", "abc123", "grant-token", "octet-stream", "session=1",
      ] {
        #expect(!line.contains(secret), "\(line)")
      }
    }
  }

  @Test(
    "the session is ephemeral, keeps no cookie, cache or credential, and sends the app's headers")
  func sessionConfiguration() {
    let configuration = NetworkConfig.sessionConfiguration(userAgent: "Nyx-iOS/1.2.3")

    #expect(configuration.httpCookieStorage == nil)
    #expect(!configuration.httpShouldSetCookies)
    #expect(configuration.urlCredentialStorage == nil)
    #expect(configuration.urlCache == nil)
    #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    #expect(configuration.timeoutIntervalForRequest == 30)
    #expect(!configuration.waitsForConnectivity)
    #expect(configuration.httpAdditionalHeaders?["User-Agent"] as? String == "Nyx-iOS/1.2.3")
    #expect(configuration.httpAdditionalHeaders?["X-Requested-With"] as? String == "XMLHttpRequest")
  }

  @Test("the timeouts are Android's 30 s, and the user agent is the fixed one of Tor")
  func config() {
    #expect(NetworkConfig.connectTimeout == .seconds(30))
    #expect(NetworkConfig.readTimeout == .seconds(30))
    #expect(NetworkConfig.writeTimeout == .seconds(30))
    #expect(NetworkConfig.userAgent == "nyx")
    #expect(NetworkConfig.seconds(.milliseconds(1_500)) == 1.5)
  }
}
