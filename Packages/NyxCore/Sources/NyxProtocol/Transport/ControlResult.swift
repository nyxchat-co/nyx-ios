/// Outcome of one control request to the mediator (`docs/protocols/whistles.md`, "Transport: one
/// socket over Tor per whistle" and "Replies and NACKs"). The mediator answers each control frame
/// with exactly one direct frame: its ACK, or in place of the ACK a content reply or a NACK.
///
/// `acked`, `replied` and `nacked` say what the mediator did. `timedOut` and `connectionLost` leave
/// it unknown: the frame was written and may or may not have been handled, so a request sent again
/// with a fresh id may be handled twice. `notSent` means nothing was written.
public enum ControlResult: Sendable, Equatable {
  /// The mediator ACKed the request. For a request that expects a content reply, a plain ACK
  /// comes from a mediator that does not serve its type, and reads as the feature being absent.
  case acked

  /// The mediator answered with a content reply of `type` that names the request by its
  /// `request_id`. `body` is the reply's body as JSON text, `request_id` included. A reply can
  /// carry grants, URLs and tokens, so the description and the mirror leave it out.
  case replied(type: String, body: String)

  /// The mediator refused the request. `retryAfterSeconds` is the wait the NACK named, in whole
  /// seconds, or nil when it named none. Only `NackCode.rateLimited` and `NackCode.unavailable`
  /// carry one.
  case nacked(code: NackCode, retryAfterSeconds: Int64?)

  /// Nothing was written to the socket, for the reason given.
  case notSent(Reason)

  /// The frame was written and no answer came within the wait.
  case timedOut

  /// The frame was written and its connection ended before an answer came.
  case connectionLost

  /// Why a control request wrote nothing. The raw value is the name Android gives the reason.
  public enum Reason: String, Sendable, CaseIterable {
    /// No authenticated connection.
    case notConnected = "NOT_CONNECTED"

    /// The connection's AUTH ACK carried no session: a mediator before navia-server 1.2.8, which
    /// is sent no control frame.
    case noSession = "NO_SESSION"

    /// The connection's session does not list every feature the request needs.
    case featureNotListed = "FEATURE_NOT_LISTED"

    /// The app lock's deadline has passed, and the session is closing.
    case sessionClosing = "SESSION_CLOSING"

    /// No socket DID to send from, or it could not be read.
    case noSocketDID = "NO_SOCKET_DID"

    /// Navia is closed, as behind the app lock; nothing here reopens it.
    case naviaClosed = "NAVIA_CLOSED"

    /// The frame could not be built or packed.
    case packFailed = "PACK_FAILED"

    /// The connection the frame was built for ended or was replaced before the write.
    case connectionChanged = "CONNECTION_CHANGED"

    /// A request with the same id is still waiting for its answer.
    case idInUse = "ID_IN_USE"

    /// The packed frame is over the app's frame budget (`FrameTooLargeError`).
    case frameTooLarge = "FRAME_TOO_LARGE"

    /// The socket refused the frame: it is closing, or its buffer is full.
    case socketRefused = "SOCKET_REFUSED"
  }
}

extension ControlResult: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  /// The result as Android's `toString()` writes it, `Replied(type=…)` without the body.
  public var description: String {
    switch self {
    case .acked: "Acked"
    case .replied(let type, _): "Replied(type=\(type))"
    case .nacked(let code, let retryAfterSeconds):
      // Android writes the constant's name, which is the code in upper case
      "Nacked(code=\(code.rawValue.uppercased()), retryAfterSeconds="
        + (retryAfterSeconds.map(String.init) ?? "null") + ")"
    case .notSent(let reason): "NotSent(reason=\(reason.rawValue))"
    case .timedOut: "TimedOut"
    case .connectionLost: "ConnectionLost"
    }
  }

  public var debugDescription: String { description }

  public var customMirror: Mirror {
    switch self {
    case .replied(let type, _): Mirror(self, children: ["type": type], displayStyle: .enum)
    case .nacked(let code, let retryAfterSeconds):
      Mirror(
        self,
        children: ["code": code, "retryAfterSeconds": retryAfterSeconds as Any],
        displayStyle: .enum
      )
    case .notSent(let reason): Mirror(self, children: ["reason": reason], displayStyle: .enum)
    case .acked, .timedOut, .connectionLost: Mirror(self, children: [:], displayStyle: .enum)
    }
  }
}

