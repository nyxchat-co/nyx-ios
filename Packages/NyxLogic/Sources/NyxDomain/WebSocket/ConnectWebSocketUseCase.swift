import NyxFoundation

/// Connects the mediator socket.
public struct ConnectWebSocketUseCase: NoParamsUseCase {
  private let webSocketRepository: any WebSocketRepository
  private let log: NyxLog

  public init(webSocketRepository: any WebSocketRepository) {
    self.init(webSocketRepository: webSocketRepository, log: NyxLog(.websocket))
  }

  init(webSocketRepository: any WebSocketRepository, log: NyxLog) {
    self.webSocketRepository = webSocketRepository
    self.log = log
  }

  /// Connects the socket.
  ///
  /// - Returns: `.success` once the repository has started connecting; `.error` with a network
  ///   error naming what failed otherwise.
  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws -> AppResult<Void> {
    do {
      log.debug("Connecting to WebSocket")
      try await webSocketRepository.connect()
      return .success(())
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: the message of a socket failure can carry an address.
      log.error("Failed to connect to WebSocket: \(errorTypeName(error))")
      return .error(
        .networkError(message: "Failed to connect: \(throwableMessage(error) ?? "null")"))
    }
  }
}
