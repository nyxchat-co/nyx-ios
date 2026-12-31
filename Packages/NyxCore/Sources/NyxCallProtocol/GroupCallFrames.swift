import Foundation
import NyxFoundation
import NyxProtocol

/// The `gcall-start` frame (`docs/protocols/group-calls.md`, "Group frames"): a member opened a
/// room for the group. Sent over the group's ratchet sessions like every group frame, so the
/// secret reaches members only.
public struct GroupCallStartBody: Sendable, Equatable, CustomStringConvertible {
  public let groupId: String
  public let callId: String
  public let secret: GroupCallSecret
  public let video: Bool

  public init(groupId: String, callId: String, secret: GroupCallSecret, video: Bool) {
    self.groupId = groupId
    self.callId = callId
    self.secret = secret
    self.video = video
  }

  public var description: String { "GroupCallStartBody(video: \(video))" }

  public func encoded() -> JSONObject {
    var body = JSONObject()
    body.put("group_id", groupId)
    body.put("call_id", callId)
    body.put("secret", secret.encoded)
    body.put("media", JSONArray(video ? ["audio", "video"] : ["audio"]))
    return body
  }

  public static func frameOf(
    _ body: GroupCallStartBody, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.gcallStart, body: body.encoded(), from: from, to: to, id: id)
  }

  /// The start `body` holds, or nil when an id is blank or not a UUID, the secret is not 32 bytes
  /// or `media` names no audio.
  public static func decode(_ body: JSONValue?) -> GroupCallStartBody? {
    guard let object = body?.objectValue,
      let groupId = object.optNonEmptyString("group_id"),
      let callId = GroupCallId.canonical(object.optString("call_id")),
      let secret = GroupCallSecret(encoded: object.optString("secret")),
      let media = object.optJSONArray("media")
    else { return nil }
    var kinds: Set<String> = []
    for index in 0..<media.count { kinds.insert(media.optString(index)) }
    guard kinds.contains("audio") else { return nil }
    return GroupCallStartBody(
      groupId: groupId, callId: callId, secret: secret, video: kinds.contains("video"))
  }
}

/// The `gcall-end` frame: the last participant left, or the starter cancelled. Held: it never
/// leaves alone, so it wakes nobody.
public struct GroupCallEndBody: Sendable, Equatable {
  public let groupId: String
  public let callId: String

  public init(groupId: String, callId: String) {
    self.groupId = groupId
    self.callId = callId
  }

  public func encoded() -> JSONObject {
    var body = JSONObject()
    body.put("group_id", groupId)
    body.put("call_id", callId)
    return body
  }

  public static func frameOf(
    _ body: GroupCallEndBody, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.gcallEnd, body: body.encoded(), from: from, to: to, id: id)
  }

  public static func decode(_ body: JSONValue?) -> GroupCallEndBody? {
    guard let object = body?.objectValue,
      let groupId = object.optNonEmptyString("group_id"),
      let callId = GroupCallId.canonical(object.optString("call_id"))
    else { return nil }
    return GroupCallEndBody(groupId: groupId, callId: callId)
  }
}

/// A call id is a UUID, compared lower-case: two starts in one group order by it.
public enum GroupCallId {
  public static func make() -> String { UUID().uuidString.lowercased() }

  /// `text` as a lower-case UUID, or nil when it is not one.
  public static func canonical(_ text: String) -> String? {
    UUID(uuidString: text)?.uuidString.lowercased()
  }
}

/// The frames of the mediator's control plane for group calls (`docs/protocols/group-calls.md`,
/// "Mediator").
public enum GroupCallControl {
  public static let typeOpen = "https://didcomm.org/navia/1.0/gcall-open"

  /// The members of a `gcall-open` besides `session`: the starter's own queue `did`, the 32-hex
  /// `room` and the verifier `room_auth`.
  public static func openMembers(did: String, secret: GroupCallSecret) -> JSONObject {
    var members = JSONObject()
    members.put("did", did)
    members.put("room", secret.room)
    members.put("room_auth", secret.roomAuth)
    return members
  }

  /// The body of `POST /gcall/peek`: the join's proof without a pid.
  public static func peekBody(secret: GroupCallSecret) -> Data {
    var body = JSONObject()
    body.put("room", secret.room)
    body.put("auth", secret.joinAuth)
    return Data((body.serialized() ?? "{}").utf8)
  }

  /// The body of `POST /gcall/join`.
  public static func joinBody(secret: GroupCallSecret, pid: String) -> Data {
    var body = JSONObject()
    body.put("room", secret.room)
    body.put("auth", secret.joinAuth)
    body.put("pid", pid)
    return Data((body.serialized() ?? "{}").utf8)
  }
}

