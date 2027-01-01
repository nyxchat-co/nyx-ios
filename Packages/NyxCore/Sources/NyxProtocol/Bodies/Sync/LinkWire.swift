import Foundation
import NyxFoundation

/// The body of a `link` frame, the first frame the main device sends a device that showed a link
/// code (navia's `docs/protocol.md`, 7.6): `{"nonce", "name"}`. `name` is the main device's name.
public struct LinkBody: Sendable, Equatable, CustomStringConvertible {
  /// The longest device name a frame carries, in characters.
  public static let maxName = 64

  public let nonce: String
  public let name: String

  public init(nonce: String, name: String) {
    self.nonce = nonce
    self.name = String(name.prefix(Self.maxName))
  }

  public func encoded() -> JSONObject {
    var body = JSONObject()
    body.put("nonce", nonce)
    body.put("name", name)
    return body
  }

  public static func decode(_ body: JSONValue?) -> LinkBody? {
    guard let object = body?.objectValue, let nonce = object.optNonEmptyString("nonce") else {
      return nil
    }
    return LinkBody(nonce: nonce, name: object.optString("name"))
  }

  public static func frameOf(
    _ body: LinkBody, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.link, body: body.encoded(), from: from, to: to, id: id)
  }

  public var description: String { "LinkBody([REDACTED])" }
}

/// The body of a `link-accept` frame, the new device's answer:
/// `{"nonce", "name", "platform", "closings"}`. `closings` says it gives the closings of its DIDs,
/// which an app before 1.0.3 does not say.
public struct LinkAcceptBody: Sendable, Equatable, CustomStringConvertible {
  public let nonce: String
  public let name: String
  public let platform: String
  public let closings: Bool

  public init(nonce: String, name: String, platform: String, closings: Bool = false) {
    self.nonce = nonce
    self.name = String(name.prefix(LinkBody.maxName))
    self.platform = String(platform.prefix(LinkBody.maxName))
    self.closings = closings
  }

  public func encoded() -> JSONObject {
    var body = JSONObject()
    body.put("nonce", nonce)
    body.put("name", name)
    body.put("platform", platform)
    if closings { body.put("closings", true) }
    return body
  }

  public static func decode(_ body: JSONValue?) -> LinkAcceptBody? {
    guard let object = body?.objectValue, let nonce = object.optNonEmptyString("nonce"),
      let platform = object.optNonEmptyString("platform")
    else { return nil }
    return LinkAcceptBody(
      nonce: nonce, name: object.optString("name"), platform: platform,
      closings: object.opt("closings") == .bool(true))
  }

  public static func frameOf(
    _ body: LinkAcceptBody, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.linkAccept, body: body.encoded(), from: from, to: to, id: id)
  }

  public var description: String { "LinkAcceptBody([REDACTED])" }
}

/// The body of a `link-refused` frame, the main device's answer to a link code it will not link:
/// `{"nonce", "reason"}`. `reason` is the name of the refusal and the frame says nothing else.
public struct LinkRefusedBody: Sendable, Equatable, CustomStringConvertible {
  public let nonce: String
  public let reason: String

  public init(nonce: String, reason: String) {
    self.nonce = nonce
    self.reason = reason
  }

  public func encoded() -> JSONObject {
    var body = JSONObject()
    body.put("nonce", nonce)
    body.put("reason", reason)
    return body
  }

  public static func decode(_ body: JSONValue?) -> LinkRefusedBody? {
    guard let object = body?.objectValue, let nonce = object.optNonEmptyString("nonce"),
      let reason = object.optNonEmptyString("reason")
    else { return nil }
    return LinkRefusedBody(nonce: nonce, reason: reason)
  }

  public static func frameOf(
    _ body: LinkRefusedBody, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.linkRefused, body: body.encoded(), from: from, to: to, id: id)
  }

  public var description: String { "LinkRefusedBody(reason=\(reason))" }
}

/// The version of a signed device list (navia's `docs/protocol.md`, 7.6, "Versions"). A root starts
/// at a random version in [1, 2^24] and steps by a random amount in [1, 2^16], drawn per root, so
/// two contacts cannot match version numbers.
public enum ListVersions {
  private static let firstMax: UInt64 = 1 << 24
  private static let stepMax: UInt64 = 1 << 16
  private static let limit = UInt64(UInt32.max)

  /// The version after `last` (nil for a root that has none yet), or nil when the next one would
  /// not fit in 32 bits.
  public static func next(
    after last: Int64?, random: (ClosedRange<UInt64>) -> UInt64 = { UInt64.random(in: $0) }
  ) -> UInt32? {
    guard let last else { return UInt32(random(1...firstMax)) }
    let next = UInt64(max(last, 0)) + random(1...stepMax)
    return next <= limit ? UInt32(next) : nil
  }

  /// The version a blob names, read from its fixed header: `NYXD`, the format byte, `u32 version`.
  public static func of(_ blob: Data) -> UInt32? {
    let bytes = [UInt8](blob)
    guard bytes.count >= 9 else { return nil }
    return bytes[5...8].reduce(0) { $0 << 8 | UInt32($1) }
  }
}
