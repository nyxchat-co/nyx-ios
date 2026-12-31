import NyxFoundation

/// The wait of an invite for the mediator: scanning, typing a code and making a QR code, nyx-android's
/// `AwaitInviteConnectionUseCase`. A link has often only just started the app, so the socket is still
/// connecting. It waits as long as a message does, and longer where the socket is dialled through
/// Tor.
public struct AwaitInviteConnectionUseCase: Sendable {
  public enum Outcome: Sendable, Hashable {
    case connected
    /// The phone has no network.
    case noNetwork
    /// The phone has a network and Nyx did not connect over it.
    case unreachable
  }

  private enum Event: Sendable {
    case up
    case locked
    case timedOut
  }

  private let observeConnection: ObserveWebSocketConnectionUseCase
  private let routes: any MediatorRouteRepository
  private let network: any NetworkConnectivityRepository
  private let observeIsLocked: @Sendable () -> AsyncStream<Bool>
  private let clock: any Clock<Duration>

  public init(
    observeConnection: ObserveWebSocketConnectionUseCase,
    routes: any MediatorRouteRepository,
    network: any NetworkConnectivityRepository,
    observeIsLocked: @escaping @Sendable () -> AsyncStream<Bool>,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.observeConnection = observeConnection
    self.routes = routes
    self.network = network
    self.observeIsLocked = observeIsLocked
    self.clock = clock
  }

  /// `onWaiting` is told true when a frame cannot leave at once, for the screen to say it is
  /// connecting, and false when the wait ends. The app locking ends the wait with a
  /// `CancellationError`, as closing the screen does: nothing is sent after either.
  @MainActor
  public func callAsFunction(onWaiting: @MainActor (Bool) -> Void) async throws -> Outcome {
    // Each stream starts with what holds now
    if await current(observeConnection()) == true { return .connected }
    try Task.checkCancellation()
    let timeout =
      routes.isTorForAll
      ? AppConstants.Whistle.closeWaitForLink : AppConstants.WebSocket.sendWaitForAuth
    onWaiting(true)
    defer { onWaiting(false) }
    let event = await nextEvent(within: timeout)
    try Task.checkCancellation()
    if await current(observeIsLocked()) == true { throw CancellationError() }
    if event == .up { return .connected }
    return network.networkStatus == .noConnection ? .noNetwork : .unreachable
  }

  private func current(_ stream: AsyncStream<Bool>) async -> Bool? {
    for await value in stream { return value }
    return nil
  }

  /// The connection coming up, the app locking or `timeout` passing, whichever is first.
  private func nextEvent(within timeout: Duration) async -> Event {
    await withTaskGroup(of: Event?.self) { group in
      group.addTask { [observeConnection] in
        for await up in observeConnection() where up { return .up }
        return nil
      }
      group.addTask { [observeIsLocked] in
        for await locked in observeIsLocked() where locked { return .locked }
        return nil
      }
      group.addTask { [clock] in
        try? await clock.sleep(for: timeout)
        return .timedOut
      }
      var first = Event.timedOut
      while let next = await group.next() {
        if let next {
          first = next
          break
        }
      }
      group.cancelAll()
      return first
    }
  }
}
