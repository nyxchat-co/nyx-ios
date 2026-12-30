/// Pure parsing of the frames the mediator writes to the socket: the port of nyx-android's
/// `data/websocket/MediatorEnvelope.kt`, kept apart from the socket so the wire contract can be
/// exercised without one.
///
/// The mediator can hand the client four shapes:
///  - `{"delivery_id": "<uuid>", "json": { ...JWE... }}`: a queued message on a mediator that
///    issues delivery ids.
///  - `{"json": { ...JWE... }}`: the same, on an older mediator.
///  - a bare JWE object: the mediator's own direct frames, its ACKs, NACKs and content replies.
///  - a bare plain-text string: an auth rejection, which is not DIDComm at all.
///
/// navia-server builds every queued delivery in `build_delivery_frame`. From 1.2.7 a delivery frame
/// has exactly the members `delivery_id`, `json` and, when the stored object has one, `jws`: a
/// forward's JSON attachment is stored as `{"json": <JWE>}`, which gives the first shape above, and
/// any other stored payload is wrapped whole as the `json` string. Up to 1.2.6 a stored JSON object
/// arrived as itself with `delivery_id` inserted as a top-level member. Its serde_json relays
/// numbers verbatim (`arbitrary_precision`), so a sender could have such a mediator queue an object
/// that org.json refuses to read at all, such as one with a `"x":1e999` member. For such a frame
/// `parse(_:)` reads the `delivery_id` straight from the text, so the delivery is still ACKed by
/// the id the mediator issued and still counts as a queued delivery.
///
/// `lane(_:)` tells the shapes apart as a frame arrives, before it is queued: a JSON object with
/// neither `delivery_id` nor `json` at its top level is a direct frame and goes to the control
/// stage, and everything else to the main lane.
///
/// The frames are read with the port of Android's org.json (`JSONObject`), so a frame gives the
/// same payload, delivery id and redelivery key on both platforms, byte for byte.
public enum MediatorEnvelope {
  private static let fieldDeliveryID = "delivery_id"
  private static let fieldJSON = "json"
  private static let fieldIDs = "ids"

  /// An inbound frame split into the mediator's delivery id (when it issued one), the DIDComm
  /// payload to unpack, and the key that recognises the same stored message across deliveries.
  public struct Inbound: Sendable, Equatable {
    /// The `delivery_id` the mediator issued, or nil when the frame carries none, or a blank one.
    /// A member that is not a string reads as org.json's `optString` writes it (`42`, `null`).
    public let deliveryID: String?

    /// What goes to Navia's unpack: the `json` member's text when the frame has one, otherwise the
    /// frame as it arrived.
    public let payload: String

    /// The same text for every delivery of one stored message. The mediator mints a fresh
    /// `delivery_id` for each delivery, reclaims included, so the frame as a whole changes every
    /// time and this key leaves that id out. It is the `json` member's text when the frame has
    /// one, the same value as `payload`; for a JSON object with no `json` member, that object with
    /// its `delivery_id` member removed, serialised compact; and for a frame that is not a JSON
    /// object, the frame itself; and for an object org.json cannot write back (navia-server's
    /// serde_json is built with `arbitrary_precision` and relays a number such as `1e+999` inside
    /// an array, which org.json reads but cannot print) or cannot read at all (the same number as
    /// an object member), the frame's text with the `delivery_id` member cut out, so the key still
    /// holds across deliveries. `UnpackAttempts` counts transient unpack failures per frame
    /// against it.
    public let redeliveryKey: String

    /// True when the frame is a JSON object org.json reads with a top-level `json` member, the
    /// wrapper of a queued delivery.
    public let hasJSONMember: Bool

    /// When the mediator accepted the message from its sender, the top-level `received_at` of a
    /// delivery frame (unix milliseconds), or nil when the frame has none, an older mediator sent
    /// none, or the value is not a JSON integer in a sane range (`InboundReceivedAt.parse(_:)`).
    /// A frame org.json cannot read has none, and neither has one with no `json` member: that
    /// frame is the payload itself, which the sender wrote, where the mediator's wrapper has the
    /// member always.
    public let receivedAt: Int64?

