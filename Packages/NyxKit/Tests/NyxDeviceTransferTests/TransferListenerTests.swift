import NyxFoundation
import NyxTestSupport
import NyxTransferProtocol
import Testing

@testable import NyxDeviceTransfer

/// The listener answers on the address it is bound to and on no other one: a wildcard bind would
/// answer on a cellular or VPN interface too, and `LocalAddresses` only filters what the code
/// advertises.
@Suite(.timeLimit(.minutes(1)))
struct TransferListenerTests {
  private func value(_ address: TransferAddress) -> UInt32 {
    address.octets.reduce(0) { ($0 << 8) | UInt32($1) }
  }

  /// A private LAN address of this machine other than loopback, or nil on a host without one.
  private func lanAddress() -> TransferAddress? {
    LocalAddresses.ipv4(LocalAddresses.systemInterfaces(), excluding: [])
      .first(where: AddressPolicy.privateLan.allows)
  }

  private func bind(_ address: TransferAddress) async -> TransferListener? {
    await TransferListener.bind(address, clock: TestClock(), onConnection: { $0.cancel() })
  }

  @Test("should refuse on loopback a listener that is bound to a LAN address")
  func lanListenerIsNotOnLoopback() async throws {
    guard let lan = lanAddress() else { return }
    let listener = try #require(await bind(lan))
    defer { listener.cancel() }

    #expect(throws: RawPeer.Failure.self) { try RawPeer(port: listener.port) }
    let peer = try RawPeer(port: listener.port, host: value(lan))
    peer.close()
  }

  @Test("should refuse on the LAN address a listener that is bound to loopback")
  func loopbackListenerIsNotOnTheLan() async throws {
    guard let lan = lanAddress() else { return }
    let listener = try #require(await bind(loopback))
    defer { listener.cancel() }

    #expect(throws: RawPeer.Failure.self) { try RawPeer(port: listener.port, host: value(lan)) }
    let peer = try RawPeer(port: listener.port)
    peer.close()
  }
}
