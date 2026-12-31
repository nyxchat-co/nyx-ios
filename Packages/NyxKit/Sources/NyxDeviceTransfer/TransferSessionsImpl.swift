import NyxDomain
import NyxFoundation
import NyxTransferProtocol

/// `TransferSessions` over `TransferServer` and `TransferClient`: the port of nyx-android's
/// `TransferSessionsImpl`.
///
/// `onStart` runs when a session is made, with whether it sends, and `onFinished` when it is over:
/// the place for what must keep the app awake for the length of a transfer. nyx-android starts and
/// stops its foreground service there; iOS has no such service (the screen stays on and a
/// background task bridges a short absence), so the app that wires this puts that in them.
public final class TransferSessionsImpl: TransferSessions {
  private let onStart: @Sendable (_ sending: Bool) -> Void
  private let onFinished: @Sendable () -> Void
  private let addressSource: @Sendable () async -> [TransferAddress]
  private let access: any LocalNetworkAccess
  private let networks = LocalAddresses.networks()

  public init(
    onStart: @escaping @Sendable (_ sending: Bool) -> Void = { _ in },
    onFinished: @escaping @Sendable () -> Void = {}
  ) {
    self.onStart = onStart
    self.onFinished = onFinished
    addressSource = LocalAddresses.source()
    access = NeighbourDialLocalNetworkAccess()
  }

  public func newSender(skipSas: Bool) -> any TransferSender {
    onStart(true)
    return TransferServer(
      addressSource: addressSource, access: access, onFinished: onFinished, skipSas: skipSas)
  }

  public func newReceiver(skipSas: Bool) -> any TransferReceiver {
    onStart(false)
    return TransferClient(
      onFinished: onFinished, skipSas: skipSas, networks: skipSas ? networks : nil)
  }

  public func hasLocalNetwork() async -> Bool {
    await !networks().isEmpty
  }
}
