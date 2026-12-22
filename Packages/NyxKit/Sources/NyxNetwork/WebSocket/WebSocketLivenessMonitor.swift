import Foundation
import NyxDomain
import NyxFoundation
import os

/// The socket manager's calls the liveness monitor makes: `WebSocketManager`'s, a fake in tests.
protocol WebSocketLivenessTarget: Sendable {
  func checkLiveness(backgroundFor: Duration?)
  func onDefaultNetworkChanged(_ handle: Int64?)
  func onDefaultNetworkBlockedChanged(_ blocked: Bool)
  func connect()
  func disconnect()
}

extension WebSocketManager: WebSocketLivenessTarget {}

/// Tells `WebSocketManager` when to check whether its socket is still alive.
///
/// The transport's pings notice a dead peer only while the process runs. A process that was
/// suspended ran no pings, and the mediator drops a socket that went silent for 50 s without
/// sending a Close frame, so after a spell in the background the app can sit on a socket nobody
/// serves. This class supplies the moments worth checking:
///
/// - **The return to the foreground** (`onStart()`, on `willEnterForegroundNotification`): the user
///   is about to send, and the process has just resumed. `WebSocketManager.checkLiveness` dials at
///   once when there is no socket, and probes an authenticated one only when the app was away for
///   at least `AppConstants.WebSocket.livenessProbeMinBackground`. The mediator logs each probe
///   against the user, so a probe on every return would tell it about every app open, a few
///   seconds in the camera or the share sheet included. `onStop()` records when the app left, on
///   the monotonic clock, and `onStart()` passes how long it was away, or nil before the first
///   `onStop()` of the process, which probes.
/// - **A change of the default network** (`defaultNetworkCallback`): the default network is the
///   one a new socket is dialled on. A socket stays on the network it was dialled on, so the
///   manager redials onto a new default. The loss of the default network is reported too: the
///   manager drops at once a socket dialled on the network lost and dials again on the next
///   default network.
/// - **The blocked status of the default network** (`defaultNetworkCallback`): whether the system
///   withholds the network from this app, as cellular data turned off for it or a VPN its traffic
///   must take that is down. The manager's dial loop pauses while blocked instead of spending
///   attempts that cannot succeed, and dials at once when the block lifts.
/// - **The end of the background time** (`onBackgroundTimeExpired()`): iOS suspends the process
///   once the background task begun as the app left the foreground runs out of time, and a
///   suspended process can neither read the socket nor answer the mediator's pings. The socket is
///   closed cleanly before that, and `onStart()` connects again.
///
/// Only a session needs a socket (`docs/protocols/push.md`). The default network is observed
/// while `AuthenticationStateManager` reports the session open (setup completed and
/// authenticated) and no longer once it closes, and neither `onStart()` nor a report that still
/// arrives resolves the manager outside a session. Each session starts from what the system
/// reports once the callback is registered: nothing remembered from the last one is passed on.
///
/// In the background the reports reach the manager with nothing that could dial (decision A): they
/// only remember the latest default network and its blocked status. `onStart()` passes on what the
/// manager has not seen, the network first and then the status, before it asks for the check,
/// since the manager's dial loop pauses on exactly those reports and would otherwise stay paused on
/// a loss it was told of in the foreground. A socket opened in the foreground is left to carry on
/// in the background until the background time ends; the manager itself withholds the redial of a
/// lost one until the app returns.
///
/// The manager is resolved through a closure on purpose: it is built on the first `onStart()` or
/// report of a session, not when the monitor is.
public final class WebSocketLivenessMonitor: DefaultNetworkCallback, Sendable {
  /// The session, foreground and network state, guarded by `state`.
  private struct State: Sendable {
    /// True while the session is open; see the class comment.
    var sessionOpen = false
    /// True from `onStart()` until `onStop()`.
    var foreground = false
    /// True while `defaultNetworkCallback` is registered.
    var registered = false
    /// The current default network, as last reported to `defaultNetworkCallback` in this session.
    var current: Int64?
    /// True when `current`, or its loss, changed in the background and the manager has not been
    /// told.
    var networkUnreported = false
    /// The blocked status of `current` the manager has not been told, or nil when there is none.
    var blockedUnreported: Bool?
    /// The latest blocked status of `current`, told or not, or nil when none was reported.
    var currentBlocked: Bool?
    /// True once a default network was reported in this session.
    var networkReported = false
    /// True from `onBackgroundTimeExpired()`'s disconnect until the `onStart()` that connects.
    var disconnectedInBackground = false
    /// The monotonic clock at the last `onStop()`, or nil while the process has not had one yet.
    var stoppedAt: ContinuousClock.Instant?
    /// How many session changes were acted on, registration included.
    var sessionChanges = 0
  }

