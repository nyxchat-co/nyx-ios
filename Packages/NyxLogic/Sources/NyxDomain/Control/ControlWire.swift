/// The one way a control frame leaves the device: packed for a recipient, written on the socket and
/// confirmed by the mediator's ACK, the path a chat message takes (`ratchet` seal included). A
/// port, so the outbox that owns the retries is tested without Navia or a socket: nyx-android's
/// `ControlWire`.
public protocol ControlWire: Sendable {
  /// Sends `envelope`, a DIDComm document, from `from` to `to` and waits for the mediator's answer.
  /// It never throws except for cancellation: every other failure is a `WireResult`.
  func send(envelope: String, from: String, to: String) async throws -> WireResult
}

/// How one send of a control frame ended, in the terms the outbox acts on.
public enum WireResult: Sendable, Hashable {
  /// The mediator queued the frame: the row it came from is done.
  case acked

  /// The pair has no ratchet session yet; the session's arrival is the signal to try again, and no
  /// attempt is spent.
  case noSession

  /// The frame can never be accepted as it is (a refusal that repeating does not change): the row
  /// is dropped.
  case refused

  /// The frame was written and the outcome is unknown, it could not be packed this time, or it was
  /// refused for want of payment right after a token was paid: the row stays, one try poorer.
  case unconfirmed

  /// The mediator wants the recipient paid for and no token does: the row waits, and only the
  /// frames to this recipient wait with it.
  case unpaid

  /// Nothing can be sent now (no connection, a rate limit, an update owed, the app locked): the
  /// pass stops and the row stays.
  case held
}
