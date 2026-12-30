/// What a chat says while all chats go through Tor and the connection to the mediator is not up
/// ("Use Tor for all chats"): the messages written meanwhile stay queued and go out on connecting.
public enum MainTorNotice: Sendable, Equatable {
  /// The wait is still short: nothing is said.
  case quiet

  /// Connecting through Tor.
  case connecting

  /// Tor seems to be blocked here and Nyx is connecting through a bridge.
  case bridging

  /// The wait has gone on longer than usual; the Tor settings are offered.
  case stalled
}
