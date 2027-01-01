import CryptoKit
import Foundation
import NyxFoundation
import NyxProtocol

/// The ring wake of a group call (`docs/protocols/group-calls.md`, "Ring wake"): once a member's
/// `gcall-start` is taken, the starter sends that DID a `call-relay` with `wake: ring`, whose inner
/// message is a `gcall-ring` naming the call. A phone whose app sleeps is woken by a VoIP push, as
/// for a one-to-one ring. A call that ends while its ring lasts sends a `gcall-end` the same way
/// with `wake: cancel`, which the mediator turns into an ordinary message push, and only while the
/// ring is unread.
///
/// The token comes from the ring key the rung DID made and handed to the current members
/// (`GroupRingKeyBody`), so a member that left or was removed holds no key that still rings.
public enum GroupCallRing {
  public static let type = "https://didcomm.org/navia/1.0/gcall-ring"
  /// How long the mediator keeps a cancel, which is of no use to an app that reads it there.
  public static let cancelTtlSeconds: Int64 = 60

  private static let tokenInfo = "navia/gcall-ring/2"
  private static let verifierPrefix = "navia/call-verifier/1"

  /// The token that rings `did` with its ring key `key`: HKDF-SHA256 of the key with an empty
  /// salt, info `navia/gcall-ring/2` followed by the DID, 32 bytes.
  public static func token(key: Data, did: String) -> Data {
    let derived = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: key), salt: Data(),
      info: Data((tokenInfo + did).utf8), outputByteCount: 32)
    return derived.withUnsafeBytes { Data($0) }
  }

  /// The `call_auth` of a group DID: `SHA-256("navia/call-verifier/1" || token)`, the verifier
  /// the mediator checks a one-to-one ring token against.
  public static func verifier(key: Data, did: String) -> Data {
    Data(SHA256.hash(data: Data(verifierPrefix.utf8) + token(key: key, did: did)))
  }

  /// The inner message of a ring or, with `wake` cancel, of its cancel, before the pack:
  /// `{id, type, from, to, body}`.
  public static func message(
    _ wake: CallRelay.Wake, groupId: String, callId: String, from: String, to: String
  ) -> String? {
    var message = JSONObject()
    message.put("id", WireLimits.newID())
    message.put("type", wake == .ring ? type : DIDCommType.gcallEnd.rawValue)
    message.put("from", from)
    message.put("to", JSONArray([to]))
    message.put("body", GroupCallEndBody(groupId: groupId, callId: callId).encoded())
    return message.serialized()
  }

  /// The members of the `call-relay` that carries either besides `session`: as an offer's, with the
  /// token of the member's ring key.
  public static func relayMembers(
    _ wake: CallRelay.Wake, next: String, token: Data, ttlS: Int64, jwe: String
  ) -> JSONObject? {
    guard let jweObject = try? JSONObject(parsing: jwe) else { return nil }
    var mark = JSONObject()
    mark.put("kind", wake.rawValue)
    var members = JSONObject()
    members.put("next", next)
    members.put("auth", Base64Url.encode(token))
    members.put("ttl_s", ttlS)
    members.put("json", jweObject)
    members.put("wake", mark)
    return members
  }
}

/// The `gcall-ring-key` frame, from a linked device `gcall-ring-key-device`: the ring key of the sender's DID in a group, which the members
/// derive its ring token from (`GroupCallRing.token(key:did:)`). `n` grows with every new key, so
/// a key that arrives late never replaces a newer one. A quiet frame: it goes only behind another.
public struct GroupRingKeyBody: Sendable, Equatable, CustomStringConvertible {
  public static let keyBytes = 32

  public let groupId: String
  public let key: Data
  public let n: Int64

  public init(groupId: String, key: Data, n: Int64) {
    self.groupId = groupId
    self.key = key
    self.n = n
  }

  public var description: String { "GroupRingKeyBody(n: \(n))" }

  /// The bytes of a new ring key.
  public static func newKey() -> Data {
    SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
  }

  public func encoded() -> JSONObject {
    var body = JSONObject()
    body.put("group_id", groupId)
    body.put("key", Base64Url.encode(key))
    body.put("n", n)
    return body
  }

  public static func frameOf(
    _ body: GroupRingKeyBody, from: String, to: String, id: String = WireLimits.newID(),
    type: DIDCommType = .gcallRingKey
  ) -> String {
    ControlEnvelope.frame(type, body: body.encoded(), from: from, to: to, id: id)
  }

  /// The key `body` holds, or nil when the group id is blank, the key is not 32 bytes of unpadded
  /// base64url or `n` is not a positive integer.
  public static func decode(_ body: JSONValue?) -> GroupRingKeyBody? {
    guard let object = body?.objectValue,
      let groupId = object.optNonEmptyString("group_id"),
      let key = Base64Url.decode(object.optString("key"), length: keyBytes),
      case .integer(let n)? = object.opt("n"), n > 0
    else { return nil }
    return GroupRingKeyBody(groupId: groupId, key: key, n: n)
  }
}
