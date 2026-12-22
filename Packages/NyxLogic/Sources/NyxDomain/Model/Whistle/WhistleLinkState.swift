/// Where the link of one whistle account stands (`docs/protocols/whistles.md`, "Transport: one
/// socket over Tor per whistle"). The chat reads it to say why a message has not left: a send into
/// a whistle never waits on the caller, it stays `sending` and the link sends it once it is
/// `authenticated`.
///
/// `idle`, `waitingForTor`, `connecting`, `authenticated`, `draining`, and back to `idle`.
public enum WhistleLinkState: Sendable, Hashable {
  /// No socket and nothing that asks for one.
  case idle

  /// The link has a reason to connect and Tor is not ready: nothing is dialled, resolved or
  /// packed until it is. `since` is the monotonic instant the wait began.
  case waitingForTor(since: ContinuousClock.Instant)

  /// Dialling, or waiting for the mediator's hello, solving its proof of work, or for the AUTH's
  /// ACK.
  case connecting

  /// The mediator accepted the AUTH: sends and deliveries go through.
  case authenticated

  /// The whistle is being retired: the socket stays until its last ACK is written, then closes.
  case draining
}

/// A whistle that is not closed: `whistleDid` is our own account in it, `conversationId` its
/// thread.
public struct LinkedWhistle: Sendable, Hashable, CustomStringConvertible {
  public let whistleDid: String
  public let conversationId: String

  public init(whistleDid: String, conversationId: String) {
    self.whistleDid = whistleDid
    self.conversationId = conversationId
  }

  /// The ids only would still name a thread; neither is printed.
  public var description: String { "LinkedWhistle" }
}
