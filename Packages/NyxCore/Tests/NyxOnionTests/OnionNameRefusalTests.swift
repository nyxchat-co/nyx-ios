import Foundation
import NyxFixtures
import Testing
import os

@testable import NyxOnion

/// `OnionNameRefusal`: a session that lists it first never hands an onion name to the resolver.
/// The port of nyx-android's `OnionDnsRatchetTest`, `NoOnionDns` cases and the onion case of
/// `GuardedDnsTest`.
@Suite(.timeLimit(.minutes(1)))
struct OnionNameRefusalTests {
  /// Records the host of every request that got past the refusal, answering them all `200`.
  final class Passed: URLProtocol, @unchecked Sendable {
    private static let hosts = OSAllocatedUnfairLock(initialState: [String]())

    static var seen: [String] { hosts.withLock { $0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      Self.hosts.withLock { $0.append(request.url?.host(percentEncoded: false) ?? "") }
      if let url = request.url,
        let response = HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
      {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      }
      client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
  }

  private func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Passed.self]
    OnionNameRefusal.install(in: configuration)
    return URLSession(configuration: configuration)
  }

  @Test("an onion name fails as an unknown host and never reaches the next protocol")
  func onionNameRefused() async throws {
    let session = session()
    defer { session.invalidateAndCancel() }

    for name in [OnionFixtures.live, "X.ONION.", "a.b.onion"] {
      let url = try #require(URL(string: "http://\(name)/orgs"))
      do {
        _ = try await session.data(from: url)
        Issue.record("\(name.prefix(8)) was answered")
      } catch let error as URLError {
        #expect(error.code == .cannotFindHost)
      }
    }

    #expect(!Passed.seen.contains { OnionHosts.isOnionName($0) })
  }

  @Test("an ordinary name still goes on to the session's own protocols")
  func ordinaryNamePasses() async throws {
    let session = session()
    defer { session.invalidateAndCancel() }

    let (_, response) = try await session.data(
      from: try #require(URL(string: "https://mediator.nyxchat.co/x")))

    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(Passed.seen.contains("mediator.nyxchat.co"))
  }

  @Test("installing it twice lists it once, ahead of the others")
  func installedOnce() {
    let configuration = URLSessionConfiguration.ephemeral
    OnionNameRefusal.install(in: configuration)
    OnionNameRefusal.install(in: configuration)

    let classes = configuration.protocolClasses ?? []
    #expect(classes.first == OnionNameRefusal.self)
    #expect(classes.filter { $0 == OnionNameRefusal.self }.count == 1)
    #expect(classes.count > 1)
  }
}
