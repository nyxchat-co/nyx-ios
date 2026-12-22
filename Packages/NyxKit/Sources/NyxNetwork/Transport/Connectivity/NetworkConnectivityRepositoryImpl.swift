import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import os

/// The app's `NetworkConnectivityRepository`: the port of nyx-android's
/// `data/repository/NetworkConnectivityRepositoryImpl.kt`, over `NWPathMonitor` in place of
/// `ConnectivityManager`.
///
/// The status is derived from this app's network path (`NetworkPathReading`). It is derived again
/// on every change of the path, which covers every interface, VPNs included, and each time the
/// process returns to the foreground.
///
/// A path the system withholds from this app is not "no internet": cellular data turned off for
/// the app, Wi-Fi denied to it, or a VPN its traffic must take that is down leave the device
/// online. A check that finds the app blocked while the process is in the background leaves the
/// status as it was instead of reporting `NetworkStatus.noConnection`. The status is derived again
/// on the return to the foreground and on the next change of the path, such as the block lifting.
///
/// In the foreground a block is given `networkTransitionDelay` to lift, counted from the check
/// that first found it there (the foreground block grace). Changes that find the block still in
/// place do not restart it, so however often the path changes, a block that holds past it is
/// reported as `noConnection`. That status stays until a check finds a usable path: one a change
/// of the path brings, or the one on the next return to the foreground.
///
/// Each check runs `statusCheckDebounce` after the change that asked for it, and a newer change
/// replaces a check still waiting, as rapid path updates come in bursts; the return to the
/// foreground checks at once. A path the system reports satisfied is connected; one with an
/// interface that the system neither validates nor reports down falls back to an HTTP request
/// (`InternetReachability`, the mediator's `/health`), connected on a 200 and a poor connection
/// otherwise. A check before the
/// first path is known leaves the status as it was.
///
/// The repository starts monitoring and observes the process lifecycle as it is built, as
/// Android's does. Nothing it logs names a network or an address.
public final class NetworkConnectivityRepositoryImpl: NetworkConnectivityRepository, Sendable {
  /// How long a check waits for more changes.
  static let statusCheckDebounce: Duration = .milliseconds(1_000)

  /// The grace a block in the foreground has to lift.
  static let networkTransitionDelay: Duration = .milliseconds(3_000)

  private struct State: Sendable {
    var pendingCheck: Task<Void, Never>?
    var inForeground = false
    var foregroundBlockGrace: Task<Void, Never>?
    var graceGeneration: UInt64 = 0
    var foregroundBlockGraceEnded = false
    var isMonitoring = false
  }

  // Starts as connected, so no "no internet" banner shows while the first check runs
  private let status = StateBroadcast(NetworkStatus.connected)
  private let connected = StateBroadcast(true)
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let liveTasks = OSAllocatedUnfairLock(initialState: 0)

  private let paths: any NetworkPathSource
  private let reachability: any InternetReachability
  private let clock: any Clock<Duration>
  private let log: NyxLog
  private let onStatusChange: (@Sendable (NetworkStatus) -> Void)?

  /// The app's repository: the path of an `NWPathMonitor`, the process lifecycle of
  /// `UIApplication` and the health probe of `MediatorHealthProbe` over the app's pinned
  /// `session`, which asks the mediator at `originConfig` and no one else, and answers true without
  /// asking while `gate` is closed.
  public convenience init(
    session: PinnedSession, originConfig: MediatorOriginConfig, gate: ClearnetGate
  ) {
    self.init(
      paths: NWPathMonitorSource(),
      lifecycle: ApplicationProcessLifecycle(),
      reachability: MediatorHealthProbe(
        session: session.session, originConfig: originConfig, gate: gate),
      clock: ContinuousClock(),
      log: NyxLog(.network)
    )
  }

  /// A repository over `paths` and `lifecycle`, timing its debounce and its grace on `clock`.
  /// `onStatusChange` hears each change of the status as it is made, for tests.
  init(
    paths: any NetworkPathSource,
    lifecycle: any ProcessLifecycle,
    reachability: any InternetReachability,
    clock: any Clock<Duration>,
    log: NyxLog,
    onStatusChange: (@Sendable (NetworkStatus) -> Void)? = nil
  ) {
    self.paths = paths
    self.reachability = reachability
    self.clock = clock
    self.log = log
    self.onStatusChange = onStatusChange
    startMonitoringInternal()
    checkNetworkStatus()
    lifecycle.observe { [weak self] foreground in self?.onProcessStateChanged(foreground) }
  }

  // MARK: - NetworkConnectivityRepository

  public var networkStatus: NetworkStatus { status.value }

  public func observeNetworkStatus() -> AsyncStream<NetworkStatus> { status.stream() }

  public var isConnected: Bool { connected.value }

  public func observeIsConnected() -> AsyncStream<Bool> { connected.stream() }

  public func startMonitoring() async throws {
    startMonitoringInternal()
  }

