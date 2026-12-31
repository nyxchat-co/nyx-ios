import Foundation
import NyxFoundation
import NyxProtocol

/// The `call-relay` control frame (`docs/protocols/calls.md`, "Mediator control plane") and the
/// failures a call reads out of the mediator's answers (`docs/protocols/calls.md`, "Mediator
/// control plane").
public enum CallRelay {
  public static let typeRelay = "https://didcomm.org/navia/1.0/call-relay"
  public static let typeIceServersRequest = "https://didcomm.org/navia/1.0/ice-servers-request"
  public static let typeIceServersRelease = "https://didcomm.org/navia/1.0/ice-servers-release"
  public static let typeIceServers = "https://didcomm.org/navia/1.0/ice-servers"
  /// The mediator to the caller: the offer relay `request_id` names was dismissed
  /// (`docs/protocols/calls.md`, "Ring dismiss").
  public static let typeRingDismissed = "https://didcomm.org/navia/1.0/call-ring-dismissed"

  /// What a relay asks the mediator to push to the callee's locked device.
  public enum Wake: String, Sendable, Hashable {
    /// An offer: ring the device.
    case ring
    /// The end of an unanswered call: end the ring a `ring` woke, if one did.
    case cancel
  }

  /// The members of a relay body besides `session`: `next`, `auth` (the ring token, base64url),
  /// `ttl_s`, `wake` (`{"kind": "ring"}` or `{"kind": "cancel"}`, when there is one), `dismiss`
  /// (true beside the ring of an offer whose decline this socket wants to hear of) and `json`,
  /// the JWE object exactly as the pack returned it.
  ///
  /// - Returns: nil when `jwe` is not a JSON object or the body would pass 64 KiB.
  public static func members(
    kind: CallSignal.Kind, next: String, token: Data, jwe: String, wake: Wake?,
    dismiss: Bool = false
  ) -> JSONObject? {
    guard let jweObject = try? JSONObject(parsing: jwe) else { return nil }
    var members = JSONObject()
    members.put("next", next)
    members.put("auth", Base64Url.encode(token))
    members.put("ttl_s", kind.relayTtlSeconds)
    if let wake {
      var mark = JSONObject()
      mark.put("kind", wake.rawValue)
      members.put("wake", mark)
    }
    if dismiss { members.put("dismiss", true) }
    members.put("json", jweObject)
    guard let text = members.serialized(), text.utf8.count <= CallConstants.maxRelayBodyBytes
    else { return nil }
    return members
  }

  /// The members of an `ice-servers-release`: the username of the grant.
  public static func releaseMembers(username: String) -> JSONObject {
    var members = JSONObject()
    members.put("username", username)
    return members
  }
}

/// Why a call could not be placed or continued, as the screens word it (`docs/protocols/calls.md`,
/// "On the device").
public enum CallFailure: Sendable, Hashable {
  /// `not_callable`: "{name} can't take calls right now", the same for a block, an old app and a
  /// closed conversation.
  case notCallable
  /// `rate_limited`: "Too many call attempts, try again in a moment".
  case rateLimited
  /// `payment_required` on a ring, with no token in the wallet to pay for the mark: placing a call
  /// needs a subscription.
  case needsSubscription
  /// `unavailable` and everything else the mediator refuses with: "Calls are unavailable right
  /// now".
  case unavailable
  /// The call cannot start on this connection: no `call/2` or `ice-servers/1`, Navia closed, no
  /// socket, Tor mode.
  case notSupported
  /// No usable TURN grant arrived in time.
  case noGrant
  /// Media could not be established or kept.
  case mediaFailed
}

extension CallFailure {
  /// What a mediator NACK of a call frame means for the user.
  public static func of(_ code: NackCode) -> CallFailure {
    switch code {
    case .notCallable: .notCallable
    case .rateLimited: .rateLimited
    case .paymentRequired: .needsSubscription
    default: .unavailable
    }
  }
}