/// Outcome of sending a DIDComm message and waiting for the mediator's answer.
///
/// The mediator answers a client message with an ACK, or a NACK, whose `body.ids` array contains
/// the `id` the client put inside its packed message (for a peer message, the id of its forward,
/// `RoutedFrame.ackId`), so an answer can be correlated to exactly one outbound message instead of
/// "any message whose type contains ack".
public enum AckResult: Sendable, Equatable {
  /// The mediator ACKed the exact message id we sent.
  case acked

  /// The mediator refused the message and said why. A NACKed frame had no effect, so sending it
  /// again is safe. `retryAfterSeconds` is the NACK's `retry_after_s`, when it carried one.
  case nacked(code: NackCode, retryAfterSeconds: Int64?)

  /// The mediator asked for a mark, and asked again although one was just paid for. Nothing was
  /// delivered; each further try can cost another token, so it counts against the frame.
  case unpaidAgain

  /// No matching ACK arrived within the timeout.
  case timedOut

  /// The socket was not usable when the send was attempted.
  case notConnected

  /// The socket dropped (or the send failed) while waiting.
  case failed(reason: String)

  /// Returns for `acked` and throws for every other result, the way a send that does not reach the
  /// mediator's queue reads to its caller, none of them carrying text of the frame: a
  /// `MediatorNackedError` for a NACK (the frame had no effect), a `SendUnconfirmedError` for
  /// `timedOut` and `failed` (the frame was written and its fate is unknown), and
  /// `WebSocketSendError.notConnected` for `notConnected` (nothing was written).
  public func requireAcked() throws {
    switch self {
    case .acked: return
    case .nacked(let code, let retryAfterSeconds):
      throw MediatorNackedError(code: code, retryAfterSeconds: retryAfterSeconds)
    case .unpaidAgain: throw MediatorNackedError(code: .unavailable, retryAfterSeconds: nil)
    case .timedOut: throw SendUnconfirmedError(reason: "The mediator did not answer in time")
    case .notConnected: throw WebSocketSendError.notConnected
    case .failed(let reason): throw SendUnconfirmedError(reason: "The send failed: \(reason)")
    }
  }
}

/// The mediator refused a frame with a NACK (`AckResult.nacked`): nyx-android's
/// `MediatorNackedException`. A caller that holds a send for `NackCode.updateRequired` or
/// `NackCode.rateLimited` reads `code` and `retryAfterSeconds`. The description names the code
/// only.
public struct MediatorNackedError: Error, Sendable, Equatable, CustomStringConvertible {
  /// Why the mediator refused the frame.
  public let code: NackCode

  /// `retry_after_s` of the NACK, when it carried one.
  public let retryAfterSeconds: Int64?

  public init(code: NackCode, retryAfterSeconds: Int64?) {
    self.code = code
    self.retryAfterSeconds = retryAfterSeconds
  }

  public var description: String { "The mediator refused the frame: \(code.rawValue)" }
}

/// A frame was written to the socket, and the mediator's answer did not come: the wait timed out or
/// the connection dropped under it (`AckResult.timedOut`, `.failed`): nyx-android's
/// `SendUnconfirmedException`. The frame may or may not have reached the mediator's queue, so a
/// caller that undoes local state the peer may already act on (a pending conversation, a minted
/// DID) must not undo it for this; a caller that sends the frame again must be safe to repeat. The
/// description carries no text of the frame.
public struct SendUnconfirmedError: Error, Sendable, Equatable, CustomStringConvertible {
  public let reason: String

  public init(reason: String) {
    self.reason = reason
  }

  public var description: String { reason }
}

/// Why `WebSocketManager.sendRoutedUnconfirmed(_:)` wrote nothing: nyx-android's
/// `IllegalStateException`s, with the same messages.
public enum WebSocketSendError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The socket is not authenticated.
  case notConnected

  /// The socket refused the frame: it is closing, or its queue is full.
  case notEnqueued

  public var description: String {
    switch self {
    case .notConnected: "WebSocket is not connected"
    case .notEnqueued: "Frame was not enqueued"
    }
  }
}

/// Why the mediator refuses this build's forwards (`docs/protocols/whistles.md`, "Transport: one
/// socket over Tor per whistle", "The connection's session"): nyx-android's
/// `domain/websocket/model/UpdateRequired.kt`. Reading, receiving and ACKing carry on; only sending
/// is refused, until the app is updated or the mediator lowers the value.
public struct UpdateRequired: Sendable, Hashable {
  /// The build the mediator asks for, or nil when only a NACK said so and the session named none.
  public let minClient: Int64?

  public init(minClient: Int64?) {
    self.minClient = minClient
  }
}
