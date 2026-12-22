import Foundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Security
import Testing
import os

@testable import NyxData

/// The fetcher against a local HTTPS server: what it follows, what it refuses and where it stops
/// reading. Nyx-android's `LinkPreviewFetcherTest`, case for case. The server is `LoopbackHTTPServer`
/// on 127.0.0.1 over TLS, the name `localhost` is what the page is asked for and what the
/// certificate vouches for, the resolver hands back the loopback address, and the transport trusts
/// the test certificate alone: the same `NetworkLinkTransport` and the same hand-written HTTP the
/// app runs, nothing of it faked.
@Suite(.timeLimit(.minutes(2)))
struct LinkPreviewFetcherTests {
  private let tls: TestTls
  private let server: LoopbackHTTPServer
  private let thumbInputs = ThumbCounter()
  private let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 9, 9, 9]

  /// Counts the pictures handed to the thumbnailer.
  private final class ThumbCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var inputs = 0
    var count: Int { lock.withLock { inputs } }
    func add() { lock.withLock { inputs += 1 } }
  }

  init() throws {
    tls = try TestTls.localhost()
    server = try LoopbackHTTPServer(tls: tls)
  }

  private func fetcher(resolver: any HostResolver = FakeHostResolver([ipAddress("127.0.0.1")]))
    async throws -> LinkPreviewFetcher
  {
    try await server.start()
    let counter = thumbInputs
    let jpeg = jpeg
    return LinkPreviewFetcher(
      resolver: resolver,
      transport: NetworkLinkTransport(
        trustedAnchors: [tls.certificate], clock: ContinuousClock()),
      policy: LinkUrlPolicy(port: Int(server.portNumber), allowSingleLabelHost: true),
      makeThumb: { _ in
        counter.add()
        return jpeg
      },
      clock: ContinuousClock())
  }

  private func url(_ path: String = "/") -> String {
    "https://localhost:\(server.portNumber)\(path)"
  }

  private func html(_ body: String, type: String = "text/html; charset=utf-8")
    -> LoopbackHTTPServer.Response
  {
    LoopbackHTTPServer.Response(
      200, headers: [("Content-Type", type)], body: Array(body.utf8))
  }

  private func redirect(to target: String) -> LoopbackHTTPServer.Response {
    LoopbackHTTPServer.Response(302, headers: [("Location", target)])
  }

  @Test("builds a preview from the og tags and takes the picture")
  func buildsAPreviewAndTakesThePicture() async throws {
    let fetcher = try await fetcher()
    server.enqueue(
      html(
        "<head><meta property=\"og:title\" content=\"Hello\"><meta property=\"og:description\" content=\"World\"><meta property=\"og:image\" content=\"\(url("/i.png"))\"></head>"
      ))
    server.enqueue(
      LoopbackHTTPServer.Response(200, headers: [("Content-Type", "image/png")], body: jpeg))

    let preview = try await fetcher.fetch(url())

    #expect(preview?.title == "Hello")
    #expect(preview?.pageDescription == "World")
    #expect(preview?.url == url())
    #expect(thumbInputs.count == 1)
    #expect(preview?.thumb == jpeg)
  }

  @Test("sends no cookies, referer or credentials")
  func sendsNoCookiesRefererOrCredentials() async throws {
    let fetcher = try await fetcher()
    server.enqueue(html("<title>T</title>"))

    _ = try await fetcher.fetch(url())

    let request = try await server.takeRequest()
    #expect(request.header("Referer") == nil)
    #expect(request.header("Cookie") == nil)
    #expect(request.header("Authorization") == nil)
    #expect(request.header("Accept") == "text/html")
    #expect(request.header("User-Agent") == "Mozilla/5.0 (iPhone; Mobile)")
    #expect(request.header("Host") == "localhost:\(server.portNumber)")
  }

  @Test("follows three redirects and refuses a fourth")
  func followsThreeRedirectsAndRefusesAFourth() async throws {
    let fetcher = try await fetcher()
    server.enqueue(redirect(to: "/b"))
    server.enqueue(redirect(to: "/c"))
    server.enqueue(redirect(to: "/d"))
    server.enqueue(html("<title>Reached</title>"))
    #expect(try await fetcher.fetch(url("/a"))?.title == "Reached")

    server.enqueue(redirect(to: "/b"))
    server.enqueue(redirect(to: "/c"))
    server.enqueue(redirect(to: "/d"))
    server.enqueue(redirect(to: "/e"))
    server.enqueue(html("<title>Too far</title>"))
    #expect(try await fetcher.fetch(url("/a")) == nil)
  }

  @Test("refuses a redirect to http, to another port, to an address and to user info")
  func refusesBadRedirects() async throws {
    let fetcher = try await fetcher()
    let port = server.portNumber
    for target in [
      "http://localhost:\(port)/b", "https://localhost:1/b", "https://127.0.0.1:\(port)/b",
      "https://user@localhost:\(port)/b",
    ] {
      server.enqueue(redirect(to: target))
      #expect(try await fetcher.fetch(url("/a")) == nil, "\(target)")
    }
    // Each answer was one request: nothing followed any of them
    #expect(server.requestCount == 4)
  }

  @Test("refuses what is not html")
  func refusesWhatIsNotHtml() async throws {
    let fetcher = try await fetcher()
    server.enqueue(html("<title>T</title>", type: "application/json"))

    #expect(try await fetcher.fetch(url()) == nil)
  }

  @Test("refuses a page that answers anything but 200")
  func refusesAPageThatAnswersAnythingBut200() async throws {
    let fetcher = try await fetcher()
    server.enqueue(
      LoopbackHTTPServer.Response(
        404, headers: [("Content-Type", "text/html")], body: Array("<title>T</title>".utf8)))

    #expect(try await fetcher.fetch(url()) == nil)
  }

  @Test("a page without a title makes no preview")
  func aPageWithoutATitleMakesNoPreview() async throws {
    let fetcher = try await fetcher()
    server.enqueue(html("<head><meta name=\"robots\" content=\"x\"></head>"))

    #expect(try await fetcher.fetch(url()) == nil)
  }

  @Test("reads only 512 KiB of a page, so a title after that is never seen")
  func readsOnly512KiBOfAPage() async throws {
    let fetcher = try await fetcher()
    let filler = "<!-- \(String(repeating: "x", count: LinkPreviewFetcher.maxHTMLBytes)) -->"
    server.enqueue(html("<head>\(filler)<title>Late</title></head>"))

    #expect(try await fetcher.fetch(url()) == nil)
  }

  @Test("reads the charset from the meta tag when the header has none")
  func readsTheCharsetFromTheMetaTag() async throws {
    let fetcher = try await fetcher()
    server.enqueue(
      LoopbackHTTPServer.Response(
        200, headers: [("Content-Type", "text/html")],
        body: Array("<meta charset=\"windows-1251\"><title>".utf8) + [0xCF, 0xF0]
          + Array("</title>".utf8)))

    #expect(try await fetcher.fetch(url())?.title == "\u{041F}\u{0440}")
  }

  @Test("the charset of the header wins over the one in the page")
  func theHeaderCharsetWins() async throws {
    let fetcher = try await fetcher()
    server.enqueue(
      LoopbackHTTPServer.Response(
        200, headers: [("Content-Type", "text/html; charset=windows-1251")],
        body: Array("<meta charset=\"utf-8\"><title>".utf8) + [0xCF, 0xF0] + Array("</title>".utf8))
    )

    #expect(try await fetcher.fetch(url())?.title == "\u{041F}\u{0440}")
  }

  @Test("an invalid byte in a declared UTF-8 page is a replacement character, not a failure")
  func anInvalidByteIsAReplacement() async throws {
    let fetcher = try await fetcher()
    server.enqueue(
      LoopbackHTTPServer.Response(
        200, headers: [("Content-Type", "text/html; charset=utf-8")],
        body: Array("<title>a".utf8) + [0xFF] + Array("b</title>".utf8)))

    #expect(try await fetcher.fetch(url())?.title == "a\u{FFFD}b")
  }

  @Test("drops a picture over 2 MiB and keeps the title")
  func dropsAPictureOver2MiB() async throws {
    let fetcher = try await fetcher()
    server.enqueue(
      html("<title>T</title><meta property=\"og:image\" content=\"\(url("/i.jpg"))\">"))
    server.enqueue(
      LoopbackHTTPServer.Response(
        200, headers: [("Content-Type", "image/jpeg")],
        body: [UInt8](repeating: 0, count: LinkPreviewFetcher.maxImageBytes + 1)))

    let preview = try await fetcher.fetch(url())

    #expect(preview?.title == "T")
    #expect(preview?.thumb == nil)
    #expect(thumbInputs.count == 0)
  }

  @Test("a picture of exactly 2 MiB is taken")
  func aPictureOfExactly2MiBIsTaken() async throws {
    let fetcher = try await fetcher()
    server.enqueue(
      html("<title>T</title><meta property=\"og:image\" content=\"\(url("/i.jpg"))\">"))
    server.enqueue(
      LoopbackHTTPServer.Response(
        200, headers: [("Content-Type", "image/jpeg")],
        body: [UInt8](repeating: 0, count: LinkPreviewFetcher.maxImageBytes)))

    #expect(try await fetcher.fetch(url())?.thumb == jpeg)
    #expect(thumbInputs.count == 1)
  }

  @Test("an image that is not an image type is not taken")
  func anImageThatIsNotAnImageTypeIsNotTaken() async throws {
    let fetcher = try await fetcher()
    server.enqueue(html("<title>T</title><meta property=\"og:image\" content=\"\(url("/i"))\">"))
    server.enqueue(html("<html>"))

    #expect(try await fetcher.fetch(url())?.thumb == nil)
    #expect(thumbInputs.count == 0)
  }

  @Test("refuses a start url that is http, has user info or is an address")
  func refusesABadStartUrl() async throws {
    let fetcher = try await fetcher()
    let port = server.portNumber
    for start in [
      "http://localhost:\(port)/", "https://u:p@localhost:\(port)/",
      "https://127.0.0.1:\(port)/", "https://[::1]:\(port)/",
    ] {
      #expect(try await fetcher.fetch(start) == nil, "\(start)")
    }
    #expect(server.requestCount == 0)
  }

  @Test("the guarded resolver stops a name that resolves to a private address")
  func theGuardedResolverStopsAPrivateAddress() async throws {
    let guarded = try await fetcher(
      resolver: GuardedDns(delegate: FakeHostResolver([ipAddress("127.0.0.1")])))
    server.enqueue(html("<title>T</title>"))

    #expect(try await guarded.fetch(url()) == nil)
    #expect(server.requestCount == 0)
  }

  @Test("a certificate that does not vouch for the host ends the fetch with no preview")
  func anUntrustedCertificateMakesNoPreview() async throws {
    try await server.start()
    let untrusting = LinkPreviewFetcher(
      resolver: FakeHostResolver([ipAddress("127.0.0.1")]),
      transport: NetworkLinkTransport(trustedAnchors: [], clock: ContinuousClock()),
      policy: LinkUrlPolicy(port: Int(server.portNumber), allowSingleLabelHost: true),
      makeThumb: { _ in nil }, clock: ContinuousClock())
    server.enqueue(html("<title>T</title>"))

    #expect(try await untrusting.fetch(url()) == nil)
  }

  @Test("a request to a loopback server answered 3xx is never followed to where it points")
  func aRedirectToAnotherLoopbackServerIsNotFollowed() async throws {
    let fetcher = try await fetcher()
    server.enqueue(redirect(to: "https://localhost:1/steal"))

    #expect(try await fetcher.fetch(url()) == nil)
    #expect(server.requestCount == 1)
  }

  @Test("a page that stalls is given up on once the call timeout has passed")
  func aStallingPageIsGivenUpOn() async throws {
    try await server.start()
    let clock = TestClock()
    let stalling = LinkPreviewFetcher(
      resolver: FakeHostResolver([ipAddress("127.0.0.1")]),
      transport: NetworkLinkTransport(trustedAnchors: [tls.certificate], clock: clock),
      policy: LinkUrlPolicy(port: Int(server.portNumber), allowSingleLabelHost: true),
      makeThumb: { _ in nil }, clock: clock)
    var response = html("<title>T</title>")
    response.withholdsHead = true
    server.enqueue(response)

    let result = Task { try await stalling.fetch(url()) }
    _ = try await server.takeRequest()
    // The connect, the read and the call each hold a sleeper; ten seconds passes them all
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: LinkPreviewFetcher.callTimeout)

    #expect(try await result.value == nil)
  }

  @Test("readAtMost fails on one byte more only when asked to")
  func readAtMostFailsOnOneByteMoreOnlyWhenAsked() async throws {
    func body(_ count: Int) -> FakeLinkBody { FakeLinkBody([UInt8](repeating: 0, count: count)) }

    #expect(try await body(10).readAtMost(10, failOnMore: true)?.count == 10)
    #expect(try await body(11).readAtMost(10, failOnMore: true) == nil)
    #expect(try await body(11).readAtMost(10, failOnMore: false)?.count == 10)
    #expect(try await body(4).readAtMost(10, failOnMore: true)?.count == 4)
  }
}

