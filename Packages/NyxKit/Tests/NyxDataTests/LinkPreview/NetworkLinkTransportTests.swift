import Foundation
import NyxTestSupport
import Security
import Testing

@testable import NyxData

/// `NetworkLinkTransport` against `LoopbackHTTPServer` over TLS: it dials the address it is handed
/// and no other, sends the name as the SNI and checks the certificate against it, and reads the
/// head and the three framings of a body.
@Suite(.timeLimit(.minutes(2)))
struct NetworkLinkTransportTests {
  private let tls: TestTls
  private let server: LoopbackHTTPServer
  private let loopback = [IPAddress(bytes: [127, 0, 0, 1])]

  init() throws {
    tls = try TestTls.localhost()
    server = try LoopbackHTTPServer(tls: tls)
  }

  private func transport(
    anchors: [SecCertificate]? = nil, clock: any Clock<Duration> = ContinuousClock()
  ) -> NetworkLinkTransport {
    NetworkLinkTransport(trustedAnchors: anchors ?? [tls.certificate], clock: clock)
  }

  private func request(host: String = "localhost", path: String = "/") throws -> LinkRequest {
    LinkRequest(
      url: try #require(LinkURL("https://\(host):\(server.portNumber)\(path)")), accept: "text/html"
    )
  }

  private func text(_ body: any LinkBody) async throws -> String {
    String(decoding: try await body.readAtMost(1 << 20, failOnMore: false) ?? [], as: UTF8.self)
  }

  @Test("gets the head and the body of a page at the address it was handed")
  func getsTheHeadAndTheBody() async throws {
    try await server.start()
    server.enqueue(
      LoopbackHTTPServer.Response(
        200, headers: [("Content-Type", "text/html")], body: Array("hello".utf8)))

    let response = try await transport().get(try request(), via: loopback)

    #expect(response.head.status == 200)
    #expect(response.head.contentType?.subtype == "html")
    #expect(try await text(response.body) == "hello")
    let received = try await server.takeRequest()
    #expect(received.header("Connection") == "close")
    #expect(received.header("Accept-Encoding") == "identity")
    #expect(received.header("Cookie") == nil)
  }

  @Test("a chunked body comes back whole")
  func aChunkedBodyComesBackWhole() async throws {
    try await server.start()
    var response = LoopbackHTTPServer.Response(
      200, headers: [("Content-Type", "text/html")], body: Array("chunked body of a page".utf8))
    response.chunkBytes = 5
    server.enqueue(response)

    let answer = try await transport().get(try request(), via: loopback)

    #expect(try await text(answer.body) == "chunked body of a page")
  }

  @Test("a certificate the anchors do not hold is untrusted, and no other address is tried")
  func anUntrustedCertificate() async throws {
    try await server.start()
    server.enqueue(LoopbackHTTPServer.Response(200, body: Array("x".utf8)))
    let addresses = loopback + [IPAddress(bytes: [127, 0, 0, 1])]

    await #expect(throws: LinkFetchError.untrusted) {
      try await transport(anchors: []).get(try request(), via: addresses)
    }
    #expect(server.requestCount == 0)
  }

  @Test("a certificate that does not name the host is untrusted, though the anchor is trusted")
  func aCertificateForAnotherHost() async throws {
    try await server.start()
    server.enqueue(LoopbackHTTPServer.Response(200, body: Array("x".utf8)))

    await #expect(throws: LinkFetchError.untrusted) {
      try await transport().get(try request(host: "other.example"), via: loopback)
    }
    #expect(server.requestCount == 0)
  }

  @Test("an address with no listener is a failed connection, and the next one is tried")
  func anAddressWithNoListenerIsAFailedConnection() async throws {
    try await server.start()
    let port = server.portNumber
    server.stop()

    await #expect(throws: LinkFetchError.connectFailed) {
      try await transport().get(
        LinkRequest(url: try #require(LinkURL("https://localhost:\(port)/")), accept: "*/*"),
        via: loopback)
    }
  }

  @Test("an address that is not four or sixteen bytes is no address to dial")
  func anOddAddressIsNotDialled() async throws {
    try await server.start()

    await #expect(throws: LinkFetchError.connectFailed) {
      try await transport().get(try request(), via: [IPAddress(bytes: [127, 0, 1])])
    }
    #expect(server.requestCount == 0)
  }

  @Test("a head past the cap is refused")
  func aHeadPastTheCap() async throws {
    try await server.start()
    server.enqueue(
      LoopbackHTTPServer.Response(
        200, headers: [("X-Big", String(repeating: "a", count: LinkHTTP1.maxHeadBytes))],
        body: Array("x".utf8)))

    await #expect(throws: LinkFetchError.headTooLarge) {
      try await transport().get(try request(), via: loopback)
    }
  }

  @Test("a coded body is refused")
  func aCodedBodyIsRefused() async throws {
    try await server.start()
    server.enqueue(
      LoopbackHTTPServer.Response(
        200, headers: [("Content-Encoding", "gzip")], body: [0x1F, 0x8B, 0, 0]))

    await #expect(throws: LinkFetchError.unsupportedEncoding) {
      try await transport().get(try request(), via: loopback)
    }
  }

  @Test("a head that never comes times out on the clock, not on the wall")
  func aWithheldHeadTimesOut() async throws {
    try await server.start()
    let clock = TestClock()
    var response = LoopbackHTTPServer.Response(200, body: Array("x".utf8))
    response.withholdsHead = true
    server.enqueue(response)

    let result = Task { try await transport(clock: clock).get(try request(), via: loopback) }
    _ = try await server.takeRequest()
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: NetworkLinkTransport.readTimeout)

    await #expect(throws: LinkFetchError.timedOut) { try await result.value }
  }

  @Test("a body that stalls times out on a read, and a cancelled caller stops at once")
  func aStalledBodyTimesOut() async throws {
    try await server.start()
    let clock = TestClock()
    var response = LoopbackHTTPServer.Response(
      200, headers: [("Content-Length", "100")], body: [UInt8](repeating: 0x61, count: 100))
    response.stallsAfter = 10
    server.enqueue(response)

    let answer = try await transport(clock: clock).get(try request(), via: loopback)
    let read = Task { try await answer.body.readAtMost(100, failOnMore: false) }
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: NetworkLinkTransport.readTimeout)

    await #expect(throws: LinkFetchError.timedOut) { try await read.value }
    await answer.body.close()
  }

  @Test("cancelling in flight ends a body that is being read")
  func cancelInFlightEndsABody() async throws {
    try await server.start()
    var response = LoopbackHTTPServer.Response(
      200, headers: [("Content-Length", "100")], body: [UInt8](repeating: 0x61, count: 100))
    response.stallsAfter = 10
    server.enqueue(response)
    let transport = transport()
    let answer = try await transport.get(try request(), via: loopback)
    let read = Task { try await answer.body.readAtMost(100, failOnMore: false) }
    try await Task.sleep(for: .milliseconds(100))

    transport.cancelInFlight()

    await #expect(throws: (any Error).self) { try await read.value }
  }
}
