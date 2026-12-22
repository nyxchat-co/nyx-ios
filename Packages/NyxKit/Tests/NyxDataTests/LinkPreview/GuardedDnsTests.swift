import Testing

@testable import NyxData

/// Which addresses a link preview may be fetched from: public ones only. Nyx-android's
/// `GuardedDnsTest`, the literals read with `inet_pton` where Android's `InetAddress.getByName`
/// reads them.
@Suite(.timeLimit(.minutes(1)))
struct GuardedDnsTests {
  private func refused(_ literal: String) -> Bool { GuardedDns.isRefused(ipAddress(literal)) }

  @Test("refuses private, loopback, link-local, CGNAT, multicast and reserved IPv4 ranges")
  func refusesPrivateAndReservedIPv4Ranges() {
    for literal in [
      "0.0.0.0", "0.1.2.3", "10.0.0.1", "10.255.255.255", "127.0.0.1", "127.1.2.3", "100.64.0.1",
      "100.127.255.254", "169.254.169.254", "172.16.0.1", "172.31.255.255", "192.168.1.1",
      "192.0.0.1", "192.0.2.1", "198.18.0.1", "198.19.255.255", "198.51.100.1", "203.0.113.1",
      "224.0.0.1", "239.255.255.255", "240.0.0.1", "255.255.255.255",
    ] {
      #expect(refused(literal), "\(literal) should be refused")
    }
  }

  @Test("allows public IPv4 addresses next to the refused blocks")
  func allowsPublicIPv4NextToTheRefusedBlocks() {
    for literal in [
      "8.8.8.8", "1.1.1.1", "100.63.255.255", "100.128.0.1", "172.15.255.255", "172.32.0.1",
      "198.17.255.255", "198.20.0.1", "93.184.216.34",
    ] {
      #expect(!refused(literal), "\(literal) should be allowed")
    }
  }

  @Test("refuses loopback, unspecified, ULA, link-local, site-local and multicast IPv6")
  func refusesReservedIPv6() {
    for literal in [
      "::1", "::", "fc00::1", "fd12:3456:789a::1", "fe80::1", "fec0::1", "ff02::1", "2001:db8::1",
    ] {
      #expect(refused(literal), "\(literal) should be refused")
    }
  }

  @Test("refuses IPv6 that wraps a private IPv4 address")
  func refusesIPv6WrappingAPrivateIPv4() {
    for literal in [
      "::ffff:127.0.0.1", "::ffff:10.0.0.1", "::ffff:192.168.1.1", "::ffff:169.254.169.254",
      "::ffff:100.64.0.1", "::127.0.0.1", "64:ff9b::7f00:1", "64:ff9b::a00:1", "2002:7f00:1::1",
      "2002:c0a8:101::1",
    ] {
      #expect(refused(literal), "\(literal) should be refused")
    }
  }

  @Test("allows a public IPv6 address and IPv6 wrapping a public IPv4 address")
  func allowsPublicIPv6() {
    for literal in ["2606:4700:4700::1111", "::ffff:8.8.8.8", "2002:808:808::1"] {
      #expect(!refused(literal), "\(literal) should be allowed")
    }
  }

  @Test("the local-use NAT64 prefix is refused whole, whatever it wraps")
  func refusesTheLocalUseNat64Prefix() {
    #expect(refused("64:ff9b:1::808:808"))
  }

  @Test("an address of any other length is refused")
  func refusesOtherLengths() {
    #expect(GuardedDns.isRefused(IPAddress(bytes: [])))
    #expect(GuardedDns.isRefused(IPAddress(bytes: [8, 8, 8])))
    #expect(GuardedDns.isRefused(IPAddress(bytes: [UInt8](repeating: 8, count: 8))))
  }

  @Test("one refused address among public ones refuses the name")
  func oneRefusedAddressRefusesTheName() async {
    let dns = GuardedDns(delegate: FakeHostResolver([ipAddress("8.8.8.8"), ipAddress("10.0.0.1")]))

    await #expect(throws: LinkFetchError.addressRefused) { try await dns.resolve("example.org") }
  }

  @Test("an empty answer is refused and a public one passes through")
  func anEmptyAnswerIsRefusedAndAPublicOnePasses() async throws {
    await #expect(throws: LinkFetchError.addressRefused) {
      try await GuardedDns(delegate: FakeHostResolver([])).resolve("example.org")
    }
    let addresses = [ipAddress("8.8.8.8")]
    #expect(
      try await GuardedDns(delegate: FakeHostResolver(addresses)).resolve("example.org")
        == addresses)
  }

  @Test("the refusal names no host")
  func theRefusalNamesNoHost() async {
    let dns = GuardedDns(delegate: FakeHostResolver([ipAddress("127.0.0.1")]))

    do {
      _ = try await dns.resolve("secret.example.org")
      Issue.record("expected a refusal")
    } catch {
      #expect(!String(describing: error).contains("secret"))
      #expect(!String(reflecting: error).contains("secret"))
    }
  }

  @Test("refuses an onion name before the delegate, and so the system resolver, is asked")
  func refusesOnionNames() async {
    let delegate = FakeHostResolver([ipAddress("8.8.8.8")])
    let dns = GuardedDns(delegate: delegate)

    for host in [
      "fc5cbqcbiwv3tdg4gt57zrsagc776cg4xsrfsprjg4lbhmouniuc6iid.onion", "x.onion", "X.ONION.",
      "onion",
    ] {
      do {
        _ = try await dns.resolve(host)
        Issue.record("\(host) was resolved")
      } catch {
        #expect((error as? LinkFetchError) == .addressRefused)
      }
    }

    #expect(delegate.asked.isEmpty)
  }
}
