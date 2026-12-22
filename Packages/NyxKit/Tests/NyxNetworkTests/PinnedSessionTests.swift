import Foundation
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// The HTTP side of `PinnedSession` against a plain HTTP server on the loopback interface
/// (`LoopbackHTTPServer`): the pins are checked for the pinned hosts only, so no redirect is
/// followed off the host a request was made for, a WebSocket upgrade's included.
@Suite(.timeLimit(.minutes(1)))
struct PinnedSessionTests {
  @Test(
    """
    a redirect to another host is not followed: the 302 is the request's response and the server \
    sees one request
    """)
  func refusesRedirect() async throws {
    let server = try LoopbackHTTPServer()
    defer { server.stop() }
    try await server.start()
    let session = Self.session()
    defer { session.invalidate() }
    // `localhost` reaches the same server under another host name, so a followed redirect would
    // show up as a second request, answered 200.
    server.enqueue(
      LoopbackHTTPServer.Response(
        302, headers: [("Location", "http://localhost:\(server.portNumber)/elsewhere")]))
    server.enqueue(LoopbackHTTPServer.Response(200))
    let url = try #require(URL(string: server.origin + "/start"))

    let (_, response) = try await session.session.data(from: url)

    #expect((response as? HTTPURLResponse)?.statusCode == 302)
    #expect(try await server.takeRequest().path == "/start")
    #expect(server.requestCount == 1)
  }

  @Test("a socket whose upgrade is redirected to another host fails without following it")
  func socketRefusesRedirect() async throws {
    let server = try LoopbackHTTPServer()
    defer { server.stop() }
    try await server.start()
    let session = Self.session()
    defer { session.invalidate() }
    server.enqueue(
      LoopbackHTTPServer.Response(
        302, headers: [("Location", "ws://localhost:\(server.portNumber)/elsewhere")]))
    let url = try #require(URL(string: "ws://127.0.0.1:\(server.portNumber)/ws"))

    let socket = session.connect(to: url)
    var events: [WebSocketEvent] = []
    for await event in socket.events { events.append(event) }

    #expect(events.count == 1)
    guard case .failed = events.first else {
      Issue.record("expected a failure, got \(events)")
      return
    }
    #expect(try await server.takeRequest().path == "/ws")
    #expect(server.requestCount == 1)
  }

  @Test("a socket to a host no pin names is refused, with no connection made")
  func refusesAnUnpinnedHost() async throws {
    let server = try LoopbackHTTPServer()
    defer { server.stop() }
    try await server.start()
    let sink = RecordingLogSink()
    let session = Self.session(requiresPinnedHost: true, log: sink.log(.network))
    defer { session.invalidate() }
    server.enqueue(LoopbackHTTPServer.Response(200))
    let url = try #require(URL(string: "wss://127.0.0.1:\(server.portNumber)/ws"))

    let socket = session.connect(to: url)
    var events: [WebSocketEvent] = []
    for await event in socket.events { events.append(event) }
    // A request made after the refusal reaches the server behind any connection the refusal let
    // through
    let control = try #require(URL(string: server.origin + "/control"))
    _ = try await session.session.data(from: control)

    #expect(events == [.failed(reason: "Host not pinned")])
    #expect(try await server.takeRequest().path == "/control")
    #expect(server.requestCount == 1)
    #expect(sink.messages.contains { $0.contains("Refusing to dial 127.0.0.1: no pin names it") })
  }

  @Test("cancelling in flight ends a call under way and closes the pooled connection")
  func cancelsInFlight() async throws {
    let server = try LoopbackHTTPServer()
    defer { server.stop() }
    try await server.start()
    let session = Self.session()
    defer { session.invalidate() }
    let url = try #require(URL(string: server.origin + "/health"))
    server.enqueue(LoopbackHTTPServer.Response(200))
    _ = try await session.session.data(from: url)
    var stalled = LoopbackHTTPServer.Response(200)
    stalled.withholdsHead = true
    server.enqueue(stalled)
    let call = Task { try await session.session.data(from: url) }
    try #require(await waitUntil { server.requestCount == 2 })

    await session.cancelInFlight()

    await #expect(throws: URLError.self) { try await call.value }
    server.enqueue(LoopbackHTTPServer.Response(200))
    _ = try await session.session.data(from: url)
    #expect(server.connectionCount == 2)
  }

  @Test("a ws socket to a host a pin names is refused too, with no connection made")
  func refusesAPlainSocketToAPinnedHost() async throws {
    let server = try LoopbackHTTPServer()
    defer { server.stop() }
    try await server.start()
    let sink = RecordingLogSink()
    let session = Self.session(
      pinner: try Self.pinner(for: "127.0.0.1"), requiresPinnedHost: true,
      log: sink.log(.network))
    defer { session.invalidate() }
    server.enqueue(LoopbackHTTPServer.Response(200))
    let url = try #require(URL(string: "ws://127.0.0.1:\(server.portNumber)/ws"))

    let socket = session.connect(to: url)
    var events: [WebSocketEvent] = []
    for await event in socket.events { events.append(event) }
    let control = try #require(URL(string: server.origin + "/control"))
    _ = try await session.session.data(from: control)

    #expect(events == [.failed(reason: "Host not pinned")])
    #expect(try await server.takeRequest().path == "/control")
    #expect(server.requestCount == 1)
    #expect(sink.messages.contains { $0.contains("Refusing to dial 127.0.0.1: not a wss URL") })
  }

  @Test("the app's own session refuses a host its pins do not name")
  func appSessionRefusesAnUnpinnedHost() async throws {
    let session = PinnedSession(gate: ClearnetGate(torRoute: { false }))
    defer { session.invalidate() }
    let url = try #require(URL(string: "wss://unpinned.example/ws"))

    let socket = session.connect(to: url)
    var events: [WebSocketEvent] = []
    for await event in socket.events { events.append(event) }

    #expect(events == [.failed(reason: "Host not pinned")])
  }

  /// A pinner that names `host`.
  private static func pinner(for host: String) throws -> CertificatePinner {
    try CertificatePinner().adding(
      host, pins: ["sha256/" + Data(repeating: 7, count: 32).base64EncodedString()])
  }

  /// The pinned session over the app's configuration, logging to a sink of its own.
  private static func session(
    pinner: CertificatePinner = CertificatePinner(), requiresPinnedHost: Bool = false,
    log: NyxLog? = nil
  ) -> PinnedSession {
    let sink = RecordingLogSink()
    let log = log ?? sink.log(.network)
    return PinnedSession(
      pinning: ServerTrustPinning(pinner: pinner, log: log),
      configuration: NetworkConfig.sessionConfiguration(userAgent: "Nyx-iOS/test"),
      requiresPinnedHost: requiresPinnedHost, log: log)
  }
}
