import Foundation
import Network
import NyxNetwork
import NyxTransferProtocol

/// What the system lets this app do on the local network.
enum LocalNetworkStatus: Sendable, Equatable {
  /// A datagram to a neighbour on this phone's LAN went out.
  case granted

  /// The system refused it: the user said no to Local Network access.
  case denied

  /// The check could not tell: no neighbour to try, or no answer in time.
  case unverified
}

extension NWError {
  /// `kDNSServiceErr_PolicyDenied` (-65570): what a connection that the system's local network
  /// policy refused waits on.
  var isLocalNetworkRefusal: Bool {
    if case .dns(let code) = self { return code == -65570 }
    return false
  }
}

/// A check of the Local Network permission, made before a listener is bound: iOS asks the user the
/// first time the app reaches the local network, and refuses its connections after a no.
///
/// Device-unverified: the simulator does not enforce the permission, and nothing in the build has
/// seen the system's answer on a phone. Only `denied` stops a transfer, so a check that cannot
/// tell leaves the transfer to find out for itself.
protocol LocalNetworkAccess: Sendable {
  /// Reaches out on the LAN of one of `addresses`, local addresses of this phone.
  func status(for addresses: [TransferAddress]) async -> LocalNetworkStatus
}

/// `LocalNetworkAccess` by a datagram from this phone to a neighbour on the LAN of the first
/// address.
///
/// Traffic to an address of the phone itself stays on the loopback interface, which the permission
/// does not cover, and an incoming connection does not raise the question either: the first
/// outgoing traffic to another host of the subnet is what makes the system ask. The datagram goes
/// to the discard port, so nobody has to answer; the check waits for the system to process it
/// (the question is on screen until the user answers), and a refusal shows as the connection
/// waiting on a policy error.
struct NeighbourDialLocalNetworkAccess: LocalNetworkAccess {
  var clock: any Clock<Duration> = ContinuousClock()

  /// How long the user has to answer the system's question.
  var timeout: Duration = .seconds(30)

  /// The UDP port the datagram goes to: discard.
  var port: UInt16 = 9

  /// The system's interfaces, for the subnet of an address.
  var interfaces: @Sendable () -> [LocalAddresses.InterfaceAddress] = LocalAddresses
    .systemInterfaces

  func status(for addresses: [TransferAddress]) async -> LocalNetworkStatus {
    guard let address = addresses.first,
      let mask = interfaces().first(where: { $0.address == address })?.netmask,
      let neighbour = Self.neighbour(of: address, mask: mask),
      let host = Network.IPv4Address(Data(neighbour.octets)),
      let port = NWEndpoint.Port(rawValue: port)
    else { return .unverified }
    let probe = NWConnection(host: .ipv4(host), port: port, using: .udp)
    let outcome = AsyncOneShot<LocalNetworkStatus>()
    probe.stateUpdateHandler = { state in
      switch state {
      case .ready:
        probe.send(
          content: Data([0]),
          completion: .contentProcessed { error in
            outcome.complete(error.map(Self.status(of:)) ?? .granted)
          })
      case .waiting(let error), .failed(let error):
        outcome.complete(Self.status(of: error))
      default:
        break
      }
    }
    let timer = DeadlineTimer(after: timeout, clock: clock) { outcome.complete(.unverified) }
    defer {
      timer.cancel()
      probe.cancel()
    }
    probe.start(queue: DispatchQueue(label: "com.nyx.transfer.access"))
    return (try? await outcome.value()) ?? .unverified
  }

  /// What a failed datagram says: the policy refused it, or the check cannot tell (the neighbour
  /// is absent or the interface went away, which is not the permission's doing).
  static func status(of error: NWError) -> LocalNetworkStatus {
    error.isLocalNetworkRefusal ? .denied : .unverified
  }

  /// Another host of the subnet of `address` under `mask`: the address with its lowest host bit
  /// flipped, or the next bit when that is the subnet's own address or its broadcast. Nil for a
  /// subnet of one host or a mask that is not a prefix.
  static func neighbour(of address: TransferAddress, mask: TransferAddress) -> TransferAddress? {
    func value(_ address: TransferAddress) -> UInt32 {
      address.octets.reduce(0) { ($0 << 8) | UInt32($1) }
    }
    let host = ~value(mask)
    // A prefix mask leaves a host part of ones from the lowest bit up, which is 2^n - 1.
    guard host & (host &+ 1) == 0 else { return nil }
    let ownAddress = value(address)
    let subnet = ownAddress & ~host
    for bit in [UInt32(1), 2] {
      let candidate = ownAddress ^ bit
      if candidate & host != 0 && candidate & host != host && candidate & ~host == subnet {
        return TransferAddress(
          UInt8(candidate >> 24), UInt8(truncatingIfNeeded: candidate >> 16),
          UInt8(truncatingIfNeeded: candidate >> 8), UInt8(truncatingIfNeeded: candidate))
      }
    }
    return nil
  }
}
