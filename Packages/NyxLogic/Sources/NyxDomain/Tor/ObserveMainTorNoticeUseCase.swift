import NyxFoundation
import os

/// Why the chats are not connected while all chats go through Tor: `MainTorNotice.connecting` from
/// the moment a connection is being attempted with the route on Tor, and `.stalled` once that has
/// lasted `AppConstants.Mediator.onionStalledAfter`. Nil on the clearnet route, once the
/// connection is up (which ends the wait whatever its length), and while no connection is being
/// attempted: a locked session, an app in the background and a phone with no network wait for
/// nothing.
///
/// One state for the whole app, kept from the first chat that asks, so the wait is timed from when
/// the attempt began and a chat opened late is stalled at once. An attempt that is paused and
/// starts again begins a new wait, so every unlock reads connecting first.
public final class ObserveMainTorNoticeUseCase: Sendable {
  private struct State: Sendable {
    var started = false
    var tor = false
    var connected = false
    var dialling = false
    var bridging = false
    /// Moved with every change of waiting, so a timer of an earlier wait cannot say stalled.
    var wait: UInt64 = 0
    var timer: Task<Void, Never>?

    var waiting: Bool { tor && dialling && !connected }
    var waitingNotice: MainTorNotice { bridging ? .bridging : .connecting }
  }

  private let routes: any MediatorRouteRepository
  private let connection: any WebSocketRepository
  private let torRoute: @Sendable () -> AsyncStream<TorRouteState>
  private let clock: any Clock<Duration>
  private let stalledAfter: Duration
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let notice = StateCell<MainTorNotice?>(nil)

  public init(
    routes: any MediatorRouteRepository, connection: any WebSocketRepository,
    torRoute: @escaping @Sendable () -> AsyncStream<TorRouteState>,
    clock: any Clock<Duration>, stalledAfter: Duration = AppConstants.Mediator.onionStalledAfter
  ) {
    self.routes = routes
    self.connection = connection
    self.torRoute = torRoute
    self.clock = clock
    self.stalledAfter = stalledAfter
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
    follow(routes.torForAll()) { $0.tor = $1 }
    follow(connection.observeIsConnected()) { $0.connected = $1 }
    follow(connection.observeIsDialling()) { $0.dialling = $1 }
    let route = torRoute()
    Task { [weak self] in
      for await value in route {
        guard let self else { return }
        update { $0.bridging = value.via != .direct }
      }
    }
  }

  private func follow(
    _ values: AsyncStream<Bool>, _ apply: @escaping @Sendable (inout State, Bool) -> Void
  ) {
    Task { [weak self] in
      for await value in values {
        guard let self else { return }
        update { apply(&$0, value) }
      }
    }
  }

  /// Applies `change`, and when it moves waiting, sets the notice and restarts the stalled timer.
  /// A change of the route alone swaps connecting and bridging without touching the timer.
  /// The notice is set under the lock, so two changes reach it in the order they were made.
  private func update(_ change: @Sendable (inout State) -> Void) {
    state.withLock { current in
      let before = current.waiting
      change(&current)
      guard current.waiting != before else {
        if current.waiting, notice.value != .stalled { notice.value = current.waitingNotice }
        return
      }
      current.wait += 1
      current.timer?.cancel()
      guard current.waiting else {
        current.timer = nil
        notice.value = nil
        return
      }
      notice.value = current.waitingNotice
      let wait = current.wait
      current.timer = Task { [weak self, clock, stalledAfter] in
        guard (try? await clock.sleep(for: stalledAfter)) != nil, let self else { return }
        state.withLock { current in
          if current.wait == wait { notice.value = .stalled }
        }
      }
    }
  }
}
