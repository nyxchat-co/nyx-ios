/// A peer message packed for the own mediator: a sealed-sender `routing/2.0/forward` whose
/// recipient's DID document names that mediator.
///
/// Its description names the size only: the frame is ciphertext addressed to a peer, and the id
/// names it for the mediator.
public struct RoutedFrame: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  /// The frame to write to the socket.
  public let frame: String

  /// The id of the forward. The mediator answers it with an ACK or a NACK naming this id, so a
  /// sender knows whether the frame was queued, or why it was refused.
  public let ackId: String

  /// The marks a `payment_required` NACK of this frame is answered by funding: the recipient's
  /// DID, which the frame cannot go without, and our own DID of the chat, so that the recipient
  /// can write back, which it can. Both empty for a frame that never pays (a whistle's).
  public let payRequired: [PayMark]
  public let payOptional: [PayMark]

  /// The peer's DID the forward is for, where the sender acts on a refusal that says the DID is
  /// closed; nil otherwise.
  public var destination: String?

  public init(
    frame: String, ackId: String, payRequired: [PayMark] = [], payOptional: [PayMark] = []
  ) {
    self.frame = frame
    self.ackId = ackId
    self.payRequired = payRequired
    self.payOptional = payOptional
  }

  /// A frame is its bytes and its id: the marks only say how to pay for it.
  public static func == (lhs: RoutedFrame, rhs: RoutedFrame) -> Bool {
    lhs.frame == rhs.frame && lhs.ackId == rhs.ackId
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(frame)
    hasher.combine(ackId)
  }

  public var description: String { "RoutedFrame(frameLength=\(frame.utf16.count))" }

  public var debugDescription: String { description }
}
