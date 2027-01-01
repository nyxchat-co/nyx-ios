import Foundation
import NyxFoundation

/// The shapes of the ratchet layer on the wire (navia's `docs/protocol.md`).
///
/// A peer message leaves as an ordinary DIDComm message of type `typeMsg`, `{v: 1, ct: <base64 of
/// the Olm envelope>}`, inside the authcrypt and forward layers Navia packs. The first pre-key
/// message of a linked device also carries its signed device list, `devices` (7.6). The Olm
/// plaintext is the inner message, `{id, type, body, created_time}`, with `dl` when the sender
/// used a device list of the recipient's root: the id is the message id and stays the
/// receiver's dedupe key, the outer id is random per frame. The inner message names no sender or
/// recipient: both come from the outer envelope's proven authcrypt sender and recipient.
///
/// Only the `bareTypes` are taken in without the ratchet, and only the `bareSendTypes` go out
/// without it.
public enum RatchetWire {
  public static let typeMsg = "https://didcomm.org/navia-ratchet/1.0/msg"
  public static let typeInit = "https://didcomm.org/navia-ratchet/1.0/init"

  /// The inner message with no content that the acceptor of an `init` sends when it has nothing
  /// else to say: the first frame in the new session, a pre-key message, which is what gives the
  /// sender of the `init` its session. A handler ignores it; it is journaled and settled like any
  /// frame.
  public static let typeHello = "https://didcomm.org/navia-ratchet/1.0/hello"

  /// The trust-ping of the update-release probe, the one type the self probe packs bare
  /// (`NaviaManager.packSelfProbeIfOpen`).
  public static let typeSelfProbe = "https://didcomm.org/trust-ping/2.0/ping"

  /// The version of the outer body, `{v, ct}`.
  public static let version: Int64 = 1

  /// The types a peer frame may carry without the ratchet, in either direction: the `init` that
  /// sets a session up, and the whistle handshake with the organisation's opener DID, which holds
  /// no ratchet. A whistle `close` is bare only from an opener DID; the whistle handler checks
  /// that, the transport cannot. The organisation's `thread-rebind`
  /// (`docs/protocols/whistles.md`, "Handshake messages") is not among them: it exists only as an
  /// inner message of the thread's ratchet session. Mediator control frames are not peer frames and
  /// never reach this check.
  public static let bareTypes: Set<String> = [
    typeInit, DIDCommType.whistleOpen.rawValue, DIDCommType.whistleAccept.rawValue,
    DIDCommType.whistleBusy.rawValue, DIDCommType.whistleClose.rawValue,
  ]

  /// The types this device sends without the ratchet: `bareTypes` less the organisation's own, and
  /// the source's `erase` to the opener DID, which no session covers
  /// (`docs/protocols/whistles.md`).
  public static let bareSendTypes: Set<String> = [
    typeInit, DIDCommType.whistleOpen.rawValue, DIDCommType.whistleErase.rawValue,
  ]

  /// The field that carries the time a message was written (epoch ms): in the envelope handed to
  /// Navia's pack, and in the inner message. A resend of history and a replay of the outbox set it;
  /// a first send is stamped by the receiver with the mediator's time.
  public static let fieldSentAt = InboundReceivedAt.fieldSentAt

  /// The inner member that names the device list the sender used.
  public static let fieldDl = "dl"

  /// The inner member of `Inner.adm`.
  public static let fieldAdm = "adm"

  /// The inner message of a peer frame. Its description names the type only.
  public struct Inner: Sendable, Equatable, CustomStringConvertible {
    public let id: String
    public let type: String
    public let body: String
    public let createdTime: Int64?
    public let sentAt: Int64?
    /// The tag of the recipient root's device list the sender used (base64url of 8 bytes), or nil.
    public let dl: String?
    /// The sender, writing from a group DID, records the recipient as that group's admin.
    public let adm: Bool

    public init(
      id: String, type: String, body: String, createdTime: Int64?, sentAt: Int64? = nil,
      dl: String? = nil, adm: Bool = false
    ) {
      self.id = id
      self.type = type
      self.body = body
      self.createdTime = createdTime
      self.sentAt = sentAt
      self.dl = dl
      self.adm = adm
    }

