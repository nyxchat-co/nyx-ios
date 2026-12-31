/// Where Tor stands, as the Tor settings screen says it: nyx-android's `TorState`. Tor carries the
/// traffic of anonymous whistles only (`docs/protocols/whistles.md`, "Transport: one socket over
/// Tor per whistle").
public enum TorState: Sendable, Hashable {
  /// Nothing runs: not started yet, stopped, or reset.
  case off

  /// The client is building its picture of the network; `percent` is 0 to 100.
  case connecting(percent: Int)

  /// A connection to the mediator's onion service can go through.
  case connected

  /// Tor did not start or is stuck; the failure says what the person can do about it.
  case failed(TorFailure)
}

/// Why Tor is not connected, in the groups that call for different things from the person.
public enum TorFailure: Sendable, Hashable, CaseIterable {
  /// The phone has no network.
  case offline

  /// The network keeps Tor out: a bridge may help.
  case blocked

  /// The phone's date or time is far off, which Tor cannot work with.
  case clockSkewed

  /// The bridge, or the transport behind it, did not start.
  case bridge

  /// Tor cannot start in this build or on this phone.
  case unavailable

  /// Any other reason.
  case other
}

/// How Tor is reached now.
public enum TorVia: Sendable, Hashable {
  /// Straight to the Tor network.
  case direct

  /// Through Snowflake.
  case snowflake

  /// Through the person's webtunnel bridges.
  case webtunnel
}

/// The route of the Tor client: nyx-android's `TorRouteState`. `via` is the transport that runs, or
/// `direct` while nothing runs; `offline` is true while the phone has no network; `unreachable` is
/// true after a full round of routes has failed, while Nyx keeps trying. A network that was
/// lost and came back starts the round over.
public struct TorRouteState: Sendable, Hashable {
  public let via: TorVia
  public let offline: Bool
  public let unreachable: Bool

  public init(
    via: TorVia = .direct, offline: Bool = false,
    unreachable: Bool = false
  ) {
    self.via = via
    self.offline = offline
    self.unreachable = unreachable
  }
}
