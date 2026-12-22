import Foundation
import Network
import NyxNetwork
import NyxTransferProtocol

/// A listener on one local address: Android's `ServerSocket` bound with `bind(InetSocketAddress(addr, 0))`.
///
/// It is bound to its address by `requiredLocalEndpoint`, with port 0 for an ephemeral one, so it
/// answers on that interface only: a wildcard bind would answer on every interface, a cellular one
/// included.
final class TransferListener: @unchecked Sendable {
  /// The port the system assigned.
  let port: UInt16

  private let listener: NWListener

  private init(listener: NWListener, port: UInt16) {
    self.listener = listener
    self.port = port
  }

  /// Binds to `address` and returns once the listener is ready, handing each connection it takes
  /// to `onConnection`, started.
  ///
  /// - Returns: nil when the address cannot be bound.
  static func bind(
    _ address: TransferAddress, clock: any Clock<Duration>,
    onConnection: @escaping @Sendable (TransferConnection) -> Void
  ) async -> TransferListener? {
    guard let host = Network.IPv4Address(Data(address.octets)) else { return nil }
    let parameters = TransferConnection.tcp()
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(host), port: .any)
    parameters.allowLocalEndpointReuse = false
    guard let listener = try? NWListener(using: parameters) else { return nil }
    let bound = AsyncOneShot<UInt16?>()
    listener.stateUpdateHandler = { state in
      switch state {
      case .ready: bound.complete(listener.port?.rawValue)
      case .failed, .cancelled, .waiting: bound.complete(nil)
      default: break
      }
    }
    listener.newConnectionHandler = { connection in
      let accepted = TransferConnection(connection, clock: clock)
      accepted.start()
      onConnection(accepted)
    }
    listener.start(queue: DispatchQueue(label: "com.nyx.transfer.listener"))
    guard let port = (try? await bound.value()) ?? nil else {
      listener.cancel()
      return nil
    }
    return TransferListener(listener: listener, port: port)
  }

  func cancel() {
    listener.cancel()
  }
}