    public var description: String { "Inner(type=\(type))" }
  }

  /// The outer body `{v, ct}` carrying `ct`, and `devices` (the signed list, base64url) when the
  /// first pre-key message of a linked device brings its own.
  public static func outerBody(_ ct: Data, devices: Data? = nil) -> String {
    var body = JSONObject()
    body.put("v", version)
    body.put("ct", JavaBase64.encode(ct))
    if let devices { body.put(fieldDevices, Base64Url.encode(devices)) }
    return body.serialized() ?? "{}"
  }

  /// The member of the outer body that carries a device list.
  public static let fieldDevices = "devices"

  /// The signed device list an outer body carries in band, or nil when it carries none or one that
  /// is not unpadded base64url.
  public static func devices(ofOuterBody outerBody: String) -> Data? {
    guard let json = try? JSONObject(parsing: outerBody),
      let text = json.optNonEmptyString(fieldDevices)
    else { return nil }
    return Base64Url.decode(text)
  }

  /// The signed device list an `init` body carries in `devices` (navia's `docs/protocol.md`, 4.10),
  /// or nil when it carries none or one that is not unpadded base64url.
  public static func devices(ofInitBody body: JSONObject) -> Data? {
    guard let text = body.optNonEmptyString(fieldDevices) else { return nil }
    return Base64Url.decode(text)
  }

  /// The ciphertext of an outer body, or nil when it is not `{v: 1, ct: <base64>}`.
  public static func ct(ofOuterBody outerBody: String) -> Data? {
    guard let json = try? JSONObject(parsing: outerBody),
      json.optLong("v", fallback: -1) == version,
      let text = json.optNonEmptyString("ct"), let bytes = JavaBase64.decode(text)
    else { return nil }
    return Data(bytes)
  }

  /// The Olm plaintext for the inner message `id`, `type`, `body`, with the time it was written,
  /// `sentAt`, when it is a resend or a replay, the `dl` tag of the recipient's device list, and
  /// `adm` (`Inner.adm`).
  public static func innerBytes(
    id: String, type: String, body: String, createdTime: Int64, sentAt: Int64? = nil,
    dl: String? = nil, adm: Bool = false
  ) -> Data {
    var json = JSONObject()
    json.put("id", id)
    json.put("type", type)
    json.put("body", body)
    json.put("created_time", createdTime)
    if let sentAt { json.put(fieldSentAt, sentAt) }
    if let dl { json.put(fieldDl, dl) }
    if adm { json.put(fieldAdm, true) }
    return Data((json.serialized() ?? "{}").utf8)
  }

  /// The inner message in `plaintext`, or nil when it is not one: not a JSON object, an id outside
  /// `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle", a missing type or
  /// a body that is not text. A `from` or `to` the inner message carries is ignored, never trusted.
  public static func parseInner(_ plaintext: Data) -> Inner? {
    guard let text = String(data: plaintext, encoding: .utf8),
      let json = try? JSONObject(parsing: text)
    else { return nil }
    let id = json.optString("id")
    let type = json.optString("type")
    guard MessageIdRule.isValid(id), !type.isEmpty, case .string(let body) = json.opt("body")
    else { return nil }
    return Inner(
      id: id, type: type, body: body,
      createdTime: json.has("created_time") ? json.optLong("created_time") : nil,
      sentAt: sentAtOf(json), dl: dlOf(json), adm: admOf(json))
  }

  /// Only a JSON `true` counts.
  private static func admOf(_ json: JSONObject) -> Bool {
    if case .bool(true) = json.opt(fieldAdm) { true } else { false }
  }

  /// The tag an inner message names, only when it is unpadded base64url of 8 bytes: any other `dl`
  /// is ignored as the protocol says.
  private static func dlOf(_ json: JSONObject) -> String? {
    guard case .string(let tag) = json.opt(fieldDl), Base64Url.decode(tag, length: 8) != nil else {
      return nil
    }
    return tag
  }

  /// The time the inner message names, only when it is a JSON integer.
  private static func sentAtOf(_ json: JSONObject) -> Int64? {
    guard case .integer(let millis) = json.opt(fieldSentAt) else { return nil }
    return millis
  }
}
