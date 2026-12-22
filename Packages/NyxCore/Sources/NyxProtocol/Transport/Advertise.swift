import Foundation
import NyxFoundation

/// The attributes one advertise of one of our DIDs carries (`docs/protocols/push.md`, "Advertise
/// attributes and hints" and the push protocol), as they stand with push allowed.
///
/// The advertise writer takes them as they are, except that it sends `wake: []` in place of every
/// `wake` while the level allows no push, and that it sends none of them on a connection whose
/// session does not list `push/1`, except `call` and `call_auth`, which go out whenever the
/// session lists `call/2` (`docs/protocols/calls.md`, "Mediator control plane").
public struct AdvertiseAttrs: Sendable, Hashable {
  private static let fieldClass = "class"
  private static let fieldWake = "wake"
  private static let fieldCall = "call"
  private static let fieldCallAuth = "call_auth"

  /// `class`, or nil for the closing advertise, which carries none.
  public let didClass: DidClass?

  /// `wake`: the wake types the DID accepts, empty to clear them.
  public let wake: Set<WakeType>

  /// The peer DID whose ring this DID accepts, or nil when the DID is not callable: only an
  /// `ACTIVE` `DIRECT` conversation's own DID, whose contact is not blocked, carries one. It stays
  /// in the app: the mediator gets only the verifier of the ring token the two DIDs share
  /// (`docs/protocols/calls.md`, "Mediator control plane").
  public let callPeer: String?

  /// The `call_auth` of our DID in a group, the verifier of the token its ring key gives
  /// (`docs/protocols/group-calls.md`, "Ring wake"), or nil when it is no group DID that has a
  /// ring key.
  public let groupVerifier: Data?

  public init(
    didClass: DidClass?, wake: Set<WakeType>, callPeer: String? = nil, groupVerifier: Data? = nil
  ) {
    self.didClass = didClass
    self.wake = wake
    self.callPeer = callPeer
    self.groupVerifier = groupVerifier
  }

  /// These attributes of a callable DID: the peer bound, and `ring` beside the message wake when
  /// `rings`. A DID that accepts no message wake (muted for always) asks for no `ring` either.
  public func callable(peer: String, rings: Bool = true) -> AdvertiseAttrs {
    AdvertiseAttrs(didClass: didClass, wake: wakeTypes(ringing: rings), callPeer: peer)
  }

  /// These attributes of our DID in a group whose ring key gives `verifier`: callable whatever
  /// its size and mute, so `call` tells the mediator neither, and `ring` as `callable(peer:)`.
  public func callable(groupVerifier verifier: Data, rings: Bool) -> AdvertiseAttrs {
    AdvertiseAttrs(didClass: didClass, wake: wakeTypes(ringing: rings), groupVerifier: verifier)
  }

  /// Whether a chat takes a ring now: not muted at all, a timed mute included, and not hidden.
  /// Nothing rings behind a mute or the secret code, since only the mediator can withhold a VoIP
  /// push and the app gets no say before CallKit shows it.
  public static func rings(mutedUntil: Int64?, hidden: Bool, now: Int64) -> Bool {
    !hidden && (mutedUntil.map { $0 <= now } ?? true)
  }

  private func wakeTypes(ringing: Bool) -> Set<WakeType> {
    ringing && wake.contains(.message) ? wake.union([.ring]) : wake
  }

  /// The one closing advertise of a DID that stopped receiving (a deleted or CLOSED conversation,
  /// an expired invite, a PENDING DIRECT row the accept removed): `wake: []` and no class
  /// (`docs/protocols/push.md`, "Advertise attributes and hints").
  public static let closing = AdvertiseAttrs(didClass: nil, wake: [])

  /// A DID of `didClass` that accepts a message wake, or none while `muted`.
  public static func of(_ didClass: DidClass, muted: Bool = false) -> AdvertiseAttrs {
    AdvertiseAttrs(didClass: didClass, wake: muted ? [] : [.message])
  }

