import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxOnion
import NyxTor

/// Moves the main account between the clearnet and Tor ("Use Tor for all chats",
/// `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"): the only code that
/// moves `MediatorRouteStore.setLevel(_:)` between the clearnet and Tor, and so the only way the
/// route goes back to the clearnet, which the person asks for by choosing the standard level.
///
/// A move is the whole migration: the choice is stored, the socket is retired and the new route is
/// dialled (`moveSocket`, `WebSocketManager.onRouteChanged()`); the messages that waited stay in
/// the outbox and go out on the new connection, and the grants and transfers of an attachment follow
/// the route through `RoutedBlobTransfers`.
///
/// - **On.** The choice is stored first, which closes the `ClearnetGate` of every clearnet session;
///   the calls those sessions still have in flight are cancelled (`stopClearnet`), so not a byte
///   more leaves for a clearnet host; the clearnet socket is closed before the onion dial starts.
/// - **Off.** The choice is stored (an off that cannot be written leaves Tor on), the onion socket
///   is closed and the clearnet dialled, and what the main account held of Tor, its two ports and
///   its hold, is given back (`MainOnionRoute.release()`).
public final class MediatorRouteController: Sendable {
  private let store: MediatorRouteStore
  private let onion: MainOnionRoute
  private let onionHosts: OnionHosts
  private let moveSocket: @Sendable () -> Void
  private let stopClearnet: @Sendable () -> Void
  private let log: NyxLog

  public init(
    store: MediatorRouteStore, onion: MainOnionRoute, onionHosts: OnionHosts,
    moveSocket: @escaping @Sendable () -> Void, stopClearnet: @escaping @Sendable () -> Void,
    log: NyxLog
  ) {
    self.store = store
    self.onion = onion
    self.onionHosts = onionHosts
    self.moveSocket = moveSocket
    self.stopClearnet = stopClearnet
    self.log = log
  }

  /// Whether this build can use the onion route: it carries an onion address.
  public var isAvailable: Bool { !onionHosts.isEmpty }

  /// Turns the route to Tor, at `level` (`.tor` or `.maximum`).
  ///
  /// - Returns: whether the choice was stored; a build with no onion address stores nothing.
  public func turnOn(level: PrivacyLevel = .tor) -> Bool {
    guard isAvailable else { return false }
    let stored = store.setLevel(level)
    // The gate is shut now; what the clearnet sessions had started is stopped, and the socket with it
    stopClearnet()
    moveSocket()
    return stored
  }

  /// Moves between the `.tor` and `.maximum` levels: the route stays on Tor, so only the choice is
  /// stored.
  ///
  /// - Returns: whether the choice was stored.
  public func changeTorLevel(_ level: PrivacyLevel) -> Bool { store.setLevel(level) }

  /// Turns the route back to the clearnet.
  ///
  /// `leaving` is the level the person leaves through the offer of Standard, stored as the way
  /// back before anything of Tor is given up.
  ///
  /// - Returns: whether the route is now the clearnet; false when the choice could not be written
  ///   and Tor stays on.
  public func turnOff(leaving: PrivacyLevel? = nil) async -> Bool {
    guard store.setLevel(.standard, leaving: leaving) else {
      log.warning("The route was not turned off: the choice could not be stored")
      return false
    }
    moveSocket()
    await onion.release()
    return true
  }
}
