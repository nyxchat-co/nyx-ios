/// The body of a `navia/1.0/pin` frame (`docs/protocols/whistles.md`, "Messages, receipts and the
/// ratchet"): `{"id": <target wire id>, "from": <target wire sender DID>, "pin": true|false,
/// "until": <epoch ms, 0 = forever; present only when pin is true>, "at": <ms>}`. `id` and `from`
/// name the target the way a `reply_to` does. nyx-android's `PinFrame` and `PinCodec`.
///
/// The description says whether it is an unpin and nothing else: the ids and DIDs name the message
/// and the people in the chat.
public struct PinBody: Sendable, Equatable, CustomStringConvertible {
  private static let fieldID = "id"
  private static let fieldFrom = "from"
  private static let fieldPin = "pin"
  private static let fieldUntil = "until"
  private static let fieldAt = "at"

  /// The wire id of the message pinned.
  public var targetId: String
  /// The DID the target message was sent under.
  public var targetSender: String
  /// When the pin ends, in epoch milliseconds, 0 for never; nil for an unpin. A time in the past
  /// is no pin either.
  public var until: Int64?
  /// The sender's counter: the newest frame about one message wins.
  public var at: Int64

  public init(targetId: String, targetSender: String, until: Int64?, at: Int64) {
    self.targetId = targetId
    self.targetSender = targetSender
    self.until = until
    self.at = at
  }

  public var description: String { "PinBody(unpin=\(until == nil))" }

  /// `{"id", "from", "pin", "until"?, "at"}`, in that order. An unpin leaves `until` out.
  public func encoded() -> JSONObject {
    var json = JSONObject()
    json.put(Self.fieldID, targetId)
    json.put(Self.fieldFrom, targetSender)
    json.put(Self.fieldPin, until != nil)
    if let until { json.put(Self.fieldUntil, until) }
    json.put(Self.fieldAt, at)
    return json
  }

  /// The DIDComm document of a `pin` frame from `from` to `to`, under a fresh id.
  public func frame(from: String, to: String, id: String = WireLimits.newID()) -> String {
    ControlEnvelope.frame(.pin, body: encoded(), from: from, to: to, id: id)
  }

  /// The pin `body` holds, or nil when the frame is to be dropped: the id breaks the message id
  /// rule, `from` is blank or over `ReplyToCodec.maxDIDBytes`, `at` is not a positive JSON
  /// integer, `pin` is not a boolean, or `pin` is true and `until` is not a non-negative integer. Members of
  /// any other name are ignored.
  public static func decode(_ body: JSONValue?) -> PinBody? {
    guard let body = body?.objectValue,
      let id = body.opt(fieldID)?.stringValue, MessageIdRule.isValid(id),
      let from = body.opt(fieldFrom)?.stringValue, !JavaText.isKotlinBlank(from),
      from.utf8.count <= ReplyToCodec.maxDIDBytes,
      let at = body.opt(fieldAt)?.integerValue, at > 0,
      case .bool(let pin)? = body.opt(fieldPin)
    else { return nil }
    guard pin else { return PinBody(targetId: id, targetSender: from, until: nil, at: at) }
    guard let until = body.opt(fieldUntil)?.integerValue, until >= 0 else { return nil }
    return PinBody(targetId: id, targetSender: from, until: until, at: at)
  }
}