    public init(
      deliveryID: String?,
      payload: String,
      redeliveryKey: String,
      hasJSONMember: Bool = false,
      receivedAt: Int64? = nil
    ) {
      self.deliveryID = deliveryID
      self.payload = payload
      self.redeliveryKey = redeliveryKey
      self.hasJSONMember = hasJSONMember
      self.receivedAt = receivedAt
    }

    /// True when the frame has the shape of a queued delivery: a top-level `delivery_id`, or the
    /// `json` member an older mediator wraps a delivery in. A direct frame of the mediator's has
    /// neither.
    public var isQueuedShape: Bool { deliveryID != nil || hasJSONMember }
  }

  /// The inbound stage a frame goes to (`lane(_:)`). `docs/protocols/calls.md`, "On the device"
  /// adds a call lane for frames whose top-level `lane` is `"call"`; calls are out of scope on iOS.
  public enum Lane: Sendable {
    /// Queued deliveries, and every frame that is not one closed JSON object: decoded and handled
    /// in socket order.
    case main

    /// Direct frames of the mediator's, decoded apart from the queued deliveries so an answer
    /// never waits behind them.
    case control
  }

  /// What the mediator says of a call-lane delivery.
  public struct CallLane: Sendable, Equatable {
    /// `age_ms`, or the stand-in for a frame that names no integer age (a frame without one is not
    /// fresh).
    public let ageMs: Int64
    /// `ring_id`, the mediator's name for one ring, which its wake carries too: 16 lowercase hex
    /// digits, not all zero. Nil for anything else.
    public let ringID: String?
  }

  /// The call lane's members (`docs/protocols/calls.md`, "Mediator control plane") of a frame that
  /// is a JSON object with a top-level `lane` of `"call"` and a `delivery_id`, and nil for any other
  /// frame. Only the mediator sets these members, and only on the call lane: a forward that carries
  /// them in its payload arrives as a main-lane delivery without them.
  ///
  /// A call-lane frame is small (a relay body is at most 64 KiB), so a larger text, or one that
  /// does not hold `"lane"`, is not parsed.
  public static func callLane(_ frame: String, missingAgeMs: Int64) -> CallLane? {
    guard frame.utf8.count <= 96 * 1_024, frame.contains("\"lane\""),
      let wrapper = try? JSONObject(parsing: frame),
      case .string(let lane) = wrapper.opt("lane"), lane == "call",
      case .string = wrapper.opt(fieldDeliveryID)
    else { return nil }
    let age: Int64? = if case .integer(let age) = wrapper.opt("age_ms") { max(0, age) } else { nil }
    let ringID: String? =
      if case .string(let id) = wrapper.opt("ring_id"), isRingID(id) { id } else { nil }
    return CallLane(ageMs: age ?? missingAgeMs, ringID: ringID)
  }

  private static func isRingID(_ id: String) -> Bool {
    let digits = id.utf8
    return digits.count == 16
      && digits.allSatisfy {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
          || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
      }
      && digits.contains { $0 != UInt8(ascii: "0") }
  }

  /// The stage `frame` goes to: `.control` for a JSON object that closes and has no top-level key
  /// spelled exactly `delivery_id` or `json`, the shape of the mediator's direct frames (a bare
  /// JWE), and `.main` for everything else: a queued delivery, the plain-text auth rejection, and
  /// any text that is not one JSON object or never closes.
  ///
  /// It runs for every frame as it arrives, so it walks the text once, with the same tracking of
  /// strings, escapes and depth as `topLevelDeliveryID(_:)`, and returns at the first top-level
  /// `delivery_id` or `json` key, where a queued delivery usually starts. It parses nothing,
  /// copies nothing and never fails. A key is a string directly inside the top-level object
  /// followed by optional whitespace and `:`, so a string value spelled like one does not count. A
  /// key spelled with escapes does not match here; the control stage hands a frame whose parse
  /// finds a queued shape (`Inbound.isQueuedShape`) back to the main lane.
  ///
  /// It walks the UTF-8 bytes, where Android walks UTF-16 code units: every character it looks
  /// for is ASCII, and no byte of a multi-byte character is, so both walks find the same places.
  public static func lane(_ frame: String) -> Lane {
    var frame = frame
    return frame.withUTF8(lane(of:))
  }

