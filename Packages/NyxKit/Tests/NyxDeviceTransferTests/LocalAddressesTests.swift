import Network
import Testing

@testable import NyxDeviceTransfer

/// The addresses a transfer listens on: what `getifaddrs` offers, less the interfaces that reach
/// the internet through a carrier or a tunnel.
struct LocalAddressesTests {
  private func interface(
    _ name: String, _ address: TransferAddress, up: Bool = true, loopback: Bool = false
  ) -> LocalAddresses.InterfaceAddress {
    LocalAddresses.InterfaceAddress(name: name, address: address, isUp: up, isLoopback: loopback)
  }

  private let wifi = TransferAddress(192, 168, 1, 20)

  @Test("should offer the address of an interface that is up")
  func offersAnInterfaceThatIsUp() {
    #expect(LocalAddresses.ipv4([interface("en0", wifi)], excluding: []) == [wifi])
  }

  @Test("should never offer a cellular or VPN interface, by its name")
  func excludesTunnelAndCellularNames() {
    let cgnat = TransferAddress(10, 64, 3, 9)
    for name in ["pdp_ip0", "pdp_ip3", "utun2", "ipsec0", "ppp0"] {
      #expect(
        LocalAddresses.ipv4([interface(name, cgnat), interface("en0", wifi)], excluding: [])
          == [wifi],
        "\(name)")
    }
  }

  @Test("should keep a hotspot interface the phone serves")
  func keepsTheHotspot() {
    let hotspot = TransferAddress(172, 20, 10, 1)
    #expect(LocalAddresses.ipv4([interface("bridge100", hotspot)], excluding: []) == [hotspot])
  }

  @Test("should leave out an interface the path reports as cellular or other")
  func excludesTheNamesOfThePath() {
    let tunnel = TransferAddress(10, 8, 0, 2)
    let interfaces = [interface("en0", wifi), interface("en7", tunnel)]
    #expect(LocalAddresses.ipv4(interfaces, excluding: ["en7"]) == [wifi])
    #expect(LocalAddresses.ipv4(interfaces, excluding: ["en0", "en7"]).isEmpty)
  }

  @Test("should leave out loopback, the unspecified address and an interface that is down")
  func leavesOutTheRest() {
    let interfaces = [
      interface("lo0", TransferAddress(127, 0, 0, 1), loopback: true),
      interface("en1", TransferAddress(127, 0, 0, 2)),
      interface("en2", TransferAddress(0, 0, 0, 0)),
      interface("en3", TransferAddress(192, 168, 5, 5), up: false),
      interface("en0", wifi),
    ]
    #expect(LocalAddresses.ipv4(interfaces, excluding: []) == [wifi])
  }

  @Test("should offer an address once, in the order of the interfaces")
  func distinctInOrder() {
    let second = TransferAddress(192, 168, 7, 7)
    let interfaces = [interface("en0", wifi), interface("en5", second), interface("en6", wifi)]
    #expect(LocalAddresses.ipv4(interfaces, excluding: []) == [wifi, second])
  }

  @Test("should name the cellular and other interfaces of a path, and no Wi-Fi or Ethernet one")
  func pathTypes() {
    let names = NWPathInterfaceTransports.excludedNames(of: [
      ("en0", .wifi), ("pdp_ip0", .cellular), ("utun3", .other), ("en4", .wiredEthernet),
      ("lo0", .loopback),
    ])
    #expect(names == ["pdp_ip0", "utun3"])
  }

  private struct UnreadablePath: InterfaceTransports {
    func excludedNames() async -> Set<String>? { nil }
  }

  private struct FixedPath: InterfaceTransports {
    let names: Set<String>

    func excludedNames() async -> Set<String>? { names }
  }

  @Test("should offer nothing when the path cannot be read")
  func nothingWithoutAPath() async {
    let source = LocalAddresses.source(
      transports: UnreadablePath(), interfaces: { [interface("en0", wifi)] })
    #expect(await source().isEmpty)
  }

  @Test("should offer what the path leaves")
  func theSourceAppliesThePath() async {
    let tunnel = TransferAddress(10, 8, 0, 2)
    let interfaces = [interface("en0", wifi), interface("en7", tunnel)]
    let source = LocalAddresses.source(
      transports: FixedPath(names: ["en7"]), interfaces: { interfaces })
    #expect(await source() == [wifi])
  }

  @Test(
    "a network holds the addresses its mask shares, and none at all when the mask is no home one",
    arguments: [
      ([255, 255, 255, 0], [192, 168, 1, 99], true),
      ([255, 255, 255, 0], [192, 168, 2, 99], false),
      ([255, 255, 240, 0], [192, 168, 15, 99], true),
      ([255, 0, 0, 0], [192, 9, 9, 9], true),
      ([255, 255, 255, 252], [192, 168, 1, 21], true),
      ([254, 0, 0, 0], [193, 1, 1, 1], false),
      ([255, 255, 255, 255], [192, 168, 1, 20], false),
      ([0, 0, 0, 0], [8, 8, 8, 8], false),
    ] as [([UInt8], [UInt8], Bool)])
  func neighbours(mask: [UInt8], other: [UInt8], held: Bool) {
    let network = LocalNetwork(address: wifi, netmask: TransferAddress(octets: mask))

    #expect(network.holds(TransferAddress(octets: other)) == held)
  }

  @Test("a tunnel, a mobile network and an unread path give no neighbours")
  func networksOfThePath() async {
    var tunnel = interface("en7", TransferAddress(10, 8, 0, 2))
    tunnel.netmask = TransferAddress(255, 255, 255, 0)
    var home = interface("en0", wifi)
    home.netmask = TransferAddress(255, 255, 255, 0)
    let interfaces = [home, tunnel, interface("en1", TransferAddress(192, 168, 7, 7))]

    let read = LocalAddresses.networks(
      transports: FixedPath(names: ["en7"]), interfaces: { interfaces })
    let unread = LocalAddresses.networks(transports: UnreadablePath(), interfaces: { interfaces })

    #expect(await read() == [LocalNetwork(address: wifi, netmask: home.netmask ?? wifi)])
    #expect(await unread().isEmpty)
  }

  @Test("should read the system's interfaces, none of them loopback once filtered")
  func systemInterfaces() {
    let all = LocalAddresses.ipv4(LocalAddresses.systemInterfaces(), excluding: [])
    #expect(all.allSatisfy { !$0.isLoopback && !$0.isAnyLocal })
  }
}
