// The bodies of the `navia-whistle` messages (`docs/protocols/whistles.md`, "Handshake messages"):
// `open` and `accept` are 2.0, `close` stays 1.0. nyx-android builds the `open` and the source's
// `close` in `WhistleRepositoryImpl` and reads the organisation's `accept` and `close` there; the
// routing checks around them (the sender DID, the recipient, the message id, the pending record,
// the thread DID's grammar) are the repository's.

/// `body.reason` of a `navia-whistle/1.0/close` (`docs/protocols/whistles.md`, "Handshake
/// messages").
public enum WhistleCloseReason: String, Sendable, CaseIterable {
  case resolved
  case noAction = "no_action"
  case sourceLeft = "source_left"
  case policy
  case expired

  /// The value on the wire.
  public var wireValue: String { rawValue }

  /// The reason `value` names, or nil for an absent or unknown one: `fromWire`.
  public init?(wireValue value: String?) {
    guard let value, let reason = WhistleCloseReason(rawValue: value) else { return nil }
    self = reason
  }
}

/// The body of a `whistle-open`, source to the organisation's opener DID: `org_id`,
/// `nonce` and `protocol`, none of them a name, a clock, a text or anything about the device. The first message is queued and goes to the thread DID after the accept.
///
/// The app only sends it; the organisation's gateway reads it.
public struct WhistleOpenBody: Sendable, Equatable {
  /// The protocol version the source speaks.
  public static let protocolVersion = "2.0"

  /// The organisation's directory id.
  public var orgId: String
  /// 32 random bytes as unpadded base64url, 43 characters, that the accept answers with.
  public var nonce: String

  public init(orgId: String, nonce: String) {
    self.orgId = orgId
    self.nonce = nonce
  }

  /// `org_id`, `nonce`, `protocol`, in that order.
  public func encoded() -> JSONObject {
    JSONObject([
      "org_id": .string(orgId), "nonce": .string(nonce), "protocol": .string(Self.protocolVersion),
    ])
  }
}

/// The body of a `whistle-accept`, organisation opener DID to the source, as the app reads
/// it. `thread_id` and `org_name` are the gateway's and are not read.
public struct WhistleAcceptBody: Sendable, Equatable {
  /// The nonce of the `open` it answers.
  public var nonce: String
  public var orgId: String
  /// The thread DID the organisation participant is rebound to, as the body wrote it: the raw
  /// non-empty `thread_did`, whose grammar the repository checks so that it keeps its own drop
  /// reasons and their order.
  public var threadDid: String?
  /// The organisation's first message, when it sent a non-blank one.
  public var autoReply: String?
  /// What the organisation takes (`docs/protocols/attachments.md`), read from the accept's own
  /// `features` and `attachments` members as a stored features body is read. An accept that says
  /// nothing of attachments, or says it in a form the whistles protocol rejects, reads as taking
  /// nothing.
  public var features: PeerFeatures
  /// The thread DID's `rk`: the keys the Olm session whistle DID to thread DID starts from. Nil
  /// when the body has none or one that is not a whole bundle; the repository drops such an
  /// accept.
  public var bundle: PeerBundle?

  public init(
    nonce: String, orgId: String, threadDid: String? = nil, autoReply: String?,
    features: PeerFeatures, bundle: PeerBundle? = nil
  ) {
    self.nonce = nonce
    self.orgId = orgId
    self.threadDid = threadDid
    self.autoReply = autoReply
    self.features = features
    self.bundle = bundle
  }

  /// The accept `body` carries, or nil when it is not an object or its `nonce` or `org_id` is not
  /// a non-empty string.
  public static func decode(_ body: JSONValue?) -> WhistleAcceptBody? {
    guard let body = body?.objectValue,
      let nonce = body.optNonEmptyString("nonce"),
      let orgId = body.optNonEmptyString("org_id")
    else { return nil }
    let features: PeerFeatures
    if case .valid(let stored) = PeerFeaturesCodec.parse(body) {
      features = stored
    } else {
      features = PeerFeatures(features: [])
    }
    return WhistleAcceptBody(
      nonce: nonce,
      orgId: orgId,
      threadDid: body.optNonEmptyString("thread_did"),
      autoReply: body.optNonEmptyString("auto_reply").flatMap {
        AndroidText.isBlank($0) ? nil : $0
      },
      features: features,
      bundle: PeerBundle.decode(rk: body["rk"])
    )
  }
}

/// The body of a `thread-rebind`, the organisation to the source inside the thread's ratchet
/// session: `{"thread_did", "rk": {"ik", "otk", "kem", "caps"}}`. Members it does not know are ignored.
public struct WhistleRebindBody: Sendable, Equatable {
  /// The new thread DID, as the body wrote it: the raw non-empty `thread_did`, whose grammar and
  /// uses the repository checks so that it keeps its own drop reasons and their order.
  public var threadDid: String?
  /// The new thread DID's `rk`: the keys the new Olm session starts from. Nil when the body has
  /// none or one that is not a whole bundle; the repository drops such a rebind.
  public var bundle: PeerBundle?

  public init(threadDid: String?, bundle: PeerBundle?) {
    self.threadDid = threadDid
    self.bundle = bundle
  }

  /// The rebind `body` carries, or nil when it is not an object.
  public static func decode(_ body: JSONValue?) -> WhistleRebindBody? {
    guard let body = body?.objectValue else { return nil }
    return WhistleRebindBody(
      threadDid: body.optNonEmptyString("thread_did"), bundle: PeerBundle.decode(rk: body["rk"]))
  }
}

/// The body of a `whistle-close`, either direction.
public struct WhistleCloseBody: Sendable, Equatable {
  /// Why the thread closed; nil when a received body names no reason this build knows. The app
  /// closes the thread whatever it says.
  public var reason: WhistleCloseReason?
  /// The organisation's closing note, when it sent a non-blank one. The source sends none.
  public var note: String?
  /// The organisation's `org_id`, as the body wrote it, when it has a non-empty one. Only a close
  /// from the opener DID carries it.
  public var orgId: String?
  /// The thread DID the close names, as the body wrote it, when it has a non-empty one. Only a
  /// close from the opener DID carries it.
  public var threadDid: String?

  public init(
    reason: WhistleCloseReason?, note: String? = nil, orgId: String? = nil,
    threadDid: String? = nil
  ) {
    self.reason = reason
    self.note = note
    self.orgId = orgId
    self.threadDid = threadDid
  }

  /// The source's close: `{"reason"}` alone. It never stores a thread id and has no note to send.
  public static func encoded(reason: WhistleCloseReason) -> JSONObject {
    JSONObject(["reason": .string(reason.wireValue)])
  }

  /// The close `body` carries. A close applies even without a body, so this never fails: a
  /// missing body, or one that is not an object, reads as no reason and no note.
  public static func decode(_ body: JSONValue?) -> WhistleCloseBody {
    guard let body = body?.objectValue else { return WhistleCloseBody(reason: nil) }
    return WhistleCloseBody(
      reason: WhistleCloseReason(wireValue: body["reason"]?.stringValue),
      note: body.optNonEmptyString("note").flatMap { AndroidText.isBlank($0) ? nil : $0 },
      orgId: body.optNonEmptyString("org_id"),
      threadDid: body.optNonEmptyString("thread_did")
    )
  }
}