/// What the fetcher hands the transport, through a fake: the vetted addresses and nothing else, one
/// resolution per hop.
@Suite(.timeLimit(.minutes(1)))
struct LinkPreviewFetcherWiringTests {
  private let policy = LinkUrlPolicy()

  private func fetcher(
    resolver: FakeHostResolver, transport: FakeLinkTransport,
    makeThumb: @escaping @Sendable ([UInt8]) async throws -> [UInt8]? = { _ in nil }
  ) -> LinkPreviewFetcher {
    LinkPreviewFetcher(
      resolver: resolver, transport: transport, policy: policy, makeThumb: makeThumb,
      clock: ContinuousClock())
  }

  @Test("the transport is handed the addresses the resolver vetted, and the name is resolved first")
  func theTransportGetsTheVettedAddresses() async throws {
    let vetted = [ipAddress("93.184.216.34"), ipAddress("2606:4700:4700::1111")]
    let resolver = FakeHostResolver([])
    resolver.answer("example.org", with: vetted)
    let transport = FakeLinkTransport { _ in .page("<title>T</title>") }

    let preview = try await fetcher(resolver: resolver, transport: transport).fetch(
      "https://example.org/a")

    #expect(preview?.title == "T")
    #expect(resolver.asked == ["example.org"])
    #expect(transport.recorded.map(\.addresses) == [vetted])
    #expect(transport.recorded.first?.request.url.host == "example.org")
  }

