import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol

/// The members of `WebSocketManager` that `WebSocketRepositoryImpl` hands its calls to, so its
/// tests can stand a fake in for the manager.
protocol WebSocketManaging: Sendable {
  var isConnected: Bool { get }
  var queueProgress: QueueProgress { get }
  func observeIsConnected() -> AsyncStream<Bool>
  func connect()
  func disconnect()
  func awaitInboundIdle() async throws
  var updateRequired: UpdateRequired? { get }
  func observeUpdateRequired() -> AsyncStream<UpdateRequired?>
  func observeSoftUpdate() -> AsyncStream<SoftUpdate?>
  func observeIsDialling() -> AsyncStream<Bool>
  var clockFault: Bool { get }
  func observeClockFault() -> AsyncStream<Bool>
  func claimUpdateRequiredProbe() -> Bool
  func sendRoutedUnconfirmed(_ frame: RoutedFrame) throws
  func sendRouted(frames: [RoutedFrame], timeout: Duration) async throws
    -> [AckResult]
  func addMessageHandler(id: String, _ handler: @escaping WebSocketManager.MessageHandler)
  func removeMessageHandler(id: String)
  func replayInbox() async
}

extension WebSocketManager: WebSocketManaging {}

/// Delegates the `WebSocketRepository` contract to `WebSocketManager`.
///
/// Callers pack each peer message themselves (`NaviaRepository.packRouted`), from the DID that owns
/// its conversation; this class moves the already-packed frames and turns the mediator's answer to
/// each into a result or an error. The domain's millisecond budgets become the manager's durations
/// here.
public final class WebSocketRepositoryImpl: WebSocketRepository {
  private let webSocketManager: any WebSocketManaging
  private let clock: any Clock<Duration>
  private let log: NyxLog

  public convenience init(webSocketManager: WebSocketManager) {
    self.init(webSocketManager: webSocketManager, clock: ContinuousClock(), log: NyxLog(.websocket))
  }

  init(webSocketManager: any WebSocketManaging, clock: any Clock<Duration>, log: NyxLog) {
    self.webSocketManager = webSocketManager
    self.clock = clock
    self.log = log
  }

  public var isConnected: Bool { webSocketManager.isConnected }

  public func observeIsConnected() -> AsyncStream<Bool> {
    webSocketManager.observeIsConnected()
  }

  /// Waits on `isConnected` itself, so it wakes on the same change that ends the AUTH handshake
  /// and polls nothing. Only its own timeout turns into `false`, at once for a budget of zero or
  /// less, as Kotlin's `withTimeoutOrNull` does; a cancellation of the caller propagates.
  public func awaitConnected(timeoutMs: Int64) async throws -> Bool {
    if isConnected { return true }

    log.debug("Socket not authenticated yet - waiting up to \(timeoutMs)ms before sending")
    var connected = false
    if timeoutMs > 0 {
      connected =
        try await withTimeoutOrNil(.milliseconds(timeoutMs), clock: clock) { [webSocketManager] in
          for await state in webSocketManager.observeIsConnected() where state { return true }
          // The states end without an error when the wait is cancelled.
          try Task.checkCancellation()
          return false
        } ?? false
    }
    if !connected {
      log.warning("Socket still not authenticated after \(timeoutMs)ms")
    }
    return connected
  }

  public func connect() async throws {
    log.debug("Connecting to WebSocket")
    webSocketManager.connect()
  }

  public func disconnect() async throws {
    log.debug("Disconnecting from WebSocket")
    webSocketManager.disconnect()
  }

  public var queueProgress: QueueProgress { webSocketManager.queueProgress }

  public func awaitInboundIdle() async throws {
    try await webSocketManager.awaitInboundIdle()
  }

  public func observeIsDialling() -> AsyncStream<Bool> { webSocketManager.observeIsDialling() }

  public var updateRequired: UpdateRequired? { webSocketManager.updateRequired }

  public func observeUpdateRequired() -> AsyncStream<UpdateRequired?> {
    webSocketManager.observeUpdateRequired()
  }

  public func observeSoftUpdate() -> AsyncStream<SoftUpdate?> {
    webSocketManager.observeSoftUpdate()
  }

  public var clockFault: Bool { webSocketManager.clockFault }

  public func observeClockFault() -> AsyncStream<Bool> { webSocketManager.observeClockFault() }

  public func claimUpdateRequiredProbe() -> Bool { webSocketManager.claimUpdateRequiredProbe() }

  public func sendRouted(_ frame: RoutedFrame) async throws {
    let results = try await webSocketManager.sendRouted(
      frames: [frame], timeout: AppConstants.WebSocket.sendConfirmTimeout)
    try Self.single(results).requireAcked()
  }

  public func sendRoutedUnconfirmed(_ frame: RoutedFrame) async throws {
    try webSocketManager.sendRoutedUnconfirmed(frame)
  }

  public func sendRoutedAndConfirm(_ frame: RoutedFrame, timeoutMs: Int64) async throws
    -> AckResult
  {
    try Self.single(
      try await webSocketManager.sendRouted(
        frames: [frame], timeout: .milliseconds(timeoutMs)))
  }

  /// The one outcome of a one-frame send, as Kotlin's `single()`.
  private static func single(_ results: [AckResult]) throws -> AckResult {
    guard results.count == 1, let result = results.first else {
      preconditionFailure("A send of one frame answers one outcome")
    }
    return result
  }

  public func addMessageHandler(
    id: String, handler: @escaping @Sendable (String) async throws -> Void
  ) {
    webSocketManager.addMessageHandler(id: id, handler)
  }

  public func removeMessageHandler(id: String) {
    webSocketManager.removeMessageHandler(id: id)
  }

  public func replayInbox() async {
    await webSocketManager.replayInbox()
  }
}