  public func stopMonitoring() async throws {
    let stop = state.withLock { state in
      defer { state.isMonitoring = false }
      return state.isMonitoring
    }
    guard stop else {
      log.debug("Network monitoring not active")
      return
    }
    log.debug("Stopping network connectivity monitoring")
    paths.stop()
  }

  /// The tasks the repository has started that have not finished, for tests: the pending check,
  /// the grace, and a check under way.
  var liveTaskCount: Int { liveTasks.withLock { $0 } }

  // MARK: - Monitoring

  private func startMonitoringInternal() {
    let start = state.withLock { state in
      defer { state.isMonitoring = true }
      return !state.isMonitoring
    }
    guard start else {
      log.debug("Network monitoring already active")
      return
    }
    log.debug("Starting network connectivity monitoring")
    paths.start { [weak self] in self?.onPathChanged() }
  }

  private func onPathChanged() {
    log.debug("Network path changed")
    checkNetworkStatus()
  }

  /// Records the process state, clears any grace a block had in the previous one, and on the
  /// return to the foreground derives the status at once: the status the banner shows may have
  /// been derived in the background, and an unchanged path reports nothing on the return.
  private func onProcessStateChanged(_ foreground: Bool) {
    state.withLock { state in
      state.inForeground = foreground
      Self.clearForegroundBlockGrace(&state)
    }
    if foreground { checkNetworkStatus(debounce: .zero) }
  }

  // MARK: - The check

  /// Replaces any check still waiting with one that runs after `debounce`.
  private func checkNetworkStatus(debounce: Duration = statusCheckDebounce) {
    state.withLock { state in
      state.pendingCheck?.cancel()
      state.pendingCheck = launch { [self] in
        if debounce > .zero {
          do { try await clock.sleep(for: debounce) } catch { return }
        }
        guard !Task.isCancelled else { return }
        await runCheck()
      }
    }
  }

  /// One check: the block, the interface, the system's validation, then the HTTP request.
  private func runCheck() async {
    guard let path = paths.currentPath else {
      log.debug("Network path not known yet - status left as it was")
      return
    }
    if path.isBlockedForThisApp {
      if leavesStatusWhileBlocked() { return }
    } else {
      state.withLock { Self.clearForegroundBlockGrace(&$0) }
    }

    log.debug("Network interface available: \(path.hasInterface)")
    guard path.hasInterface else {
      log.debug("No network interfaces available")
      publish(.noConnection)
      return
    }
    if path.isValidated {
      log.debug("System reports validated connection")
      publish(.connected)
      return
    }
    let reachable = await reachability.isReachable()
    guard !Task.isCancelled else { return }
    log.debug("Internet reachability: \(reachable)")
    publish(reachable ? .connected : .poorConnection)
  }

  /// Decides for a check that found this app blocked whether it leaves the status as it was.
  ///
  /// In the background it does: the device is online, but not for this backgrounded app right
  /// now, which is not what the banner is about. In the foreground it does while the grace runs,
  /// and the first such check starts it. Once the grace has ended with the block in place, the app
  /// has had no network while the user looks on, and the check goes on and reports it.
  private func leavesStatusWhileBlocked() -> Bool {
    state.withLock { state in
      if !state.inForeground {
        log.debug("Network access blocked for this app in the background - status left as it was")
        return true
      }
      if state.foregroundBlockGraceEnded { return false }
      if state.foregroundBlockGrace == nil {
        log.debug("Network access blocked for this app in the foreground - grace started")
        state.graceGeneration &+= 1
        let generation = state.graceGeneration
        state.foregroundBlockGrace = launch { [self] in
          do { try await clock.sleep(for: Self.networkTransitionDelay) } catch { return }
          endForegroundBlockGrace(generation)
        }
      }
      return true
    }
  }

  /// Called by the grace `generation` as it runs out: unless it was cleared in the meantime, marks
  /// the grace ended and derives the status at once.
  private func endForegroundBlockGrace(_ generation: UInt64) {
    let ended = state.withLock { state in
      guard state.foregroundBlockGrace != nil, state.graceGeneration == generation else {
        return false
      }
      state.foregroundBlockGrace = nil
      state.foregroundBlockGraceEnded = true
      return true
    }
    if ended { checkNetworkStatus(debounce: .zero) }
  }

  /// Ends any grace a block in the foreground has, so the next block starts one of its own.
  private static func clearForegroundBlockGrace(_ state: inout State) {
    state.foregroundBlockGrace?.cancel()
    state.foregroundBlockGrace = nil
    state.foregroundBlockGraceEnded = false
  }

  private func publish(_ newStatus: NetworkStatus) {
    if status.set(newStatus) { onStatusChange?(newStatus) }
    connected.set(newStatus == .connected)
  }

  /// Starts `body` in a task of its own, counted in `liveTaskCount` until it returns.
  private func launch(_ body: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
    liveTasks.withLock { $0 += 1 }
    return Task { [liveTasks] in
      await body()
      liveTasks.withLock { $0 -= 1 }
    }
  }
}