  private let manager: @Sendable () -> any WebSocketLivenessTarget
  private let isSetupCompleted: @Sendable () -> AsyncStream<Bool>
  private let isAuthenticated: @Sendable () -> AsyncStream<Bool>
  private let lifecycle: any AppLifecycleSource
  private let network: any DefaultNetworkSource
  private let clock: any NyxClock
  private let log: NyxLog

  private let started = OSAllocatedUnfairLock(initialState: false)

  /// Guards the session, foreground and network state, and every report to the manager, so a
  /// network report on the path monitor's queue and `onStart()` on the main thread cannot pass
  /// each other: a report either reaches the manager before `onStart()` replays, or is replayed by
  /// it.
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// `State.foreground`, readable while `state` is held elsewhere: the manager reads it at each
  /// dial attempt, under its own lock, which a report to it holds while `state` is held.
  private let foregroundFlag = OSAllocatedUnfairLock(initialState: false)

  /// A monitor of `manager` for the session `authStateManager` reports, over `lifecycle`, the
  /// app's lifecycle notifications in the app (`ApplicationLifecycleSource`), and an
  /// `NWPathMonitor`.
  public convenience init(
    manager: @escaping @Sendable () -> WebSocketManager,
    authStateManager: AuthenticationStateManager,
    lifecycle: any AppLifecycleSource
  ) {
    self.init(
      manager: { manager() },
      isSetupCompleted: { authStateManager.observeIsSetupCompleted() },
      isAuthenticated: { authStateManager.observeIsAuthenticated() },
      lifecycle: lifecycle, network: PathMonitorDefaultNetworkSource(),
      clock: SystemClock(), log: NyxLog(.websocket))
  }

  init(
    manager: @escaping @Sendable () -> any WebSocketLivenessTarget,
    isSetupCompleted: @escaping @Sendable () -> AsyncStream<Bool>,
    isAuthenticated: @escaping @Sendable () -> AsyncStream<Bool>,
    lifecycle: any AppLifecycleSource,
    network: any DefaultNetworkSource,
    clock: any NyxClock,
    log: NyxLog
  ) {
    self.manager = manager
    self.isSetupCompleted = isSetupCompleted
    self.isAuthenticated = isAuthenticated
    self.lifecycle = lifecycle
    self.network = network
    self.clock = clock
    self.log = log
  }

  /// True from the app's return to the foreground until it leaves it: what
  /// `WebSocketManager`'s `isInForeground` reads in the app.
  public var isInForeground: Bool { foregroundFlag.withLock { $0 } }

  /// The callback the default network is reported to.
  var defaultNetworkCallback: any DefaultNetworkCallback { self }

  /// How many session changes the monitor has acted on, the registration or unregistration of
  /// `defaultNetworkCallback` included: what a test waits on before it reads their effects.
  var sessionChanges: Int { state.withLock { $0.sessionChanges } }

  /// Starts observing the app's lifecycle and the session, which registers the default-network
  /// callback while it is open. Idempotent; call once from the composition root.
  public func start() {
    let first = started.withLock { started in
      defer { started = true }
      return !started
    }
    guard first else { return }

    lifecycle.observe { [weak self] event in
      switch event {
      case .start: self?.onStart()
      case .stop: self?.onStop()
      case .backgroundTimeExpired: self?.onBackgroundTimeExpired()
      }
    }

    let setupCompleted = isSetupCompleted
    let authenticated = isAuthenticated
    Task { [weak self] in
      let (changes, continuation) = AsyncStream.makeStream(of: (setup: Bool?, auth: Bool?).self)
      let setupTask = Task {
        for await value in setupCompleted() { continuation.yield((setup: value, auth: nil)) }
      }
      let authTask = Task {
        for await value in authenticated() { continuation.yield((setup: nil, auth: value)) }
      }
      defer {
        setupTask.cancel()
        authTask.cancel()
      }
      var setup: Bool?
      var auth: Bool?
      var last: Bool?
      for await change in changes {
        if let value = change.setup { setup = value }
        if let value = change.auth { auth = value }
        // combine emits only once both have, and distinctUntilChanged drops a repeat
        guard let setup, let auth else { continue }
        let open = setup && auth
        if open == last { continue }
        last = open
        guard let self else { return }
        if open { onSessionOpened() } else { onSessionClosed() }
      }
    }
  }

