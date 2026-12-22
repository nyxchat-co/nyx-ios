import Foundation
import NyxAttachments
import NyxNetwork
import NyxOnion
import NyxTestSupport
import Testing
import os

@testable import NyxTor
@testable import NyxWhistle

/// `TorDirectoryTransport` (`docs/protocols/whistles.md`, "Signed directory"): every directory and
/// logo request is made on a Tor session of the fixed key `nyx-directory`, to the onion hosts in
/// order; a Tor that is not ready, a build without a host and a refused port send nothing. The port
/// of nyx-android's `TorDirectoryTransportTest`; the sender is a stand-in that records the host of
/// each request and forwards it to a local server.
@Suite(.timeLimit(.minutes(1)))
final class TorDirectoryTransportTests: Sendable {
  static let hosts = TorBlobTransfersTests.hosts

  let server: LoopbackHTTPServer
  let sender = HostRecordingSender()
  let built = OSAllocatedUnfairLock(initialState: 0)

  init() throws {
    server = try LoopbackHTTPServer()
  }

  deinit {
    server.stop()
  }

  func transport(
    hosts: [String] = TorDirectoryTransportTests.hosts, ready: Bool = true,
    retryPauses: [Duration] = [],
    newSender: (@Sendable () async throws -> any BlobRequestSender)? = nil
  ) throws -> TorDirectoryTransport {
    let sender = sender
    let built = built
    return TorDirectoryTransport(
      newSender: newSender ?? {
        built.withLock { $0 += 1 }
        return sender
      },
      onionHosts: try OnionHosts.parse(hosts.joined(separator: ",")), torReady: { ready },
      retryPauses: retryPauses)
  }

  func serve(_ response: LoopbackHTTPServer.Response) async throws {
    try await server.start()
    sender.forward(to: server.origin)
    server.enqueue(response)
  }

  func text(_ response: HTTPURLResponse, _ body: URLSession.AsyncBytes) async throws -> String {
    var bytes = [UInt8]()
    for try await byte in body { bytes.append(byte) }
    return String(decoding: bytes, as: UTF8.self)
  }

  @Test("should GET from the first onion host, with the path, the query and the headers")
  func getsFromTheFirstHost() async throws {
    try await serve(LoopbackHTTPServer.Response(200, body: Array("signed".utf8)))
    let transport = try transport()

    let body = try await transport.get(
      path: "/orgs?x=1", headers: ["If-None-Match": "\"v1\""], read: text)

    #expect(body == "signed")
    #expect(sender.hosts == [Self.hosts[0]])
    let seen = try await server.takeRequest()
    #expect(seen.target == "/orgs?x=1")
    #expect(seen.header("If-None-Match") == "\"v1\"")
    #expect(seen.method == "GET")
  }

  @Test("should try the next onion host when one cannot be reached")
  func nextHost() async throws {
    try await serve(LoopbackHTTPServer.Response(200, body: Array("second".utf8)))
    sender.fail(Self.hosts[0])

    let body = try await transport().get(path: "/orgs", headers: [:], read: text)

    #expect(body == "second")
    #expect(sender.hosts == Self.hosts)
  }

  @Test("should give up with the last network failure when no host answers")
  func noHostAnswers() async throws {
    for host in Self.hosts { sender.fail(host) }

    await #expect(throws: URLError.self) {
      try await transport().get(path: "/orgs", headers: [:]) { response, _ in response.statusCode }
    }