/// What `POST /gcall/join` hands back: where the SFU is, the LiveKit token for the one pid, and the
/// relay-only TURN credential.
public struct GroupCallJoinGrant: Sendable, Equatable, CustomStringConvertible {
  public let sfuURL: String
  public let token: String
  public let ice: IceServersGrant
  /// Seconds the token lives from receipt.
  public let ttlSeconds: Int64

  public var description: String { "GroupCallJoinGrant(servers: \(ice.servers.count))" }

  public init(sfuURL: String, token: String, ice: IceServersGrant, ttlSeconds: Int64) {
    self.sfuURL = sfuURL
    self.token = token
    self.ice = ice
    self.ttlSeconds = ttlSeconds
  }

  /// The grant in `body`, or nil when the SFU is not a `wss:` URL, the token is empty or the TURN
  /// part fails `IceServersGrant.parse` (no relay policy, no TURN URL).
  public static func parse(body: String) -> GroupCallJoinGrant? {
    guard let object = try? JSONObject(parsing: body),
      let sfu = object.optNonEmptyString("sfu"), sfu.lowercased().hasPrefix("wss://"),
      let token = object.optNonEmptyString("token"),
      let ice = IceServersGrant.parse(body: body)
    else { return nil }
    return GroupCallJoinGrant(
      sfuURL: sfu, token: token, ice: ice,
      ttlSeconds: max(1, object.optLong("ttl_s", fallback: 600)))
  }
}

/// What the key provider of the frame cryptor is given (`docs/protocols/group-calls.md`, "Key
/// wire"): the raw 32 key bytes as they travel in the `key` message, the call id in UTF-8 as the
/// ratchet salt and the uncrypted magic bytes.
public enum GroupCallKeyWire {
  /// The uncrypted magic bytes of the key provider.
  public static let magicBytes = Data("NYX-GCALL".utf8)

  /// The ratchet salt of the call `callId`.
  public static func ratchetSalt(callId: String) -> Data { Data(callId.utf8) }
}

/// A message between participants through the SFU's data channel, inside the ratchet ciphertext
/// (`docs/protocols/group-calls.md`, "Inside the room"): our key for the receiver, or a request for
/// its key. `call` and `pid` bind it to this call and this join of the sender. A sender that sits
/// under a device DID names its account's root DID in the group as well, as `root`.
public enum GroupCallDataMessage: Sendable, Equatable {
  case key(call: String, pid: String, index: Int, key: Data)
  case need(call: String, pid: String)

  /// - Parameter root: the sender's root, where it is not the DID its seat goes by.
  public func encoded(root: String? = nil) -> Data {
    var json = JSONObject()
    switch self {
    case .key(let call, let pid, let index, let key):
      json.put("t", "key")
      json.put("call", call)
      json.put("pid", pid)
      json.put("i", Int64(index))
      json.put("k", key.base64EncodedString())
    case .need(let call, let pid):
      json.put("t", "need")
      json.put("call", call)
      json.put("pid", pid)
    }
    if let root { json.put("root", root) }
    return Data((json.serialized() ?? "{}").utf8)
  }

  /// Whether `data` is a message object of the call `call` from the pseudonym `pid`, whatever it
  /// asks, and names `root` as its sender's root when one is required.
  public static func isMessage(_ data: Data, call: String, pid: String, root: String?) -> Bool {
    guard let text = String(data: data, encoding: .utf8),
      let json = try? JSONObject(parsing: text),
      json.optString("call").utf8.elementsEqual(call.utf8),
      json.optString("pid").utf8.elementsEqual(pid.utf8)
    else { return false }
    return root.map { json.optString("root").utf8.elementsEqual($0.utf8) } ?? true
  }

  /// The message in `data`, or nil for anything else, including a key that is not 32 bytes or an
  /// index outside `0..<255`.
  public static func decode(_ data: Data) -> GroupCallDataMessage? {
    guard let text = String(data: data, encoding: .utf8),
      let json = try? JSONObject(parsing: text),
      let call = json.optNonEmptyString("call"), let pid = json.optNonEmptyString("pid")
    else { return nil }
    switch json.optString("t") {
    case "key":
      let index = json.optLong("i", fallback: -1)
      guard (0..<255).contains(index),
        let key = decodeKey(json.optString("k"))
      else { return nil }
      return .key(call: call, pid: pid, index: Int(index), key: key)
    case "need": return .need(call: call, pid: pid)
    default: return nil
    }
  }

  /// The 32 key bytes of `k`: standard base64 as written, and the URL alphabet or no padding read.
  private static func decodeKey(_ text: String) -> Data? {
    var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
      of: "_", with: "/")
    while standard.count % 4 != 0 { standard += "=" }
    guard let key = Data(base64Encoded: standard), key.count == 32 else { return nil }
    return key
  }
}
