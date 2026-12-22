import Foundation
import NyxFoundation

/// The DIDComm plaintexts the app writes to the mediator before Navia packs them, member for member
/// as nyx-android builds them with org.json, so the packed frames carry the same text on both
/// platforms.
///
/// Each takes the mediator's DID, which nyx-android reads from `BuildConfig.FIXED_MEDIATOR_DID`.
public enum MediatorPlaintext {
  /// `https://didcomm.org/navia/1.0/auth`: the connection AUTH, and every per-DID advertise.
  public static let typeAuth = "https://didcomm.org/navia/1.0/auth"

  /// `https://didcomm.org/navia/1.0/ack`: the ACK of a delivery, ours and the mediator's.
  public static let typeAck = "https://didcomm.org/navia/1.0/ack"

  /// `https://didcomm.org/navia/1.0/nack`: the mediator's refusal of a frame
  /// (`MediatorDirectFrame.nackOf(_:)`).
  public static let typeNack = "https://didcomm.org/navia/1.0/nack"

  /// `https://didcomm.org/navia/1.0/call-auth` (`docs/protocols/calls.md`, "Mediator control
  /// plane"): on a mailbox link, sets the verifier of the ring token that makes the mailbox
  /// callable, or clears it.
  public static let typeCallAuth = "https://didcomm.org/navia/1.0/call-auth"

  /// `https://didcomm.org/navia/1.0/push-register` and `push-unregister`: a device's push or wake
  /// registration with the mediator, and its removal.
  public static let typePushRegister = "https://didcomm.org/navia/1.0/push-register"
  public static let typePushUnregister = "https://didcomm.org/navia/1.0/push-unregister"

  /// The platform the AUTH names in its `client` record (`docs/protocols/whistles.md`, "Transport:
  /// one socket over Tor per whistle", "The connection's handshake"), against which the mediator
  /// reads `min_client`.
  public static let clientPlatform = "ios"

  private static let fieldID = "id"
  private static let fieldCallAuth = "call_auth"
  private static let fieldType = "type"
  private static let fieldFrom = "from"
  private static let fieldTo = "to"
  private static let fieldBody = "body"
  private static let fieldSession = "session"
  private static let fieldIDs = "ids"
  private static let fieldChallenge = "challenge"
  private static let fieldClient = "client"
  private static let fieldPlatform = "platform"
  private static let fieldBuild = "build"
  private static let fieldDeviceEpoch = "device_epoch"
  private static let fieldAccount = "account"
  private static let fieldPow = "pow"
  private static let fieldN = "n"
  private static let accountMain = "main"

  /// The AUTH that opens a connection, from the socket DID (`docs/protocols/whistles.md`,
  /// "Transport: one socket over Tor per whistle", "The connection's handshake"): `id`, `from`,
  /// `to`, `type` and a body of the `challenge` of the mediator's hello, echoed, and the `client`
  /// record `{"platform", "build"}` that names this build, with `device_epoch` after them when
  /// `deviceEpoch` is given. nyx-android's `WebSocketManager.createAuthMessage`.
  ///
  /// The epoch is only ever one an install stored (`DeviceEpochRepository`), never made up here:
  /// an old phone that minted one would supersede the phone that took over.
  ///
  /// `onionProof` is the counter of the proof of work of an AUTH on the onion listener: with it the
  /// body also says `"account": "main"`, so the mediator treats the account as a chat account and
  /// not as a whistle's, and carries `"pow": {"n": <counter>}`. A clearnet AUTH carries neither.
  public static func connectionAuth(
    id: String, from: String, mediatorDID: String, challenge: String, platform: String,
    build: Int64, deviceEpoch: Int64? = nil, onionProof: UInt64? = nil
  ) -> String {
    var client = JSONObject()
    client.put(fieldPlatform, platform)
    client.put(fieldBuild, build)
    var body = JSONObject()
    body.put(fieldChallenge, challenge)
    body.put(fieldClient, client)
    if let deviceEpoch { body.put(fieldDeviceEpoch, deviceEpoch) }
    if let onionProof {
      body.put(fieldAccount, accountMain)
      var pow = JSONObject()
      // The counter is a u64 on the wire; the search never gets near the sign bit
      pow.put(fieldN, Int64(clamping: onionProof))
      body.put(fieldPow, pow)
    }
    var message = JSONObject()
    message.put(fieldID, id)
    message.put(fieldFrom, from)
    message.put(fieldTo, JSONArray([mediatorDID]))
    message.put(fieldType, typeAuth)
    message.put(fieldBody, body)
    return text(of: message)
  }

  /// Our ACK of deliveries: `id`, `type`, `from`, `to` and `body: {"ids":[...]}`, in that order.
  public static func ack(id: String, from: String, ids: [String], mediatorDID: String) -> String {
    var body = JSONObject()
    body.put(fieldIDs, JSONArray(ids))
    var message = JSONObject()
    message.put(fieldID, id)
    message.put(fieldType, typeAck)
    message.put(fieldFrom, from)
    message.put(fieldTo, JSONArray([mediatorDID]))
    message.put(fieldBody, body)
    return text(of: message)
  }

  /// A control frame's plaintext: `id`, `type`, `from`, `to` and `body`, in that order, where the
  /// body is `members` as org.json reads its own text of them back, with `session` set to the
  /// connection's nonce, in place when the members have one and last otherwise. nyx-android's
  /// `MediatorControlClient.pack`.
  ///
  /// Reading the members' text back is what Android does, and it changes what is read: `1e5`
  /// goes out as `100000`, `-0.0` as `0`. Nil when org.json cannot write `members` (a NaN or an
  /// infinity in an array), which the request reports as a failed pack.
  public static func control(
    type: String,
    session nonce: String,
    members: JSONObject,
    id: String,
    from: String,
    mediatorDID: String
  ) -> String? {
    guard let membersText = members.serialized(),
      var body = try? JSONObject(parsing: membersText)
    else { return nil }
    body.put(fieldSession, nonce)
    var message = JSONObject()
    message.put(fieldID, id)
    message.put(fieldType, type)
    message.put(fieldFrom, from)
    message.put(fieldTo, JSONArray([mediatorDID]))
    message.put(fieldBody, body)
    return message.serialized()
  }

  /// The members of a `call-auth`, `{"call_auth": <base64url of the 32-byte verifier> | null}`:
  /// `nil` clears the mailbox's verifier.
  public static func callAuthMembers(verifier: Data?) -> JSONObject {
    var members = JSONObject()
    if let verifier {
      members.put(fieldCallAuth, Base64Url.encode(verifier))
    } else {
      try? members.put(fieldCallAuth, .null)
    }
    return members
  }

  /// The text of `message`, which holds strings only and so always has one.
  private static func text(of message: JSONObject) -> String {
    message.serialized() ?? ""
  }
}
