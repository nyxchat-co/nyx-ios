/// The socket a frame came from, when it is not the main socket: one whistle link's own socket to
/// the mediator's onion service (`docs/protocols/whistles.md`, "Transport: one socket over Tor per
/// whistle").
///
/// A frame offered with an origin runs through the one inbound pipeline, and the origin settles
/// it: it says when its socket has ended, which drops the frame so the mediator redelivers it, and
/// it sends the delivery's ACK on its own socket. The main socket's connection, its generation and
/// its ACK writer take no part.
public protocol InboundOrigin: Sendable {
  /// The whistle account this socket authenticated as.
  var whistleDid: String { get }

  /// True when this socket is a mailbox link: its `lane:"call"` frames go to the call layer, and
  /// are ACKed on this socket. A whistle link never carries calls.
  var isMailbox: Bool { get }

  /// True once the socket has ended or been stopped: nothing it carried is handled or ACKed.
  func isRetired() -> Bool

  /// Sends the ACK of the delivery `target` names (its `delivery_id`, or the inner message id) on
  /// this socket. Returns at once.
  func ack(target: String)

  /// The mediator's time `receivedAt` on the device clock, never later than `now`, by the clock
  /// reading of this origin's own socket: no link lends its estimate to another.
  func onDeviceClock(_ receivedAt: Int64, now: Int64) -> Int64
}

/// Where a whistle link hands the queued deliveries it reads: the one inbound pipeline, so a
/// whistle's frames get the same decode, journal, handlers and ACK as the main socket's.
public protocol InboundDeliveries: Sendable {
  /// Queues `frame`, a queued delivery read from `origin`'s socket.
  ///
  /// - Returns: false when the pipeline is closed and the frame was dropped; the link closes.
  func offer(_ frame: String, origin: any InboundOrigin) -> Bool
}

extension InboundOrigin {
  public var isMailbox: Bool { false }

  public func onDeviceClock(_ receivedAt: Int64, now: Int64) -> Int64 { min(receivedAt, now) }
}
