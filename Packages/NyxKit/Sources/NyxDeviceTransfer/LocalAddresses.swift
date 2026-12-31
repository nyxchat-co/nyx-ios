import Foundation
import Network
import NyxNetwork
import NyxTransferProtocol

/// The IPv4 network an interface of this phone is on: its own address and the mask it shares with
/// its neighbours.
struct LocalNetwork: Sendable, Equatable {
  /// A shorter prefix is no home network, and a longer one has no neighbours.
  static let neighbours = 8...30

  let address: TransferAddress
  let netmask: TransferAddress

  func holds(_ other: TransferAddress) -> Bool {
    let bits = netmask.octets.reduce(0) { $0 + $1.nonzeroBitCount }
    guard Self.neighbours.contains(bits) else { return false }
    return zip(zip(address.octets, other.octets), netmask.octets).allSatisfy { pair, mask in
      pair.0 & mask == pair.1 & mask
    }
  }
}

/// The IPv4 addresses of this phone's interfaces that a transfer may listen on: Android's
/// `LocalAddresses`.
///
/// `PrivateLan` alone is not enough on iOS: a carrier's CGNAT hands out 10.x addresses on the
/// cellular interface, which the policy allows. An interface is left out when
///
/// - its name starts with one of `excludedPrefixes`: `pdp_ip` (cellular), `utun` and `ipsec` (VPN
///   tunnels) and `ppp`, or
/// - it is one of the names `InterfaceTransports` reports for a cellular or `other` network, the
///   type of a VPN's tunnel, or
/// - it is down, not running or loopback.
///
/// A hotspot the phone serves is its own interface, `bridge100`, and stays.
enum LocalAddresses {
  static let excludedPrefixes = ["pdp_ip", "utun", "ipsec", "ppp"]

  /// One IPv4 address of an interface.
  struct InterfaceAddress: Sendable, Equatable {
    let name: String
    let address: TransferAddress
    let isUp: Bool
    let isLoopback: Bool

    /// The subnet mask, when the system reports one.
    var netmask: TransferAddress?
  }

  /// The address source of a device: the interfaces of the system, without the ones `transports`
  /// reports. Nothing when `transports` cannot say, so that a path left unread leaves no
  /// listener on a cellular or VPN interface.
  static func source(
    transports: any InterfaceTransports = NWPathInterfaceTransports(),
    interfaces: @escaping @Sendable () -> [InterfaceAddress] = systemInterfaces
  ) -> @Sendable () async -> [TransferAddress] {
    return {
      guard let excluded = await transports.excludedNames() else { return [] }
      return ipv4(interfaces(), excluding: excluded)
    }
  }

  /// The addresses of `interfaces` that are up and not loopback, unspecified, named by
  /// `excludedPrefixes` or in `excluded`, each once, in the order of the interfaces.
  static func ipv4(_ interfaces: [InterfaceAddress], excluding excluded: Set<String>)
    -> [TransferAddress]
  {
    var seen = Set<TransferAddress>()
    return usable(interfaces, excluding: excluded).map(\.address).filter {
      seen.insert($0).inserted
    }
  }

  /// The networks this phone has neighbours on. A tunnel or a mobile network has none, whatever
  /// addresses it uses; nothing when `transports` cannot say which those are.
  static func networks(
    transports: any InterfaceTransports = NWPathInterfaceTransports(),
    interfaces: @escaping @Sendable () -> [InterfaceAddress] = systemInterfaces
  ) -> @Sendable () async -> [LocalNetwork] {
    return {
      guard let excluded = await transports.excludedNames() else { return [] }
      return usable(interfaces(), excluding: excluded).compactMap { interface in
        interface.netmask.map { LocalNetwork(address: interface.address, netmask: $0) }
      }
    }
  }

  private static func usable(_ interfaces: [InterfaceAddress], excluding excluded: Set<String>)
    -> [InterfaceAddress]
  {
    interfaces.filter { interface in
      interface.isUp && !interface.isLoopback && !interface.address.isLoopback
        && !interface.address.isAnyLocal && !excluded.contains(interface.name)
        && !excludedPrefixes.contains(where: interface.name.hasPrefix)
    }
  }

  /// The system's interfaces: the IPv4 entries of `getifaddrs`.
  @Sendable
  static func systemInterfaces() -> [InterfaceAddress] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return [] }
    defer { freeifaddrs(head) }
    var found: [InterfaceAddress] = []
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let flags = Int32(entry.pointee.ifa_flags)
      guard let socket = entry.pointee.ifa_addr, socket.pointee.sa_family == sa_family_t(AF_INET)
      else { continue }
      found.append(
        InterfaceAddress(
          name: String(cString: entry.pointee.ifa_name),
          address: TransferAddress(octets: octets(of: socket)),
          isUp: flags & IFF_UP != 0 && flags & IFF_RUNNING != 0,
          isLoopback: flags & IFF_LOOPBACK != 0,
          netmask: entry.pointee.ifa_netmask.map { TransferAddress(octets: octets(of: $0)) }))
    }
    return found
  }

  /// The four octets of the IPv4 `sockaddr` at `socket`.
  private static func octets(of socket: UnsafeMutablePointer<sockaddr>) -> [UInt8] {
    socket.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
      withUnsafeBytes(of: pointer.pointee.sin_addr.s_addr) { Array($0) }
    }
  }
}

/// Which interfaces carry a cellular or VPN network: the part of `LocalAddresses` that asks the
/// system's path.
protocol InterfaceTransports: Sendable {
  /// The names of the interfaces the path reports as cellular or `other`, or nil when it could
  /// not be read.
  func excludedNames() async -> Set<String>?
}

/// `InterfaceTransports` over an `NWPathMonitor`, read once: its first path, within `timeout`.
struct NWPathInterfaceTransports: InterfaceTransports {
  var timeout: Duration = .seconds(2)

  func excludedNames() async -> Set<String>? {
    let monitor = NWPathMonitor()
    let first = AsyncOneShot<Set<String>>()
    monitor.pathUpdateHandler = { path in
      first.complete(Self.excludedNames(of: path.availableInterfaces.map { ($0.name, $0.type) }))
    }
    monitor.start(queue: DispatchQueue(label: "com.nyx.transfer.interfaces"))
    defer { monitor.cancel() }
    return try? await withTimeoutOrNil(timeout, clock: ContinuousClock()) {
      try await first.value()
    }
  }

  /// The names among `interfaces` whose type is cellular or `other`.
  static func excludedNames(of interfaces: [(name: String, type: NWInterface.InterfaceType)])
    -> Set<String>
  {
    Set(interfaces.filter { $0.type == .cellular || $0.type == .other }.map(\.name))
  }
}
