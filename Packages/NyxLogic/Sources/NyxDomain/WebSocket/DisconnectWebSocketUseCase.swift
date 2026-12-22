import NyxFoundation

/// Takes the mediator socket down.
///
/// The session close takes the socket down with `callAsFunction()` and then, before it closes
/// Navia, lets the message whose handlers were running at the disconnect finish
/// (`awaitInboundIdle()`).
///
/// The `delivered` receipts still owed go out first (`DeliveredReceiptQueue.flushNow()`), while
/// the socket is up: a receipt is held a few seconds, and an intentional disconnect must not drop
/// what the app could still send. At an app lock the queue is already empty (the lock's cleanups
/// drop what it holds), so nothing is sent behind the lock.
public struct DisconnectWebSocketUseCase: NoParamsUseCase {
  private let webSocketRepository: any WebSocketRepository
  private let receipts: any DeliveredReceiptQueue
  private let log: NyxLog

  public init(webSocketRepository: any WebSocketRepository, receipts: any DeliveredReceiptQueue) {
    self.init(
      webSocketRepository: webSocketRepository, receipts: receipts, log: NyxLog(.websocket))
  }

  init(
    webSocketRepository: any WebSocketRepository, receipts: any DeliveredReceiptQueue, log: NyxLog
  ) {
    self.webSocketRepository = webSocketRepository
    self.receipts = receipts
    self.log = log
  }

  /// Disconnects the socket.
  ///
  /// - Returns: `.success` once the repository has disconnected; `.error` with a general error
  ///   naming what failed otherwise.
  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws -> AppResult<Void> {
    do {
      log.debug("Disconnecting from WebSocket")
      try await receipts.flushNow()
      try await webSocketRepository.disconnect()
      return .success(())
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: the message of a socket failure can carry an address.
      log.error("Failed to disconnect from WebSocket: \(errorTypeName(error))")
      return .error(
        .generalError(message: "Failed to disconnect: \(throwableMessage(error) ?? "null")"))
    }
  }

  /// Returns once the inbound message in the handlers, if any, has been through all of them
  /// (`WebSocketRepository.awaitInboundIdle()`). After `callAsFunction()`, no later message of
  /// that connection reaches a handler. Sets no bound; the caller does.
  public func awaitInboundIdle() async throws {
    try await webSocketRepository.awaitInboundIdle()
  }
}
