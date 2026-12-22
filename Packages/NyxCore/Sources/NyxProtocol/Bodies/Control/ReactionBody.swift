/// The body of a `navia/1.0/reaction` frame (`docs/protocols/whistles.md`, "Messages, receipts and
/// the ratchet"): `{"id": <target wire id>, "from": <target wire sender DID>, "emoji": "👍", "at":
/// <ms>}`. `id` and `from` name the target the way a `reply_to` does. An absent, null or empty
/// `emoji` removes the reaction. nyx-android's `ReactionFrame` and `ReactionCodec`.
///
/// The description says whether it is a removal and nothing else: the ids and DIDs name the
/// message and the people in the chat.
public struct ReactionBody: Sendable, Equatable, CustomStringConvertible {
  private static let fieldID = "id"
  private static let fieldFrom = "from"
  private static let fieldEmoji = "emoji"
  private static let fieldAt = "at"

  /// The wire id of the message reacted to.
  public var targetId: String
  /// The DID the target message was sent under.
  public var targetSender: String
  /// The reaction, nil for a removal.
  public var emoji: String?
  /// The sender's counter: it orders a reactor's reactions to one message.
  public var at: Int64

  public init(targetId: String, targetSender: String, emoji: String?, at: Int64) {
    self.targetId = targetId
    self.targetSender = targetSender
    self.emoji = emoji
    self.at = at
  }

  public var description: String { "ReactionBody(removal=\(emoji == nil))" }

  /// `{"id", "from", "emoji"?, "at"}`, in that order. A removal leaves `emoji` out.
  public func encoded() -> JSONObject {
    var json = JSONObject()
    json.put(Self.fieldID, targetId)
    json.put(Self.fieldFrom, targetSender)
    if let emoji { json.put(Self.fieldEmoji, emoji) }
    json.put(Self.fieldAt, at)
    return json
  }

  /// The DIDComm document of a `reaction` frame from `from` to `to`, under a fresh id.
  public func frame(from: String, to: String, id: String = WireLimits.newID()) -> String {
    ControlEnvelope.frame(.reaction, body: encoded(), from: from, to: to, id: id)
  }

  /// The reaction `body` holds, or nil when the frame is to be dropped: the id breaks the message
  /// id rule, `from` is blank or over `ReplyToCodec.maxDIDBytes`, `at` is not a positive JSON
  /// integer, or `emoji` is present and is not a string that `EmojiRules.isValid` takes.
  public static func decode(_ body: JSONValue?) -> ReactionBody? {
    guard let body = body?.objectValue,
      let id = body.opt(fieldID)?.stringValue, MessageIdRule.isValid(id),
      let from = body.opt(fieldFrom)?.stringValue, !JavaText.isKotlinBlank(from),
      from.utf8.count <= ReplyToCodec.maxDIDBytes,
      let at = body.opt(fieldAt)?.integerValue, at > 0
    else { return nil }
    let emoji: String?
    switch body.opt(fieldEmoji) {
    case nil, .null:
      emoji = nil
    case .string(let text):
      if text.isEmpty {
        emoji = nil
      } else if EmojiRules.isValid(text) {
        emoji = text
      } else {
        return nil
      }
    default:
      return nil
    }
    return ReactionBody(targetId: id, targetSender: from, emoji: emoji, at: at)
  }
}

/// What a reaction's `emoji` may be: at most `maxCodePoints` code points and `maxBytes` bytes of
/// UTF-8, every code point inside a fixed table, so a peer cannot put arbitrary text, a link or a
/// wall of characters under someone's message. The table is the same on every platform, pinned by
/// the shared fixture.
///
/// Allowed: U+200D (zero width joiner), U+FE0F (variation selector 16), U+20E3 (combining keycap),
/// U+2000 to U+2BFF, U+3030, U+303D, U+3297, U+3299, U+1F000 to U+1FAFF and the tag characters
/// U+E0020 to U+E007F. The digits, `#` and `*` only as the base of a keycap: followed by U+20E3,
/// with U+FE0F between the two when the sender wrote one.
public enum EmojiRules {
  public static let maxCodePoints = 12
  public static let maxBytes = 48

  private static let zeroWidthJoiner: UInt32 = 0x200D
  private static let variationSelector16: UInt32 = 0xFE0F
  private static let keycap: UInt32 = 0x20E3

  /// Whether `emoji` is a valid, non-empty reaction; the empty string is a removal and is not one.
  public static func isValid(_ emoji: String) -> Bool {
    if emoji.isEmpty || emoji.utf8.count > maxBytes { return false }
    let points = emoji.unicodeScalars.map(\.value)
    if points.count > maxCodePoints { return false }
    for (index, point) in points.enumerated() {
      if point == 0x23 || point == 0x2A || (0x30...0x39).contains(point) {
        if !startsKeycap(points, index) { return false }
      } else if !isInTable(point) {
        return false
      }
    }
    return true
  }

  private static func startsKeycap(_ points: [UInt32], _ index: Int) -> Bool {
    guard index + 1 < points.count else { return false }
    let next = points[index + 1]
    if next == keycap { return true }
    return next == variationSelector16 && index + 2 < points.count && points[index + 2] == keycap
  }

  private static func isInTable(_ point: UInt32) -> Bool {
    point == zeroWidthJoiner || point == variationSelector16 || point == keycap
      || (0x2000...0x2BFF).contains(point) || point == 0x3030 || point == 0x303D
      || point == 0x3297 || point == 0x3299 || (0x1F000...0x1FAFF).contains(point)
      || (0xE0020...0xE007F).contains(point)
  }
}