  private static func lane(of text: UnsafeBufferPointer<UInt8>) -> Lane {
    var index = skipJSONWhitespace(text, from: 0)
    guard index < text.count, text[index] == UInt8(ascii: "{") else { return .main }

    var depth = 0
    while index < text.count {
      switch text[index] {
      case UInt8(ascii: "\""):
        guard let close = closingQuote(text, opening: index) else { return .main }
        if depth == 1 && isQueueKeyText(text, start: index + 1, end: close) {
          let colon = skipJSONWhitespace(text, from: close + 1)
          if colon < text.count && text[colon] == UInt8(ascii: ":") { return .main }
        }
        index = close + 1
        continue
      case UInt8(ascii: "{"), UInt8(ascii: "["):
        depth += 1
      case UInt8(ascii: "}"), UInt8(ascii: "]"):
        depth -= 1
        if depth == 0 { return .control }
      default:
        break
      }
      index += 1
    }
    return .main
  }

  /// True when the raw text from `start` to `end` (exclusive) is exactly `delivery_id` or `json`.
  private static func isQueueKeyText(_ text: UnsafeBufferPointer<UInt8>, start: Int, end: Int)
    -> Bool
  {
    let key = UnsafeBufferPointer(rebasing: text[start..<end])
    return key.elementsEqual(fieldDeliveryID.utf8) || key.elementsEqual(fieldJSON.utf8)
  }

  /// Splits an inbound frame into `Inbound`.
  ///
  /// `delivery_id` is a sibling of the existing `json` wrapper, so a frame may carry the wrapper
  /// with or without a delivery id and vice versa. Anything that is not a JSON object passes
  /// through untouched. A frame org.json cannot read goes to `unreadable(_:)`.
  public static func parse(_ frame: String) -> Inbound {
    guard var wrapper = try? JSONObject(parsing: frame) else {
      return unreadable(frame)
    }

    let optDeliveryID = wrapper.optString(fieldDeliveryID)
    let deliveryID = JavaText.isKotlinBlank(optDeliveryID) ? nil : optDeliveryID
    let hasJSONMember = wrapper.has(fieldJSON)

    // org.json reads values it cannot write back, such as a bare NaN in an array, and its
    // toString() then hands back null. Such a frame is passed on whole: the unpack fails on it and
    // settles it like any other frame that can never be opened.
    let payload: String =
      if let member = wrapper.optJSONObject(fieldJSON) {
        member.serialized() ?? frame
      } else if hasJSONMember {
        wrapper.optString(fieldJSON)
      } else {
        // A frame with no `json` member is itself the payload (e.g. a bare JWE object).
        frame
      }

    // The `json` member is the stored message itself and reads the same on every delivery. A frame
    // without one is the payload whole, so a `delivery_id` in it comes out of the key. A frame
    // org.json cannot write back is keyed on its text without the delivery id.
    let redeliveryKey: String
    if hasJSONMember {
      redeliveryKey = payload
    } else {
      wrapper.remove(fieldDeliveryID)
      redeliveryKey = wrapper.serialized() ?? withoutDeliveryIDText(frame, deliveryID: deliveryID)
    }

    return Inbound(
      deliveryID: deliveryID,
      payload: payload,
      redeliveryKey: redeliveryKey,
      hasJSONMember: hasJSONMember,
      receivedAt: hasJSONMember
        ? InboundReceivedAt.parse(wrapper.opt(InboundReceivedAt.fieldReceivedAt)) : nil
    )
  }