  @Test("a redirect to another host is resolved again, and dialled at its own addresses")
  func aRedirectIsResolvedAgain() async throws {
    let resolver = FakeHostResolver([])
    resolver.answer("example.org", with: [ipAddress("93.184.216.34")])
    resolver.answer("other.example", with: [ipAddress("1.1.1.1")])
    let transport = FakeLinkTransport { request in
      request.url.host == "example.org"
        ? .redirect(to: "https://other.example/b") : .page("<title>Moved</title>")
    }

    let preview = try await fetcher(resolver: resolver, transport: transport).fetch(
      "https://example.org/a")

    #expect(preview?.title == "Moved")
    #expect(resolver.asked == ["example.org", "other.example"])
    #expect(
      transport.recorded.map(\.addresses) == [[ipAddress("93.184.216.34")], [ipAddress("1.1.1.1")]])
  }

  @Test("a resolver that refuses its host ends the fetch before the transport is asked")
  func aRefusedHostNeverReachesTheTransport() async throws {
    let resolver = FakeHostResolver([ipAddress("10.0.0.1")])
    let transport = FakeLinkTransport { _ in .page("<title>T</title>") }
    let guarded = LinkPreviewFetcher.production(
      resolver: resolver, transport: transport, gate: ClearnetGate(torRoute: { false }),
      makeThumb: { _ in nil }, clock: ContinuousClock())

    #expect(try await guarded.fetch("https://example.org/a") == nil)
    #expect(transport.recorded.isEmpty)
  }

  @Test("a fetch under way when Tor is turned on stops before its next request and its lookup")
  func aClosedGateStopsTheNextRequest() async throws {
    let resolver = FakeHostResolver([ipAddress("93.184.216.34")])
    let tor = OSAllocatedUnfairLock(initialState: false)
    let transport = FakeLinkTransport { _ in
      tor.withLock { $0 = true }
      return .redirect(to: "/b")
    }
    let production = LinkPreviewFetcher.production(
      resolver: resolver, transport: transport,
      gate: ClearnetGate(torRoute: { tor.withLock { $0 } }), makeThumb: { _ in nil },
      clock: ContinuousClock())

    #expect(try await production.fetch("https://example.org/a") == nil)
    #expect(transport.recorded.count == 1)
    #expect(resolver.asked == ["example.org"])
  }

  @Test("every redirect body is closed, the page's too")
  func everyBodyIsClosed() async throws {
    let resolver = FakeHostResolver([ipAddress("93.184.216.34")])
    let redirect = LinkResponse.redirect(to: "/b")
    let page = LinkResponse.page("<title>T</title>")
    let queue = ResponseQueue([redirect, page])
    let transport = FakeLinkTransport { _ in queue.next() }

    _ = try await fetcher(resolver: resolver, transport: transport).fetch("https://example.org/a")

    #expect((redirect.body as? FakeLinkBody)?.isClosed == true)
    #expect((page.body as? FakeLinkBody)?.isClosed == true)
  }

  @Test("a transport that fails gives no preview, and a cancelled caller is cancelled")
  func failureAndCancellation() async throws {
    let resolver = FakeHostResolver([ipAddress("93.184.216.34")])
    let failing = FakeLinkTransport { _ in throw LinkFetchError.connectFailed }
    #expect(
      try await fetcher(resolver: resolver, transport: failing).fetch("https://example.org/a")
        == nil)

    let transport = FakeLinkTransport { _ in .page("<title>T</title>") }
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await fetcher(resolver: resolver, transport: transport).fetch(
        "https://example.org/a")
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(transport.recorded.isEmpty)
  }

  @Test("the picture is fetched from its own address, with an image accept, and handed on")
  func thePictureIsFetchedAndHandedOn() async throws {
    let resolver = FakeHostResolver([ipAddress("93.184.216.34")])
    let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 1, 2]
    let transport = FakeLinkTransport { request in
      request.url.path == "/i.jpg"
        ? LinkResponse(
          head: LinkResponseHead(
            status: 200, headers: [.init(name: "Content-Type", value: "image/jpeg")]),
          body: FakeLinkBody(jpeg))
        : .page(
          "<title>T</title><meta property=\"og:image\" content=\"https://example.org/i.jpg\">")
    }
    let seen = ThumbInput()

    let preview = try await fetcher(
      resolver: resolver, transport: transport,
      makeThumb: { bytes in
        seen.set(bytes)
        return [7]
      }
    ).fetch("https://example.org/a")

    #expect(preview?.thumb == [7])
    #expect(seen.value == jpeg)
    #expect(transport.recorded.map(\.request.accept) == ["text/html", "image/jpeg,image/png"])
  }

  @Test("the app's production factory dials only after GuardedDns, on port 443")
  func theProductionFactoryIsGuarded() async throws {
    let transport = FakeLinkTransport { _ in .page("<title>T</title>") }
    let resolver = FakeHostResolver([ipAddress("93.184.216.34")])
    let production = LinkPreviewFetcher.production(
      resolver: resolver, transport: transport, gate: ClearnetGate(torRoute: { false }),
      makeThumb: { _ in nil }, clock: ContinuousClock())

    #expect(try await production.fetch("https://example.org:8443/a") == nil)
    #expect(try await production.fetch("https://localhost/a") == nil)
    #expect(try await production.fetch("https://example.org/a")?.title == "T")
    #expect(resolver.asked == ["example.org"])
  }
}

private final class ResponseQueue: @unchecked Sendable {
  private let lock = NSLock()
  private var responses: [LinkResponse]

  init(_ responses: [LinkResponse]) { self.responses = responses }

  func next() -> LinkResponse { lock.withLock { responses.removeFirst() } }
}

private final class ThumbInput: @unchecked Sendable {
  private let lock = NSLock()
  private var bytes: [UInt8]?

  var value: [UInt8]? { lock.withLock { bytes } }

  func set(_ new: [UInt8]) { lock.withLock { bytes = new } }
}
