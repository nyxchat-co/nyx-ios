import CoreGraphics
import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import UIKit
import os

@testable import NyxAttachments

/// `OrgLogoFetcher`: a logo is fetched from the mediator's origin alone, by its path through the
/// directory transport (the onion service, stood in for by a stub), with no redirect, at most
/// 256 KiB, only if it is a JPEG or a PNG, and decoded behind the hardened decoder. The port of
/// nyx-android's `OrgLogoFetcherTest`.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct OrgLogoFetcherTests {
  static let origin = "https://mediator.nyxchat.co"
  static let logoURL = URL(string: "\(origin)/orgs/acme/logo.png") ?? URL(filePath: "/")

  /// Where the stub transport sends a path: the onion service.
  static let onion = "http://onion.test"
  static let onionLogoURL = URL(string: "\(onion)/orgs/acme/logo.png") ?? URL(filePath: "/")

  private enum Answer: Sendable {
    case response(status: Int, headers: [String: String], body: Data)
    case redirect(to: URL)
    case fail
  }

  private struct StubState {
    var requests: [URLRequest] = []
    var answer: Answer = .fail
  }

  private static let stub = OSAllocatedUnfairLock(initialState: StubState())

  private final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
      let answer = OrgLogoFetcherTests.stub.withLock { state in
        state.requests.append(request)
        return state.answer
      }
      let url = request.url ?? URL(filePath: "/")
      switch answer {
      case .fail:
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      case .redirect(let target):
        guard
          let response = HTTPURLResponse(
            url: url, statusCode: 302, httpVersion: "HTTP/1.1",
            headerFields: ["Location": target.absoluteString])
        else { return }
        client?.urlProtocol(
          self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
      case .response(let status, let headers, let body):
        guard
          let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
      }
    }
  }

  private static func fetcher(
    origin: String? = origin, _ answer: Answer, cache: OrgLogoCache = OrgLogoCache()
  ) -> OrgLogoFetcher {
    stub.withLock { $0 = StubState(requests: [], answer: answer) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    // The stub's redirect never finishes its body, so a refused one ends by this timeout
    configuration.timeoutIntervalForRequest = 1
    return OrgLogoFetcher(
      transport: LocalDirectoryTransport(
        base: { onion },
        session: URLSession(
          configuration: configuration, delegate: RedirectRefusal(), delegateQueue: nil)),
      originConfig: MediatorOriginConfig(origin: origin), decoder: HardenedImageDecoder(),
      cache: cache, log: NyxLog(.whistles))
  }

  private static var requests: [URLRequest] { stub.withLock { $0.requests } }

  private static func ok(_ body: Data, headers: [String: String] = [:]) -> Answer {
    .response(status: 200, headers: headers, body: body)
  }

  private static func png(width: Int = 100, height: Int = 50) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
      .pngData { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      }
  }

  private static func jpeg() -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format)
      .jpegData(withCompressionQuality: 0.8) { context in
        UIColor.blue.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
      }
  }

  // MARK: - What it fetches

  @Test("should fetch a PNG from the mediator origin and decode it no larger than asked")
  func fetchesAPNG() async throws {
    let fetcher = Self.fetcher(Self.ok(Self.png()))

    let image = try #require(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20))

    #expect(max(image.width, image.height) <= 20)
    #expect(image.width == 20 && image.height == 10)
    let request = try #require(Self.requests.first)
    #expect(Self.requests.count == 1)
    #expect(request.url == Self.onionLogoURL)
    #expect(request.httpMethod == "GET")
    #expect(request.value(forHTTPHeaderField: "Accept") == "image/jpeg, image/png")
  }

  @Test("should ask the onion service for the path and the query of the URL, and never its host")
  func asksByPath() async throws {
    let fetcher = Self.fetcher(Self.ok(Self.png()))
    let url = try #require(URL(string: "\(Self.origin)/orgs/acme/logo.png?v=3&size=2%2B"))

    #expect(await fetcher.logo(at: url, maxPixelSize: 20) != nil)

    #expect(
      Self.requests.map(\.url?.absoluteString) == ["\(Self.onion)/orgs/acme/logo.png?v=3&size=2%2B"]
    )
  }

  @Test("should fetch a JPEG, whatever its Content-Type says")
  func fetchesAJPEG() async throws {
    let fetcher = Self.fetcher(Self.ok(Self.jpeg(), headers: ["Content-Type": "text/plain"]))

    let image = try #require(await fetcher.logo(at: Self.logoURL, maxPixelSize: 32))

    #expect(image.width == 32 && image.height == 32)
  }

  @Test("should read the origin's port and case as the origin names them")
  func originPortAndCase() async throws {
    let fetcher = Self.fetcher(
      origin: "https://Mediator.NyxChat.co:8443", Self.ok(Self.png()))

    #expect(
      await fetcher.logo(
        at: try #require(URL(string: "https://mediator.nyxchat.co:8443/a.png")), maxPixelSize: 20)
        != nil)
    #expect(
      await fetcher.logo(
        at: try #require(URL(string: "https://mediator.nyxchat.co/a.png")), maxPixelSize: 20)
        == nil)
    #expect(Self.requests.count == 1)
  }

  // MARK: - What it refuses before a connection opens

  @Test("should fetch nothing from any URL that is not https on the mediator origin")
  func refusesOtherURLs() async throws {
    let fetcher = Self.fetcher(Self.ok(Self.png()))

    for text in [
      "http://mediator.nyxchat.co/a.png", "https://evil.example/a.png",
      "https://a.mediator.nyxchat.co/a.png", "https://mediator.nyxchat.co:444/a.png",
      "https://user@mediator.nyxchat.co/a.png", "https://user:pw@mediator.nyxchat.co/a.png",
      "file:///tmp/a.png", "data:image/png;base64,AA==", "https://storage.googleapis.com/a.png",
    ] {
      let url = try #require(URL(string: text))

      #expect(await fetcher.logo(at: url, maxPixelSize: 20) == nil, "\(text)")
    }
    #expect(Self.requests.isEmpty)
  }

  @Test("should fetch nothing when the build has no HTTPS mediator origin")
  func noOrigin() async {
    for origin in [nil, "", "http://mediator.nyxchat.co", "mediator.nyxchat.co"] {
      let fetcher = Self.fetcher(origin: origin, Self.ok(Self.png()))

      #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil, "\(origin ?? "nil")")
      #expect(Self.requests.isEmpty)
    }
  }

  // MARK: - What it refuses of the answer

  @Test("should refuse any status but 200")
  func onlyOK() async {
    for status in [201, 204, 301, 304, 403, 500] {
      let fetcher = Self.fetcher(.response(status: status, headers: [:], body: Self.png()))

      #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil, "\(status)")
    }
  }

  @Test("should follow no redirect, to the mediator itself or anywhere else")
  func noRedirects() async throws {
    for target in ["https://mediator.nyxchat.co/other.png", "https://evil.example/a.png"] {
      let fetcher = Self.fetcher(.redirect(to: try #require(URL(string: target))))

      #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil, "\(target)")
      #expect(Self.requests.map(\.url) == [Self.onionLogoURL], "\(target)")
    }
  }

  @Test("should refuse a Content-Length over 256 KiB, and a body that grows past it")
  func sizeCap() async {
    let big = Data(repeating: 0, count: OrgLogoFetcher.maxBytes + 1)
    #expect(
      await Self.fetcher(Self.ok(Self.png(), headers: ["Content-Length": "\(big.count)"]))
        .logo(at: Self.logoURL, maxPixelSize: 20) == nil)
    #expect(
      await Self.fetcher(Self.ok(big)).logo(at: Self.logoURL, maxPixelSize: 20) == nil)
  }

  @Test("should refuse what is not a JPEG or a PNG, or does not decode")
  func format() async {
    let gif = Data("GIF89a".utf8) + Data(repeating: 0, count: 64)
    let webp = Data("RIFF".utf8) + Data(count: 4) + Data("WEBPVP8 ".utf8) + Data(count: 32)
    let truncated = Self.png().prefix(40)
    for body in [Data(), Data("not an image".utf8), gif, webp, Data(truncated)] {
      let fetcher = Self.fetcher(Self.ok(body, headers: ["Content-Type": "image/png"]))

      #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil)
    }
  }

  @Test("should fail quietly when the request fails")
  func failure() async {
    let fetcher = Self.fetcher(.fail)

    #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil)
    #expect(Self.requests.count == 1)
  }

  // MARK: - What it keeps in memory

  @Test("should send nothing for a logo it fetched before, and give the same picture")
  func secondRequestIsServedFromMemory() async throws {
    let fetcher = Self.fetcher(Self.ok(Self.png()))

    let first = try #require(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20))
    let second = try #require(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20))

    #expect(Self.requests.count == 1)
    #expect(first === second)
    #expect(fetcher.cachedLogo(at: Self.logoURL, maxPixelSize: 20) === first)
  }

  @Test("should have nothing in memory for a logo it was not asked for, at that size")
  func cacheIsKeyedByUrlAndSize() async throws {
    let fetcher = Self.fetcher(Self.ok(Self.png()))
    let other = try #require(URL(string: "\(Self.origin)/orgs/other/logo.png"))
    _ = await fetcher.logo(at: Self.logoURL, maxPixelSize: 20)

    #expect(fetcher.cachedLogo(at: other, maxPixelSize: 20) == nil)
    #expect(fetcher.cachedLogo(at: Self.logoURL, maxPixelSize: 40) == nil)
    _ = await fetcher.logo(at: Self.logoURL, maxPixelSize: 40)
    #expect(Self.requests.count == 2)
  }

  @Test("should ask once for a logo the mediator answered 404 for, and again for any other failure")
  func missingLogoIsAskedOnce() async {
    let answers: [(Int, Int)] = [(404, 1), (403, 2), (500, 2)]
    for (status, requests) in answers {
      let fetcher = Self.fetcher(.response(status: status, headers: [:], body: Data()))

      #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil)
      #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil)

      #expect(Self.requests.count == requests, "\(status)")
    }
  }

  @Test("should not keep a failure, so the next request tries again")
  func failuresAreNotKept() async {
    let fetcher = Self.fetcher(.fail)

    #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil)
    #expect(await fetcher.logo(at: Self.logoURL, maxPixelSize: 20) == nil)

    #expect(Self.requests.count == 2)
    #expect(fetcher.cachedLogo(at: Self.logoURL, maxPixelSize: 20) == nil)
  }

  @Test("should ask again once the cache is emptied, as the app lock empties it")
  func clearEmptiesTheCache() async {
    let cache = OrgLogoCache()
    let fetcher = Self.fetcher(Self.ok(Self.png()), cache: cache)
    _ = await fetcher.logo(at: Self.logoURL, maxPixelSize: 20)

    cache.clear()

    #expect(fetcher.cachedLogo(at: Self.logoURL, maxPixelSize: 20) == nil)
    _ = await fetcher.logo(at: Self.logoURL, maxPixelSize: 20)
    #expect(Self.requests.count == 2)
  }

  @Test("should ask again for a logo answered 404 once the lock or a refresh forgets it")
  func forgottenMissesAreAskedAgain() async {
    let forgetters: [(String, (OrgLogoCache) -> Void)] = [
      ("lock", { $0.clear() }), ("directory refresh", { $0.forgetMisses() }),
    ]
    for (name, forget) in forgetters {
      let cache = OrgLogoCache()
      let fetcher = Self.fetcher(.response(status: 404, headers: [:], body: Data()), cache: cache)
      _ = await fetcher.logo(at: Self.logoURL, maxPixelSize: 20)

      forget(cache)
      _ = await fetcher.logo(at: Self.logoURL, maxPixelSize: 20)

      #expect(Self.requests.count == 2, "\(name)")
    }
  }

  @Test("should read a size past the decoder's cap as the cap, so one picture serves both")
  func sizesPastTheCapShareAnEntry() async {
    let fetcher = Self.fetcher(Self.ok(Self.png()))
    _ = await fetcher.logo(at: Self.logoURL, maxPixelSize: OrgLogoFetcher.maxSide + 1)

    #expect(
      fetcher.cachedLogo(at: Self.logoURL, maxPixelSize: OrgLogoFetcher.maxSide + 500) != nil)
    #expect(fetcher.cachedLogo(at: Self.logoURL, maxPixelSize: OrgLogoFetcher.maxSide) != nil)
  }
}