    #expect(sender.hosts == Self.hosts)
  }

  @Test("should not go on to the next host when the reader refuses the answer")
  func readerFailureStops() async throws {
    struct Refused: Error {}
    try await serve(LoopbackHTTPServer.Response(200, body: Array("x".utf8)))

    await #expect(throws: Refused.self) {
      try await transport().get(path: "/orgs", headers: [:]) { _, _ -> Int in throw Refused() }
    }

    #expect(sender.hosts == [Self.hosts[0]])
  }

  @Test(
    "should go over the hosts again when Tor refuses the dial, and give up after the last pass",
    arguments: [(1, "signed" as String?), (3, nil)])
  func retriesRefusedDials(refusals: Int, expected: String?) async throws {
    try await serve(LoopbackHTTPServer.Response(200, body: Array("signed".utf8)))
    sender.refuseDials(refusals)
    let transport = try transport(hosts: [Self.hosts[0]], retryPauses: [.zero, .zero])

    if let expected {
      #expect(try await transport.get(path: "/orgs", headers: [:], read: text) == expected)
    } else {
      await #expect(throws: DirectoryTorError("Tor could not reach the onion service")) {
        try await transport.get(path: "/orgs", headers: [:]) { r, _ in r.statusCode }
      }
    }

    #expect(sender.hosts == Array(repeating: Self.hosts[0], count: refusals == 1 ? 2 : 3))
  }

  @Test("should send nothing and build no sender while Tor is not ready")
  func torNotReady() async throws {
    await #expect(throws: DirectoryTorError("Tor is not ready")) {
      try await transport(ready: false).get(path: "/orgs", headers: [:]) { r, _ in r.statusCode }
    }

    #expect(built.withLock { $0 } == 0)
  }

  @Test("should send nothing when the build lists no onion host")
  func noOnionHost() async throws {
    await #expect(throws: DirectoryTorError("No onion host")) {
      try await transport(hosts: []).get(path: "/orgs", headers: [:]) { r, _ in r.statusCode }
    }

    #expect(built.withLock { $0 } == 0)
  }

  @Test("should fail as a Tor error when Tor stopped or refuses the port")
  func torRefuses() async throws {
    let stopped = try transport(newSender: { throw TorNotRunningError() })
    let refused = try transport(newSender: { throw TorEngineError(code: "too_many_ports") })

    await #expect(throws: DirectoryTorError("Tor is not running")) {
      try await stopped.get(path: "/orgs", headers: [:]) { r, _ in r.statusCode }
    }
    await #expect(throws: DirectoryTorError("Tor refused a port (too_many_ports)")) {
      try await refused.get(path: "/orgs", headers: [:]) { r, _ in r.statusCode }
    }
  }

  @Test("should end the request at once when the caller is cancelled while the service is silent")
  func cancelled() async throws {
    var silent = LoopbackHTTPServer.Response(200, body: Array("late".utf8))
    silent.withholdsHead = true
    try await serve(silent)
    let transport = try transport()

    let request = Task {
      try await transport.get(path: "/orgs", headers: [:]) { r, _ in r.statusCode }
    }
    #expect(await waitUntil { self.server.requestCount == 1 })
    request.cancel()

    await #expect(throws: CancellationError.self) { try await request.value }
    #expect(sender.hosts == [Self.hosts[0]])
  }

  @Test("should make its session on the directory's own isolation key, and none of a whistle's")
  func isolationKey() async throws {
    let ports = RecordingPorts()
    let hosts = try OnionHosts.parse(Self.hosts.joined(separator: ","))
    let tor = FakeWhistleTor(status: .ready)
    let transport = TorDirectoryTransport(
      torHttp: TorHttp(ports: ports, onionHosts: hosts), onionHosts: hosts, tor: tor,
      bridges: { TorBridgeChoice() })

    // The port is a closed one: the dial ends at once, on this machine
    _ = try? await transport.get(path: "/orgs", headers: [:]) { r, _ in r.statusCode }

    #expect(ports.opened == ["nyx-directory"])
    #expect(TorDirectoryTransport.isolationKey == "nyx-directory")
  }

  @Test("should start Tor with the saved bridges, awake, holding it for the directory")
  func startsTor() async throws {
    let tor = FakeWhistleTor(status: .ready)

    let ready = await TorDirectoryTransport.ready(
      tor, bridges: { TorBridgeChoice() }, wait: .seconds(5))

    #expect(ready)
    #expect(tor.calls == ["hold:directory", "start", "dormant:false"])
    #expect(tor.started == [TorBridgeChoice()])
  }

  @Test("should be ready once Tor becomes ready within the wait, and not before")
  func waitsForReady() async throws {
    let tor = FakeWhistleTor(status: .bootstrapping(percent: 10))
    let ready = Task {
      await TorDirectoryTransport.ready(tor, bridges: { TorBridgeChoice() }, wait: .seconds(30))
    }
    #expect(await waitUntil { tor.calls.contains("dormant:false") })
    try await Task.sleep(for: .milliseconds(50))

    tor.set(.ready)

    #expect(await ready.value)
  }

  @Test("should give up when Tor is not ready within the wait")
  func readyTimesOut() async {
    let tor = FakeWhistleTor(status: .bootstrapping(percent: 10))

    let ready = await TorDirectoryTransport.ready(
      tor, bridges: { TorBridgeChoice() }, wait: .milliseconds(50))

    #expect(!ready)
  }
}

/// A sender that records the host of each request and forwards it to a local server, or fails it
/// as a host that does not answer.
final class HostRecordingSender: BlobRequestSender {
  private struct State {
    var hosts: [String] = []
    var failing: Set<String> = []
    var origin: String?
    var refusals = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let session = URLSession(
    configuration: .ephemeral, delegate: RedirectRefusal(), delegateQueue: nil)

  /// The host of each request, in order.
  var hosts: [String] { state.withLock { $0.hosts } }

  func fail(_ host: String) { state.withLock { $0.failing.insert(host) } }

  func refuseDials(_ n: Int) { state.withLock { $0.refusals = n } }

  func forward(to origin: String) { state.withLock { $0.origin = origin } }

  func start(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
    guard let url = request.url else { throw URLError(.badURL) }
    let (failing, origin, refused) = state.withLock { state in
      state.hosts.append(url.host(percentEncoded: false) ?? "")
      let refused = state.refusals > 0
      if refused { state.refusals -= 1 }
      return (state.failing.contains(url.host(percentEncoded: false) ?? ""), state.origin, refused)
    }
    if refused { throw URLError(.badURL) }
    guard !failing, let origin, var forwarded = URLComponents(string: origin) else {
      throw URLError(.cannotConnectToHost)
    }
    forwarded.percentEncodedPath = url.path(percentEncoded: true)
    forwarded.percentEncodedQuery = url.query(percentEncoded: true)
    var next = request
    next.url = forwarded.url
    let (body, response) = try await session.bytes(for: next)
    guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return (body, response)
  }
}
