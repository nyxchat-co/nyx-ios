import NyxProtocol

/// The JSON object an invite QR code carries, read as nyx-android's QR screens read it with
/// `org.json`: `JSONObject(text)`, then `optString` or `getString`. The object is the one
/// `InviteRepository.generateInviteLink` writes: `{"did": "…", "nonce": "…", "name": "…",
/// "rk": {"ik", "otk", "caps", "kh"}}`.
///
/// The feature modules see no JSON layer of their own, so they read the payload through this.
public struct InviteQrPayload: Sendable {
  private let object: JSONObject
  private let text: String

  /// `JSONObject(text)`: the object `text` starts with.
  ///
  /// - Throws: the error org.json's reader fails with, whose description is its message, when
  ///   `text` does not start with an object.
  public init(parsing text: String) throws {
    object = try JSONObject(parsing: text)
    self.text = text
  }

  /// `optString(name, fallback)`: the value of `name` as text, or `fallback` when there is none.
  public func optString(_ name: String, fallback: String = "") -> String {
    object.optString(name, fallback: fallback)
  }

  /// The `rk` of the code: the inviter's keys but for the ML-KEM key, which comes from the mediator
  /// and is checked against the `kh` in the code.
  ///
  /// - Throws: `InviteQrPayloadError.badBundle` when there is none, or it is not `{ik, otk, caps,
  ///   kh}` as `InviteKeys.decode(code:)` reads them.
  public func getKeys() throws -> InviteKeys {
    guard let keys = InviteKeys.decode(code: text) else { throw InviteQrPayloadError.badBundle }
    return keys
  }

  /// `getString(name)`: the value of `name` as text.
  ///
  /// - Throws: org.json's error, `No value for <name>` when there is no such member.
  public func getString(_ name: String) throws -> String {
    try object.getString(name)
  }
}

/// Why a code's `rk` was refused. It names no key.
public enum InviteQrPayloadError: Error, Sendable, Hashable {
  /// The code has no `rk`, or one that is not `{ik, otk, caps, kh}`.
  case badBundle
}