  /// A frame org.json cannot read at all. The frame is the payload whole, as it is for a readable
  /// object without a `json` member: Navia's JWE parser ignores members it does not know, the
  /// mediator's `delivery_id` and whatever stopped org.json alike, so a frame whose top level is
  /// itself a JWE unpacks when its JWE members are sound (one whose JWE sits under `json` fails to
  /// unpack and is settled by the recovered delivery id), and a cut-down copy would only risk
  /// handing Navia text that differs from what arrived. The delivery id comes from
  /// `topLevelDeliveryID(_:)`, and the redelivery key is the frame's text without it
  /// (`withoutDeliveryIDText(_:deliveryID:)`), as for an object org.json reads but cannot write
  /// back. When the text holds no such member, the frame keeps no delivery id and is its own key.
  private static func unreadable(_ frame: String) -> Inbound {
    let deliveryID = topLevelDeliveryID(frame)
    return Inbound(
      deliveryID: deliveryID,
      payload: frame,
      redeliveryKey: withoutDeliveryIDText(frame, deliveryID: deliveryID)
    )
  }

  /// The value of the top-level `delivery_id` string member of `frame`, read from the text itself,
  /// or nil when there is none. It serves a frame org.json refuses to read, such as an object with
  /// a `1e999` member, which navia-server's `arbitrary_precision` serde_json relays and
  /// `build_delivery_frame` still gives a `delivery_id`.
  ///
  /// The scan walks the text once, tracking whether it is inside a string (quotes and backslash
  /// escapes) and how deep it is in `{ }` and `[ ]`. It matches only a key directly inside the
  /// top-level object whose raw text is exactly `"delivery_id"`, followed by optional whitespace,
  /// `:`, optional whitespace and a JSON string, which it decodes. A member of a nested object or
  /// array, the same characters inside a string value, and an escaped spelling of the key do not
  /// match. `build_delivery_frame` re-serialises the object, so the mediator's member has that
  /// exact spelling at the top level, exactly once; a frame whose top level spells it more than
  /// once, or gives it a value other than a string, is not one the mediator built and keeps no
  /// delivery id. The scan stops where the top-level object closes.
  private static func topLevelDeliveryID(_ frame: String) -> String? {
    let text = Array(frame.utf8)
    return text.withUnsafeBufferPointer { text -> String? in
      var index = skipJSONWhitespace(text, from: 0)
      guard index < text.count, text[index] == UInt8(ascii: "{") else { return nil }

      var depth = 0
      var keysFound = 0
      var value: String?
      scan: while index < text.count {
        switch text[index] {
        case UInt8(ascii: "\""):
          guard let close = closingQuote(text, opening: index) else { return nil }
          let key = UnsafeBufferPointer(rebasing: text[(index + 1)..<close])
          if depth == 1 && key.elementsEqual(fieldDeliveryID.utf8) {
            let colon = skipJSONWhitespace(text, from: close + 1)
            if colon < text.count && text[colon] == UInt8(ascii: ":") {
              keysFound += 1
              let valueStart = skipJSONWhitespace(text, from: colon + 1)
              if valueStart < text.count && text[valueStart] == UInt8(ascii: "\"") {
                guard let valueEnd = closingQuote(text, opening: valueStart) else { return nil }
                value = decodeJSONString(text[valueStart...valueEnd])
                index = valueEnd + 1
                continue scan
              }
            }
          }
          index = close + 1
          continue scan
        case UInt8(ascii: "{"), UInt8(ascii: "["):
          depth += 1
        case UInt8(ascii: "}"), UInt8(ascii: "]"):
          depth -= 1
          if depth == 0 { break scan }
        default:
          break
        }
        index += 1
      }
      guard keysFound == 1, let value, !JavaText.isKotlinBlank(value) else { return nil }
      return value
    }
  }

  /// The index of the quote that closes the JSON string opening at `opening`, or nil when it never
  /// closes. A backslash skips the byte after it, as Android skips the `char` after it.
  private static func closingQuote(_ text: UnsafeBufferPointer<UInt8>, opening: Int) -> Int? {
    var index = opening + 1
    while index < text.count {
      switch text[index] {
      case UInt8(ascii: "\\"): index += 2
      case UInt8(ascii: "\""): return index
      default: index += 1
      }
    }
    return nil
  }

