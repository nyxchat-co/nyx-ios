import Foundation
import NyxDomain
import NyxFoundation
import NyxOnion
import os

/// What the Tor client needs for the main account's route, beside the whistles' and the Tor
/// screen's: the controller's start with a hold, its release, its sleep, its status and the route
/// that runs.
public protocol MainTor: Sendable {
  var status: TorStatus { get }
  var route: TorRoute { get }
  func statusUpdates() -> AsyncStream<TorStatus>
  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  func release(_ hold: TorHold) async
  func setDormant(_ dormant: Bool) async
}

extension TorController: MainTor {}

/// What the main account needs of Tor while "Use Tor for all chats" is on (`MediatorRouteStore`):
/// the client that runs, and the two isolated ways out, one for the WebSocket and one for the
/// blobs. The main socket and the main blobs go to the mediator's onion service, never to the
/// clearnet host, so every dial and every transfer of the account comes through here.
///
/// - **The hold.** `awaitReady` holds `TorHold.main` before it starts Tor with the saved bridges,
///   so a release by another holder (a whistle, the Tor screen) does not stop the client under the
///   socket. The hold lasts until the session ends (`endSession`) or the route is turned off
///   (`release`). Tor sleeps in the background with the rest of the app: the dial loop and the
///   main transfers run in the foreground only, and the next dial wakes it.
/// - **The keys.** The socket's session is made for `keySocket` and a blob call's for `keyBlob`:
///   two circuits, so a transfer cannot starve the socket's pings or hit the onion service's
///   stream limit. Neither is a DID and neither is a whistle's or the directory's key, so the
///   circuits of the main account are shared with nothing else (`TorHttp`).
/// - **A new circuit.** After `AppConstants.Mediator.onionDialsPerPort` socket sessions none of
///   which authenticated, the port of `keySocket` is given back before the next one, which opens
///   another and so builds a new circuit.
///
/// `endSession` and `release` are the ends of that state: the session (a lock, a logout, a device
/// wipe, which stops Tor itself) and the person turning the route off. A dial that began after
/// `endSession` keeps the hold: the ending applies only while nothing newer has taken it up.
public final class MainOnionRoute: Sendable {
  /// The isolation key of the main WebSocket; the circuits of nothing else.
  public static let keySocket = "nyx-main-socket"

  /// The isolation key of the main account's blob transfers.
  public static let keyBlob = "nyx-main-blob"

  /// How far a wait for Tor came.
  public enum Readiness: Sendable, Equatable {
    case ready
    /// A client runs and was not ready in time.
    case notInTime
    /// No client runs: no onion host, no bridges to read, a launch that failed, a cancelled
    /// caller.
    case notStarted
  }

  private struct State {
    /// Moved by every start of a dial and every `endSession`, so an ending queued earlier can tell
    /// that a newer dial took the hold up.
    var sessions: UInt64 = 0
    var holding = false
    var socket: TorSession?
    /// The socket sessions made on the port of `keySocket` since one authenticated.
    var unanswered = 0
  }

  private let tor: any MainTor
  private let bridges: @Sendable () async throws -> TorBridgeChoice
  private let torHttp: TorHttp
  private let onionHosts: OnionHosts
  private let clock: any Clock<Duration>
  private let log: NyxLog
  private let lifecycle = AsyncLock()
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(
    tor: any MainTor, bridges: @escaping @Sendable () async throws -> TorBridgeChoice,
    torHttp: TorHttp, onionHosts: OnionHosts, clock: any Clock<Duration>, log: NyxLog
  ) {
    self.tor = tor
    self.bridges = bridges
    self.torHttp = torHttp
    self.onionHosts = onionHosts
    self.clock = clock
    self.log = log
  }

  /// The baked onion hosts, in the order a dial tries them.
  public var hosts: [String] { onionHosts.hosts }

  /// Holds `TorHold.main`, starts Tor with the saved bridges and waits up to `wait` for it to be
  /// ready. False when the build has no onion host, the bridges cannot be read, the caller is
  /// cancelled or Tor was not ready in time; the dial is then tried again. Nothing falls back to
  /// another route.
  ///
  /// A cancelled caller takes no hold, and gives back the one it took while it was cancelled.
  public func awaitReady(wait: Duration) async -> Bool {
    await readiness(wait: wait) == .ready
  }