  /// The advertise members these attributes give on a connection whose session lists `push/1`:
  /// `class` when there is one, then `wake`, the wake types in their declaration order, or `[]`
  /// while the level allows no push.
  ///
  /// `callListed` is true when the connection's session lists `call/2`, whatever the route, and
  /// `callVerifier` is the 32-byte verifier of the token that rings this DID. A call-capable DID
  /// with a verifier sends `call: true` with its `call_auth`; one that was callable and is not, or
  /// has no verifier, sends `call: false`. `ring` goes out only beside `call: true`.
  public func members(
    backgroundDeliveryOn: Bool, callListed: Bool = false,
    callVerifier: Data? = nil, pushListed: Bool = true
  ) -> JSONObject {
    var members = JSONObject()
    if pushListed, let didClass { members.put(Self.fieldClass, didClass.rawValue) }
    let callable = callListed && (callPeer != nil || groupVerifier != nil) && callVerifier != nil
    var wake = backgroundDeliveryOn ? self.wake : []
    if !callable { wake.remove(.ring) }
    if callListed {
      members.put(Self.fieldCall, callable)
      if callable, let callVerifier {
        members.put(Self.fieldCallAuth, Base64Url.encode(callVerifier))
      }
    }
    // Without `push/1` the mediator knows no wake: the call members go out alone
    if pushListed {
      members.put(
        Self.fieldWake,
        JSONArray(WakeType.allCases.filter(wake.contains).map(\.rawValue))
      )
    }
    return members
  }
}

/// Why one of our DIDs is advertised, which tells the advertise writer where its attributes come
/// from (`docs/protocols/push.md`, "Advertise attributes and hints").
///
/// The writer works the attributes out when it writes the advertise, under the DID's own lock, not
/// when the request was made: two changes of one conversation, or a change and a re-advertise pass
/// that started before it, therefore leave the newer state last.
///
/// On a connection whose session does not list `push/1`, `opening` and `listed` send today's
/// advertise, with no session and no attributes, and `changed` sends nothing, as before.
public enum AdvertiseRequest: Sendable, Hashable {
  /// A DID coming into use, advertised before the row that will hold it is stored: a new invite,
  /// the scanner's PENDING DIRECT DID, a new whistle, a new group DID. It opens as the class
  /// given, accepting a message wake.
  case opening(DidClass)

  /// The re-advertise pass, for a DID that the source given listed. The source's own inputs
  /// (mute, the conversation's state) are read again when the advertise is written; a DID the
  /// source no longer holds by then is skipped, since the change that removed it sent its own
  /// advertise.
  case listed(ReceiveDidSource)

  /// A change to the conversation the DID belongs to: mute or unmute, a conversation turning
  /// ACTIVE, a delete, a close, an invite expired or deleted, or a PENDING DIRECT row removed or
  /// aged out (the re-advertise pass sends that one). The DID is advertised as the app stores it
  /// when the advertise is written, and with the closing advertise (`AdvertiseAttrs.closing`) when
  /// nothing receives on it any more.
  case changed
}

/// Where the re-advertise pass found a DID (`docs/protocols/whistles.md`, "Transport: one socket
/// over Tor per whistle"). A DID found in more than one source counts for the first of them: an
/// invite wins (`docs/protocols/push.md`, "Advertise attributes and hints"). A whistle DID has no
/// source: it is never advertised, since the mediator would tie it to this account.
public enum ReceiveDidSource: Sendable, CaseIterable {
  /// The DID of an invite this device offered that is still pending: class `connection`.
  case invite

  /// Our DID on a DIRECT conversation that can still receive, or our group DID.
  case conversation
}

/// The advertise member `class` (`docs/protocols/push.md`, "Advertise attributes and hints",
/// `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"): the kind a message
/// wake for the advertised DID carries. It needs `push/1` on the connection.
///
/// The raw value is the class as the advertise spells it.
public enum DidClass: String, Sendable, CaseIterable {
  /// Our DID on an ACTIVE DIRECT conversation, and our group DID: "New chat message".
  case chat

  /// The DID of an invite still pending, and our DID on a PENDING DIRECT conversation: "New
  /// connection".
  case connection
}

/// A value of the advertise member `wake` (`docs/protocols/push.md`, "Advertise attributes and
/// hints"): a wake type the advertised DID accepts. It needs `push/1` on the connection.
///
/// `ring` is the other value the mediator knows. It belongs to calls (`docs/protocols/calls.md`,
/// "Mediator control plane"), which are postponed, so the app has no such value and never sends it.
///
/// The raw value is the wake type as the advertise spells it.
public enum WakeType: String, Sendable, CaseIterable {
  /// A message for the DID may wake the device.
  case message
  /// An incoming call may wake the device (`docs/protocols/calls.md`, "Mediator control plane");
  /// only beside `call: true`.
  case ring
}