  private static func skipJSONWhitespace(_ text: UnsafeBufferPointer<UInt8>, from start: Int) -> Int
  {
    var index = start
    while index < text.count && isJSONWhitespace(text[index]) { index += 1 }
    return index
  }

  private static func isJSONWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
  }

  /// `literal`, a quoted JSON string, decoded by org.json's rules, or nil when its escapes are
  /// malformed.
  private static func decodeJSONString(_ literal: Slice<UnsafeBufferPointer<UInt8>>) -> String? {
    var tokener = JSONTokener(String(decoding: literal, as: UTF8.self))
    guard case .string(let value) = try? tokener.nextValue() else { return nil }
    return value
  }

  /// The frame's text with the mediator's `delivery_id` member cut out, for a frame org.json read
  /// but cannot write back (a number such as `1e+999` inside an array) or cannot read at all (the
  /// same number as an object member). The mediator mints the id itself, a UUID with nothing to
  /// escape, and inserts it as one member, so removing that member and the comma next to it leaves
  /// the same text for every delivery of the stored message. A frame with no delivery id is its
  /// own key.
  private static func withoutDeliveryIDText(_ frame: String, deliveryID: String?) -> String {
    guard let deliveryID else { return frame }
    let member = Array("\"\(fieldDeliveryID)\":\"\(deliveryID)\"".utf8)
    let text = Array(frame.utf8)
    guard let at = firstIndex(of: member, in: text) else { return frame }
    let end = at + member.count
    var cut: Range<Int>
    if end < text.count && text[end] == UInt8(ascii: ",") {
      cut = at..<(end + 1)
    } else if at > 0 && text[at - 1] == UInt8(ascii: ",") {
      cut = (at - 1)..<end
    } else {
      cut = at..<end
    }
    var kept = text
    kept.removeSubrange(cut)
    return String(decoding: kept, as: UTF8.self)
  }

  /// The index of the first occurrence of `needle` in `text`, compared byte for byte.
  private static func firstIndex(of needle: [UInt8], in text: [UInt8]) -> Int? {
    guard !needle.isEmpty, needle.count <= text.count else { return nil }
    var index = 0
    while index + needle.count <= text.count {
      if text[index] == needle[0] && text[index..<(index + needle.count)].elementsEqual(needle) {
        return index
      }
      index += 1
    }
    return nil
  }

  /// What goes into our ACK's `body.ids`.
  ///
  /// The mediator keys its delivery window on the `delivery_id` it issued, so that is the value it
  /// matches against. When it issued none (older mediator), the inner DIDComm message id is the
  /// only thing both sides share.
  public static func ackTarget(deliveryID: String?, innerMessageID: String) -> String {
    ackTarget(deliveryID: deliveryID) ?? innerMessageID
  }

  /// The `delivery_id` to ACK for a frame whose inner message is unknown, such as one that failed
  /// to unpack, or nil when the mediator issued none. The delivery id is then the only value the
  /// mediator can match, and there is no inner message id to fall back to.
  public static func ackTarget(deliveryID: String?) -> String? {
    guard let deliveryID, !JavaText.isKotlinBlank(deliveryID) else { return nil }
    return deliveryID
  }

  /// `body.ids` of an ACK body. The mediator declares it as a set of strings, so a missing or
  /// wrong-typed field means "this ACK acknowledges nothing". Each entry reads as org.json's
  /// `optString` writes it, and a blank one is dropped.
  public static func ackIDs(_ body: String) -> [String] {
    guard !JavaText.isKotlinBlank(body), let object = try? JSONObject(parsing: body),
      let ids = object.optJSONArray(fieldIDs)
    else { return [] }
    return (0..<ids.count).compactMap { index in
      let id = ids.optString(index)
      return JavaText.isKotlinBlank(id) ? nil : id
    }
  }
}
