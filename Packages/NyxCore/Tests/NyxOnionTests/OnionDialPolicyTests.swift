import Foundation
import NyxFixtures
import Testing

@testable import NyxOnion

/// `OnionDialPolicy`: only `http` or `ws` to a baked onion host on port 80 may go to Tor's SOCKS
/// port. The port of the policy cases of nyx-android's `TorHttpTest`.
@Suite
struct OnionDialPolicyTests {
  private let host = OnionFixtures.live

  private func refusal(_ text: String, hosts: OnionHosts = OnionFixtures.hosts) throws -> String? {
    OnionDialPolicy.refusal(for: try #require(URL(string: text)), hosts: hosts)
  }

  @Test("http and ws to a baked host on port 80, with or without the port written, pass")
  func bakedHostsPass() throws {
    for url in [
      "http://\(host)/orgs", "http://\(host):80/orgs", "ws://\(host)/ws", "ws://\(host):80/ws",
      "http://\(OnionFixtures.spare)/orgs", "HTTP://\(host.uppercased())/orgs",
    ] {
      #expect(try refusal(url) == nil, "\(url.prefix(24))")
    }
  }

  @Test("a host that is not baked is refused: another onion, a subdomain, the mediator, an address")
  func otherHostsRefused() throws {
    for url in [
      "http://\(OnionFixtures.third)/orgs", "http://www.\(host)/orgs", "http://x.\(host)/orgs",
      "http://mediator.nyxchat.co/orgs", "http://127.0.0.1:8080/orgs", "http://localhost/orgs",
      "http://203.0.113.9/orgs", "http://\(host)./orgs", "/orgs",
    ] {
      #expect(try refusal(url) != nil, "\(url.prefix(24))")
    }
  }

  @Test("https, wss, another scheme or another port is refused")
  func schemeAndPortRefused() throws {
    for url in [
      "https://\(host)/orgs", "wss://\(host)/ws", "http://\(host):8080/orgs",
      "http://\(host):443/orgs", "https://\(host):80/orgs", "ftp://\(host)/orgs",
      "ws://\(host):81/ws",
    ] {
      #expect(try refusal(url) != nil, "\(url.prefix(24))")
    }
  }

  @Test("a build with no onion host refuses every request")
  func noHostsRefusesAll() throws {
    #expect(try refusal("http://\(host)/orgs", hosts: .none) != nil)
  }

  @Test("the reasons name no host")
  func reasonsNameNoHost() throws {
    let reason = try #require(try refusal("http://secret.example/orgs"))

    #expect(!reason.contains("secret.example"))
    #expect(try !#require(try refusal("https://\(host)/orgs")).contains(host))
  }
}
