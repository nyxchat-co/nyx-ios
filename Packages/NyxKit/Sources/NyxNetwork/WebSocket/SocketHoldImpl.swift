import NyxDomain
import NyxFoundation

/// `SocketHold` over `WebSocketManager`.
///
/// `holdDown()` sets the hold before it disconnects, so nothing dials between the flag and the
/// disconnect. It sends the receipts still owed while the socket is up (a disconnect on purpose
/// drops none), takes the socket down, then waits for the inbound stage to finish the message it
/// holds. The wait is bounded: a handler that does not return does not keep the transfer from
/// starting.
public final class SocketHoldImpl: SocketHold {
  /// How long `holdDown()` waits for the inbound stage.
  public static let inboundIdleWait: Duration = .seconds(5)

  private let manager: WebSocketManager
  private let receipts: any DeliveredReceiptQueue
  private let clock: any Clock<Duration>
  private let log: NyxLog

  public init(
    manager: WebSocketManager, receipts: any DeliveredReceiptQueue,
    clock: any Clock<Duration> = ContinuousClock(), log: NyxLog = NyxLog(.websocket)
  ) {
    self.manager = manager
    self.receipts = receipts
    self.clock = clock
    self.log = log
  }

  public func holdDown() async {
    manager.setHeldDown(true)
    // A cancelled caller still takes the socket down, as it did before the receipts
    try? await receipts.flushNow()
    manager.disconnect()
    do {
      let manager = manager
      _ = try await withTimeoutOrNil(Self.inboundIdleWait, clock: clock) {
        try await manager.awaitInboundIdle()
      }
    } catch is CancellationError {
      // The caller was cancelled: the hold stays, and the caller releases it.
    } catch {
      log.warning("Socket hold incomplete: \(type(of: error))")
    }
  }

  public func release(reconnect: Bool) {
    manager.setHeldDown(false)
    if reconnect { manager.connect() }
  }
}
