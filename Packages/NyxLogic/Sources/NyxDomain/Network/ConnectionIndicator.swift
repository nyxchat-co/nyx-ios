/// What the connection strip at the top of the app says. The mediator socket is the truth: the
/// strip is hidden while it is authenticated, whatever the system reports about the network.
public enum ConnectionIndicator: Sendable, Hashable {
  /// The socket is authenticated, the session is not open, or the drop is too short to mention.
  case hidden

  /// The socket is down and the system reports no usable network.
  case waitingForNetwork

  /// The socket is down although the system reports a network: the app is dialling or
  /// re-authenticating.
  case connecting
}
