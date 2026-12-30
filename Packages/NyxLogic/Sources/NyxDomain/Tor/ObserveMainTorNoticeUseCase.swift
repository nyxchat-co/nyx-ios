import NyxFoundation
import os

/// Why the chats are not connected while all chats go through Tor: `MainTorNotice.quiet` while the
/// wait is short, then `.connecting` or `.bridging`, and `.stalled` once it has gone on long
/// (`MainTorWait`). Nil on the clearnet route, once the connection is up, and while no connection
/// is being attempted: a locked session waits for nothing.
///
/// One state for the whole app, kept from the first chat that asks, so the wait is counted from
/// when the attempt began and a chat opened late is stalled at once. A lock forgets it, so every
/// unlock starts quiet.
public final class ObserveMainTorNoticeUseCase: Sendable {
  private struct State: Sendable {
    var started = false
    var wait: MainTorWait
    /// The clock's reading up to which `wait` has been told of the time.
    var readAt: Duration = .zero
    /// Moved with every change, so a timer set before it cannot speak.
    var generation: UInt64 = 0
    var timer: Task<Void, Never>?
  }

  private let routes: any MediatorRouteRepository
  private let connection: any WebSocketRepository
  private let torRoute: @Sendable () -> AsyncStream<TorRouteState>
  private let observeSessionOpen: @Sendable () -> AsyncStream<Bool>
  private let visibility: any AppVisibility
  private let network: any NetworkConnectivityRepository
  private let clock: any Clock<Duration>
  /// The time since this was made, on `clock`.
  private let elapsed: @Sendable () -> Duration
  private let state: OSAllocatedUnfairLock<State>
  private let notice = StateCell<MainTorNotice?>(nil)

  /// `observeSessionOpen` is `AuthenticationStateManager.observeIsAuthenticated()`.
  public init(
    routes: any MediatorRouteRepository, connection: any WebSocketRepository,
    torRoute: @escaping @Sendable () -> AsyncStream<TorRouteState>,
    observeSessionOpen: @escaping @Sendable () -> AsyncStream<Bool>,
    visibility: any AppVisibility, network: any NetworkConnectivityRepository,
    clock: any Clock<Duration>, stalledAfter: Duration = AppConstants.Mediator.onionStalledAfter
  ) {
    self.routes = routes
    self.connection = connection
    self.torRoute = torRoute
    self.observeSessionOpen = observeSessionOpen
    self.visibility = visibility
    self.network = network
    self.clock = clock
    elapsed = Self.stopwatch(clock)
    state = OSAllocatedUnfairLock(
      initialState: State(wait: MainTorWait(stalledAfter: stalledAfter)))
  }

  private static func stopwatch<C: Clock>(_ clock: C) -> @Sendable () -> Duration
  where C.Duration == Duration {
    let origin = clock.now
    return { origin.duration(to: clock.now) }
  }

  /// The notice now and on every change.
  public func callAsFunction() -> AsyncStream<MainTorNotice?> {
    start()
    return notice.observe()
  }

  private func start() {
    let first = state.withLock { state in
      defer { state.started = true }
      return !state.started
    }
    guard first else { return }
    // Taken before the current value is read, so no change between the two is missed
    let starts = visibility.starts
    let stops = visibility.stops
    take(.foreground(visibility.isVisible()))
    follow(starts) { [visibility] _ in .foreground(visibility.isVisible()) }
    follow(stops) { [visibility] _ in .foreground(visibility.isVisible()) }
    follow(network.observeNetworkStatus()) { .online($0 != .noConnection) }
    follow(observeSessionOpen()) { .session(open: $0) }
    follow(routes.torForAll()) { .tor($0) }
    follow(connection.observeIsConnected()) { .connected($0) }
    follow(connection.observeIsDialling()) { .dialling($0) }
    follow(torRoute()) { .bridging($0.via != .direct) }
  }

  private func follow<Value: Sendable>(
    _ values: AsyncStream<Value>, _ input: @escaping @Sendable (Value) -> MainTorWait.Input
  ) {
    Task { [weak self] in
      for await value in values {
        guard let self else { return }
        take(input(value))
      }
    }
  }

  private func take(_ input: MainTorWait.Input) {
    state.withLock { current in
      count(&current)
      current.wait.take(input)
      publish(&current)
    }
  }

  private func count(_ current: inout State) {
    let now = elapsed()
    current.wait.pass(now - current.readAt)
    current.readAt = now
  }

  /// Sets the notice, and a timer for when the waiting alone changes it. The notice is set under
  /// the lock, so two changes reach it in the order they were made.
  private func publish(_ current: inout State) {
    notice.value = current.wait.notice
    current.generation += 1
    current.timer?.cancel()
    current.timer = nil
    guard let until = current.wait.untilChange else { return }
    let generation = current.generation
    current.timer = Task { [weak self, clock] in
      guard (try? await clock.sleep(for: until)) != nil, let self else { return }
      state.withLock { current in
        guard current.generation == generation else { return }
        count(&current)
        publish(&current)
      }
    }
  }
}
