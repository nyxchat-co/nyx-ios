import Foundation
import NyxProtocol
import Testing
import os

@testable import NyxNetwork

/// `MediatorHealthProbe`: the connectivity check's second opinion asks the mediator's `/health`
/// and no other host, takes a 200 only, and cannot probe without an HTTPS mediator origin. The
/// port of nyx-android's `MediatorHealthProbeTest`.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MediatorHealthProbeTests {
  /// What the stub saw and answers with, for the one test that runs at a time.
  private static let stub = OSAllocatedUnfairLock(
    initialState: (requests: [URLRequest](), status: 200, fails: false))

  private final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
      let (status, fails) = MediatorHealthProbeTests.stub.withLock { state in
        state.requests.append(request)
        return (state.status, state.fails)
      }
      if fails {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        return
      }
      let url = request.url ?? URL(filePath: "/")
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)
      client?.urlProtocol(
        self, didReceive: response ?? URLResponse(), cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data("ok".utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  private static func probe(
    origin: String?, status: Int = 200, fails: Bool = false, tor: Bool = false
  ) -> MediatorHealthProbe {
    stub.withLock { $0 = (requests: [], status: status, fails: fails) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return MediatorHealthProbe(
      session: URLSession(configuration: configuration),
      originConfig: MediatorOriginConfig(origin: origin), gate: ClearnetGate(torRoute: { tor }))
  }

  private static var requests: [URLRequest] { stub.withLock { $0.requests } }

  @Test("should GET /health on the mediator origin and count a 200 as reachable")
  func reachable() async {
    let probe = Self.probe(origin: "https://mediator.nyxchat.co")

    #expect(await probe.isReachable())

    let request = Self.requests.first
    #expect(Self.requests.count == 1)
    #expect(request?.url?.absoluteString == "https://mediator.nyxchat.co/health")
    #expect(request?.httpMethod == "GET")
    #expect(request?.httpBody == nil)
  }

  @Test("should replace a path, a query and a port-bearing origin's tail with /health")
  func buildsTheURL() {
    #expect(
      Self.probe(origin: "https://mediator.nyxchat.co:8443").url()?.absoluteString
        == "https://mediator.nyxchat.co:8443/health")
    #expect(
      Self.probe(origin: "https://mediator.nyxchat.co/ws?x=1#y").url()?.absoluteString
        == "https://mediator.nyxchat.co/health")
  }

  @Test("should count any status but 200 as unreachable, a redirect included")
  func onlyOK() async {
    for status in [204, 301, 302, 307, 404, 500, 503] {
      let probe = Self.probe(origin: "https://mediator.nyxchat.co", status: status)

      #expect(await !probe.isReachable(), "\(status)")
    }
  }

  @Test("should count a failed request as unreachable")
  func failure() async {
    let probe = Self.probe(origin: "https://mediator.nyxchat.co", fails: true)

    #expect(await !probe.isReachable())
    #expect(Self.requests.count == 1)
  }

  @Test("should send nothing without an HTTPS mediator origin, and ask no third-party host")
  func noOrigin() async {
    for origin in [nil, "", "http://mediator.nyxchat.co", "mediator.nyxchat.co", "https://"] {
      let probe = Self.probe(origin: origin)

      #expect(await !probe.isReachable(), "\(origin ?? "nil")")
      #expect(Self.requests.isEmpty, "\(origin ?? "nil")")
    }
  }

  @Test("should send nothing and count the mediator reachable while all chats go through Tor")
  func torRoute() async {
    let probe = Self.probe(origin: "https://mediator.nyxchat.co", fails: true, tor: true)

    #expect(await probe.isReachable())
    #expect(Self.requests.isEmpty)
  }
}
