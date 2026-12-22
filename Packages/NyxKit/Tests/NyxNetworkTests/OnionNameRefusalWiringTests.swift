import Foundation
import NyxOnion
import Testing

@testable import NyxNetwork

/// The pinned session never hands an onion name to the system resolver (nyx-android's
/// `OnionDnsRatchetTest` for the shared client): only Tor resolves one, behind `TorHttp`.
@Suite(.timeLimit(.minutes(1)))
struct OnionNameRefusalWiringTests {
  private let onion = "http://fc5cbqcbiwv3tdg4gt57zrsagc776cg4xsrfsprjg4lbhmouniuc6iid.onion/orgs"

  @Test("the session configuration lists the onion refusal before every system protocol")
  func refusalComesFirst() {
    let configuration = NetworkConfig.sessionConfiguration(userAgent: "Nyx-iOS/test")

    #expect(configuration.protocolClasses?.first == OnionNameRefusal.self)
    #expect(configuration.protocolClasses?.filter { $0 == OnionNameRefusal.self }.count == 1)
  }

  @Test(
    "a request over the app's configuration for an onion name fails as an unresolvable host, with no lookup"
  )
  func requestIsRefused() async throws {
    let session = URLSession(
      configuration: NetworkConfig.sessionConfiguration(userAgent: "Nyx-iOS/test"))
    defer { session.invalidateAndCancel() }

    do {
      _ = try await session.data(from: try #require(URL(string: onion)))
      Issue.record("an onion name was fetched")
    } catch let error as URLError {
      #expect(error.code == .cannotFindHost)
    }
  }
}