  private func onSessionOpened() {
    state.withLock { $0.sessionOpen = true }
    registerDefaultNetworkCallback()
    state.withLock { $0.sessionChanges += 1 }
  }

  /// Forgets this session's network state, so the next one starts from the system's reports.
  private func onSessionClosed() {
    state.withLock { state in
      state.sessionOpen = false
      state.current = nil
      state.networkUnreported = false
      state.blockedUnreported = nil
      state.currentBlocked = nil
      state.networkReported = false
      state.disconnectedInBackground = false
    }
    unregisterDefaultNetworkCallback()
    state.withLock { $0.sessionChanges += 1 }
  }

  private func registerDefaultNetworkCallback() {
    let register = state.withLock { state in
      defer { state.registered = true }
      return !state.registered
    }
    if register { network.register(defaultNetworkCallback) }
  }

  private func unregisterDefaultNetworkCallback() {
    let unregister = state.withLock { state in
      defer { state.registered = false }
      return state.registered
    }
    if unregister { network.unregister(defaultNetworkCallback) }
  }

  // MARK: - The lifecycle

  /// The app left the foreground.
  func onStop() {
    let now = clock.monotonicNow
    state.withLock { state in
      state.stoppedAt = now
      state.foreground = false
      foregroundFlag.withLock { $0 = false }
    }
  }

  /// The app returned to the foreground: Android's `ON_START`. Replays what the manager has not
  /// been told, then connects again after a disconnect at the end of the background time, and
  /// otherwise asks for the liveness check.
  func onStart() {
    let now = clock.monotonicNow
    state.withLock { state in
      let backgroundFor = state.stoppedAt.map { $0.duration(to: now) }
      state.foreground = true
      foregroundFlag.withLock { $0 = true }
      guard state.sessionOpen else { return }
      let manager = manager()
      if state.networkUnreported {
        state.networkUnreported = false
        manager.onDefaultNetworkChanged(state.current)
      }
      if let blocked = state.blockedUnreported {
        state.blockedUnreported = nil
        manager.onDefaultNetworkBlockedChanged(blocked)
      }
      if state.disconnectedInBackground {
        state.disconnectedInBackground = false
        manager.connect()
      } else {
        manager.checkLiveness(backgroundFor: backgroundFor)
      }
    }
  }

  /// The background time ran out and the process is about to be suspended: closes the socket
  /// while the app can still do it cleanly, in a session in the background only.
  ///
  /// `WebSocketManager.disconnect()` forgets the default network and its blocked status, so both
  /// are marked unreported, for `onStart()` to replay before it connects.
  func onBackgroundTimeExpired() {
    state.withLock { state in
      guard state.sessionOpen, !state.foreground, !state.disconnectedInBackground else { return }
      log.info("Background time expired - socket closed until the app returns")
      manager().disconnect()
      state.disconnectedInBackground = true
      if state.networkReported { state.networkUnreported = true }
      if state.currentBlocked == true { state.blockedUnreported = true }
    }
  }

  // MARK: - The default network

  /// Reports each new default network to the manager by its handle, while a session is open and
  /// the app is in the foreground; remembers it in the background.
  func onAvailable(_ network: Int64) {
    state.withLock { state in
      guard state.sessionOpen else { return }
      state.current = network
      state.networkReported = true
      // The status that follows belongs to this network.
      state.blockedUnreported = nil
      state.currentBlocked = nil
      if state.foreground {
        manager().onDefaultNetworkChanged(network)
      } else {
        state.networkUnreported = true
      }
    }
  }

  /// Reports the loss of the current default network as nil.
  func onLost(_ network: Int64) {
    state.withLock { state in
      guard state.sessionOpen else { return }
      // Only the loss of the network last reported as the default leaves the device without one.
      // A switch to a new default arrives as onAvailable alone, so a loss of any other network
      // must not clear the newer default the manager already has.
      guard network == state.current else { return }
      state.current = nil
      // The manager drops the block with the network.
      state.blockedUnreported = nil
      state.currentBlocked = nil
      if state.foreground {
        manager().onDefaultNetworkChanged(nil)
      } else {
        state.networkUnreported = true
      }
    }
  }

  /// Reports whether the system withholds the current default network from this app.
  func onBlockedStatusChanged(_ network: Int64, blocked: Bool) {
    state.withLock { state in
      guard state.sessionOpen else { return }
      // The status of any network other than the current default says nothing about the one a
      // dial uses.
      guard network == state.current else { return }
      state.currentBlocked = blocked
      if state.foreground {
        manager().onDefaultNetworkBlockedChanged(blocked)
      } else {
        state.blockedUnreported = blocked
      }
    }
  }
}
