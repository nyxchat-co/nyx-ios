import NyxFoundation
import os

/// What the offer of Standard is decided by, as read at one moment. `roundFailed` is a full round
/// of Tor's routes that all failed; `clockFault` is the mediator's frames failing the time check,
/// and `tor` may say the same of Tor.
struct OfferReading: Sendable, Equatable {
  var session = SessionLock.locked
  var level = PrivacyLevel.standard
  var connected = false
  var dialling = false
  var online = false
  var foreground = false
  var roundFailed = false
  var tor = TorState.off
  var clockFault = false
}

/// How long the main socket has been waited for over Tor since it last authenticated: nyx-android's
/// `OfferWait`. Unlike the waiting of the connection strip (`MainTorWait`) it is not paid back: an
/// authenticated socket ends it, and so do a lock and a level without Tor. It stands still in the
/// background, in a parked session, with no network and while nothing dials.
///
/// Once it reaches its limit the offer stays `due` for as long as that wait goes on, whatever the
/// routes do next, so it does not close under the person's finger. "Keep waiting" holds it back
/// until the socket has authenticated once, across a lock too.
///
/// Pure: `after(_:at:)` steps it with a reading and the time it was read at, on any clock that
/// never runs backwards.
struct OfferWait: Sendable {
  var reading = OfferReading()
  var at: Duration = .zero
  var waited: Duration = .zero
  var due = false
  var keptWaiting = false
  var torClockWrong = false

  private var counting: Bool {
    reading.session == .open && reading.level.torForAll && reading.dialling && !reading.connected
      && reading.online && reading.foreground
  }

  /// The level to make the offer at, or nil while there is none to make.
  var offeredAt: PrivacyLevel? {
    counting && due && !keptWaiting && !torClockWrong && !reading.clockFault ? reading.level : nil
  }

  /// How long until the wait reaches its limit, or nil while it does not grow towards one.
  var dueIn: Duration? {
    counting && !due ? Self.limit(reading) - waited : nil
  }

  func after(_ next: OfferReading, at now: Duration) -> OfferWait {
    let over = next.session == .locked || !next.level.torForAll || next.connected
    let total: Duration = over ? .zero : (counting ? waited + (now - at) : waited)
    var stepped = OfferWait(reading: next, at: now, waited: total)
    stepped.due =
      !over && (due || total >= Self.limit(reading) || total >= Self.limit(next))
    stepped.keptWaiting = keptWaiting && !next.connected
    // Tor says it once and goes on trying: held until Tor names another reason or gets through
    stepped.torClockWrong =
      switch next.tor {
      case .failed(let reason): reason == .clockSkewed
      case .connected, .off: false
      case .connecting: torClockWrong
      }
    return stepped
  }

  private static func limit(_ reading: OfferReading) -> Duration {
    reading.roundFailed
      ? AppConstants.Mediator.onionOfferAfterFailedRound : AppConstants.Mediator.onionOfferAfter
  }
}

/// The offer of Standard while all chats go through Tor and it has not connected for a few minutes
/// (`OfferWait`): with the app in front, unlocked, the phone online and the clock not known to be
/// wrong. Nil otherwise. It only offers; `SwitchToStandardUseCase` is what a tap runs.
///
/// One state for the whole app, kept from the first screen that asks.
public final class ObserveStandardOfferUseCase: Sendable {
  private struct State: Sendable {
    var started = false
    var wait = OfferWait()
    /// Moved with every change, so a timer set before it cannot speak.
    var generation: UInt64 = 0
    var timer: Task<Void, Never>?
  }

  private let routes: any MediatorRouteRepository
  private let connection: any WebSocketRepository
  private let tor: any TorRepository
  private let observeSession: @Sendable () -> AsyncStream<SessionLock>
  private let visibility: any AppVisibility
  private let network: any NetworkConnectivityRepository
  private let isMainDevice: @Sendable () async -> Bool
  private let clock: any Clock<Duration>
  /// The time since this was made, on `clock`.
  private let elapsed: @Sendable () -> Duration
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let offeredAt = StateCell<PrivacyLevel?>(nil)

