import Foundation
import NyxFoundation

/// One dial of the main socket, made ready by a `MediatorSocketDialer`: the route it takes and the
/// way to open the socket on it.
public protocol MediatorDial: Sendable {
  var route: MediatorRoute { get }

  /// Opens the socket, already connecting. It only enqueues work, so the caller may hold its state
  /// lock.
  func open() -> any WebSocketTransport
}

/// The route was not up in time, so nothing was dialled and no try failed.
public struct MediatorRouteNotReady: Error, Sendable, Equatable {
  public init() {}
}

/// How `WebSocketManager` gets its socket: the one place the main account's WebSocket is dialled,
/// and by the route the person chose (`MediatorRouteStore`). A test hands in a scripted one.
public protocol MediatorSocketDialer: Sendable {
  /// Gets one dial ready, outside the manager's state lock: whatever the route needs first (the
  /// onion route waits for Tor to be ready) is done here. `attempt` counts the failed tries since
  /// the last good one, so a dead onion host is followed by the next.
  ///
  /// - Returns: the dial, or nil when this attempt cannot go (a refused URL, a socket that cannot
  ///   be made), which the dial loop retries after its backoff; no other route is tried.
  /// - Throws: `MediatorRouteNotReady` when Tor was not ready in time: the loop asks again shortly
  ///   and its backoff does not grow.
  func prepare(attempt: Int) async throws(MediatorRouteNotReady) -> (any MediatorDial)?

  /// A socket of an onion dial authenticated, so the circuit it took works.
  func onAuthenticated()

  /// The session ended (a lock, a logout): what the onion route held is given back, unless a
  /// newer dial took it up. Returns at once.
  func endSession()

  /// The route is no longer the onion one: what it held is given back now.
  func release() async
}

/// The clearnet route: `url` on the app's pinned session. The session refuses a URL that is not
/// `wss` with a pin naming its host; a dial that fails the rule is not made, and is retried like
/// any other.
public struct ClearnetMediatorDialer: MediatorSocketDialer {
  private struct Dial: MediatorDial {
    let connecting: any WebSocketConnecting
    let url: URL

    var route: MediatorRoute { .clearnet }

    func open() -> any WebSocketTransport { connecting.connect(to: url) }
  }

  private let connecting: any WebSocketConnecting
  private let url: URL

  public init(connecting: any WebSocketConnecting, url: URL) {
    self.connecting = connecting
    self.url = url
  }

  public func prepare(attempt: Int) async -> (any MediatorDial)? {
    Dial(connecting: connecting, url: url)
  }

  public func onAuthenticated() {}

  public func endSession() {}

  public func release() async {}
}

/// The dialer of the app: `onion` while the person's choice is Tor, `clearnet` otherwise, read at
/// each dial. A clearnet dial first gives back what the onion route still holds (a hold left by a
/// dial that the person's turning off overtook), so the client does not run on for a route nobody
/// uses.
public struct RoutedMediatorDialer: MediatorSocketDialer {
  private let route: MediatorRouteStore
  private let clearnet: any MediatorSocketDialer
  private let onion: any MediatorSocketDialer

  public init(
    route: MediatorRouteStore, clearnet: any MediatorSocketDialer,
    onion: any MediatorSocketDialer
  ) {
    self.route = route
    self.clearnet = clearnet
    self.onion = onion
  }

  public func prepare(attempt: Int) async throws(MediatorRouteNotReady) -> (any MediatorDial)? {
    if route.isTor { return try await onion.prepare(attempt: attempt) }
    await onion.release()
    return try await clearnet.prepare(attempt: attempt)
  }

  public func onAuthenticated() { onion.onAuthenticated() }

  public func endSession() { onion.endSession() }

  public func release() async { await onion.release() }
}
