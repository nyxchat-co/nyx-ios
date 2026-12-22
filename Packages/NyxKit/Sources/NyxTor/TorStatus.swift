import NyxFoundation

extension NyxLog.Category {
  /// The Tor transport of anonymous whistles: the controller, the bridges and the onion sessions.
  static let tor = NyxLog.Category("tor")
}

/// Where the Tor client is, as the app sees it.
/// `TorController.status` holds the current one.
///
/// `failed` carries a fixed code (navia-tor's stall codes such as `offline` or `blocked`, its error
/// codes such as `client_init`, or one of the controller's own: `no_onion_hosts`,
/// `invalid_bridge_line`, `pt_start_failed`). A code never names an onion host, a bridge address or
/// a relay. A stall can clear on its own, so `failed` is followed by `bootstrapping` or `ready`
/// when it does.
public enum TorStatus: Sendable, Hashable {
  /// Nothing is running: not started yet, stopped, or wiped.
  case off

  /// The client is building its picture of the network; `percent` is 0 to 100.
  case bootstrapping(percent: Int)

  /// Circuits can be built: a connection to an onion host can go through.
  case ready

  /// The client could not start, or stalled while bootstrapping.
  case failed(code: String)
}