  /// `observeSession` yields `AuthenticationStateManager.observeSession()`. `isMainDevice` is
  /// asked as an offer is made, past the PIN; a device whose place in the account cannot be read is
  /// not the main one.
  public init(
    routes: any MediatorRouteRepository, connection: any WebSocketRepository,
    tor: any TorRepository, observeSession: @escaping @Sendable () -> AsyncStream<SessionLock>,
    visibility: any AppVisibility, network: any NetworkConnectivityRepository,
    isMainDevice: @escaping @Sendable () async -> Bool,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.routes = routes
    self.connection = connection
    self.tor = tor
    self.observeSession = observeSession
    self.visibility = visibility
    self.network = network
    self.isMainDevice = isMainDevice
    self.clock = clock
    elapsed = Self.stopwatch(clock)
  }

  private static func stopwatch<C: Clock>(_ clock: C) -> @Sendable () -> Duration
  where C.Duration == Duration {
    let origin = clock.now
    return { origin.duration(to: clock.now) }
  }

  /// The offer now and on every change.
  public func callAsFunction() -> AsyncStream<StandardOffer?> {
    start()
    let levels = offeredAt.observe()
    let isMainDevice = isMainDevice
    return AsyncStream { continuation in
      let task = Task {
        for await level in levels {
          guard let level else {
            continuation.yield(nil)
            continue
          }
          continuation.yield(StandardOffer(level: level, linked: !(await isMainDevice())))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// The wait as it stands.
  var wait: OfferWait { state.withLock { $0.wait } }

  /// The person chose to wait: nothing is offered again until the socket has authenticated once.
  public func keepWaiting() {
    state.withLock { current in
      current.wait.keptWaiting = true
      publish(&current)
    }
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
    read { [visibility] in $0.foreground = visibility.isVisible() }
    follow(starts) { [visibility] reading, _ in reading.foreground = visibility.isVisible() }
    follow(stops) { [visibility] reading, _ in reading.foreground = visibility.isVisible() }
    follow(network.observeNetworkStatus()) { $0.online = $1 != .noConnection }
    follow(observeSession()) { $0.session = $1 }
    follow(routes.observePrivacyLevel()) { $0.level = $1 }
    follow(connection.observeIsConnected()) { $0.connected = $1 }
    follow(connection.observeIsDialling()) { $0.dialling = $1 }
    follow(tor.route()) { $0.roundFailed = $1.unreachable }
    follow(tor.state()) { $0.tor = $1 }
    follow(connection.observeClockFault()) { $0.clockFault = $1 }
  }

  private func follow<Value: Sendable>(
    _ values: AsyncStream<Value>,
    _ change: @escaping @Sendable (inout OfferReading, Value) -> Void
  ) {
    Task { [weak self] in
      for await value in values {
        guard let self else { return }
        read { change(&$0, value) }
      }
    }
  }

  private func read(_ change: @Sendable (inout OfferReading) -> Void) {
    state.withLock { current in
      var reading = current.wait.reading
      change(&reading)
      guard reading != current.wait.reading else { return }
      current.wait = current.wait.after(reading, at: elapsed())
      publish(&current)
    }
  }

  /// Sets the offer, and a timer for when the waiting alone makes it. It is set under the lock, so
  /// two changes reach it in the order they were made.
  private func publish(_ current: inout State) {
    offeredAt.value = current.wait.offeredAt
    current.generation += 1
    current.timer?.cancel()
    current.timer = nil
    guard let dueIn = current.wait.dueIn else { return }
    let generation = current.generation
    current.timer = Task { [weak self, clock, deadline = current.wait.at + dueIn] in
      guard let self else { return }
      let left = deadline - elapsed()
      guard (try? await clock.sleep(for: left)) != nil else { return }
      state.withLock { current in
        guard current.generation == generation else { return }
        current.wait = current.wait.after(current.wait.reading, at: elapsed())
        publish(&current)
      }
    }
  }
}