  /// `awaitReady(wait:)`, telling a wait that ran out from a Tor that was not started.
  public func readiness(wait: Duration) async -> Readiness {
    guard !onionHosts.isEmpty else { return .notStarted }
    do {
      try await lifecycle.withLock {
        try Task.checkCancellation()
        let fresh = state.withLock { state in
          state.sessions += 1
          defer { state.holding = true }
          return !state.holding
        }
        do {
          _ = try await tor.start(choice: bridges, hold: .main)
        } catch {
          if fresh { await drop() }
          throw error
        }
        await tor.setDormant(false)
      }
    } catch is CancellationError {
      return .notStarted
    } catch {
      log.warning("Tor was not started for the main route (\(errorTypeName(error)))")
      return .notStarted
    }
    if await ready(within: wait) { return .ready }
    // `start` does not throw for a launch that failed: no route is up then
    return tor.route.via == nil ? .notStarted : .notInTime
  }

  /// A new session on `keySocket`, whose WebSocket tasks report to `observer`. The session of an
  /// earlier dial ends.
  ///
  /// - Throws: `TorNotRunningError` when Tor does not run, `TorEngineError` when the native client
  ///   refuses the port.
  public func socketSession(observer: any TorWebSocketObserver) async throws -> TorSession {
    let spent = state.withLock { state in
      guard state.unanswered >= AppConstants.Mediator.onionDialsPerPort else { return false }
      state.unanswered = 0
      return true
    }
    if spent { torHttp.release(Self.keySocket) }
    let session = try await torHttp.session(for: Self.keySocket, webSocketObserver: observer)
    let previous = state.withLock { state in
      state.unanswered += 1
      defer { state.socket = session }
      return state.socket
    }
    previous?.end()
    return session
  }

  /// A socket made by `socketSession(observer:)` authenticated: its port is good.
  public func socketAuthenticated() {
    state.withLock { $0.unanswered = 0 }
  }

  /// A session for one blob call, on `keyBlob`.
  ///
  /// - Throws: `TorNotRunningError` when Tor does not run, `TorEngineError` when the native client
  ///   refuses the port.
  public func blobSession() async throws -> TorSession {
    try await torHttp.session(for: Self.keyBlob)
  }

  /// A session on a circuit of its own, `isolationKey`, for a caller that must share none with the
  /// account's socket or blobs (a group call's room).
  ///
  /// - Throws: `TorNotRunningError` when Tor does not run, `TorEngineError` when the native client
  ///   refuses the port.
  public func session(isolatedBy isolationKey: String) async throws -> TorSession {
    try await torHttp.session(for: isolationKey)
  }

  /// Gives back the port of `isolationKey`.
  public func release(isolatedBy isolationKey: String) {
    torHttp.release(isolationKey)
  }

  /// The session ended: after the call in flight, and only if no newer dial has taken the route up
  /// since, both ports are given back and the hold ends. Returns at once.
  public func endSession() {
    let ended: UInt64? = state.withLock { state in
      guard state.holding || state.socket != nil else { return nil }
      state.sessions += 1
      return state.sessions
    }
    guard let ended else { return }
    Task {
      try? await lifecycle.withLock {
        if state.withLock({ $0.sessions }) == ended { await drop() }
      }
    }
  }

  /// The person turned the route off: both ports are given back and the hold ends. It finishes even
  /// when its caller is cancelled.
  public func release() async {
    guard state.withLock({ $0.holding || $0.socket != nil }) else { return }
    await Task {
      try? await lifecycle.withLock { await drop() }
    }.value
  }

  private func drop() async {
    let wasHolding = state.withLock { state in
      state.socket = nil
      state.unanswered = 0
      defer { state.holding = false }
      return state.holding
    }
    torHttp.release(Self.keySocket)
    torHttp.release(Self.keyBlob)
    if wasHolding { await tor.release(.main) }
  }

  /// Whether Tor is ready within `wait`.
  private func ready(within wait: Duration) async -> Bool {
    await withTaskGroup(of: Bool.self) { [tor, clock] group in
      group.addTask {
        for await status in tor.statusUpdates() where status == .ready { return true }
        return false
      }
      group.addTask {
        try? await clock.sleep(for: wait)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }
}
