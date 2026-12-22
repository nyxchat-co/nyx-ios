import Foundation
import NyxFoundation

/// The bodies of `slot-put`, `slot-take`, `slot-get` and `slot-drop` and the strict reading of the `slot`
/// answer (`docs/protocols/word-codes.md`, navia-server's `tests/fixtures/slot/`): nyx-android's
/// `SlotCodec`. A slot id and a claim are 16 bytes in 22 base64url characters; a blob is exactly
/// 4134 characters. Nothing here reaches a log line.
public enum SlotExchange {
  public static let typePut = "https://didcomm.org/navia/1.0/slot-put"
  public static let typeTake = "https://didcomm.org/navia/1.0/slot-take"
  public static let typeGet = "https://didcomm.org/navia/1.0/slot-get"
  public static let typeDrop = "https://didcomm.org/navia/1.0/slot-drop"
  public static let typeSlot = "https://didcomm.org/navia/1.0/slot"

  private static let blobChars = 4134
  private static let fieldId = "id"
  private static let fieldBlob = "blob"

  /// The members of a `slot-put`. An `open` slot is read by any caller, any number of times, and
  /// never taken; the member is left out for a one-time slot.
  public static func putMembers(id: String, blob: String, ttlSeconds: Int64, open: Bool = false)
    -> JSONObject?
  {
    guard isId(id), blob.count == blobChars else { return nil }
    var members = JSONObject([
      fieldId: .string(id), fieldBlob: .string(blob), "ttl_s": .integer(ttlSeconds),
    ])
    if open { members.put("open", true) }
    return members
  }

  public static func getMembers(id: String) -> JSONObject? {
    isId(id) ? JSONObject([fieldId: .string(id)]) : nil
  }

  public static func takeMembers(id: String, claim: Data) -> JSONObject? {
    guard isId(id), claim.count == 16 else { return nil }
    return JSONObject([fieldId: .string(id), "claim": .string(Base64Url.encode(claim))])
  }

  public static func dropMembers(id: String) -> JSONObject? {
    isId(id) ? JSONObject([fieldId: .string(id)]) : nil
  }

  /// Whether `body` is the `slot` answer for `id`.
  public static func isReply(_ body: String, for id: String) -> Bool {
    guard let object = try? JSONObject(parsing: body) else { return false }
    return JavaText.equals(object.optString(fieldId), id)
  }

  /// The blob `body` hands over for `id`, or nil when the answer is not what a take must get.
  public static func blob(of body: String, for id: String) -> String? {
    guard let object = try? JSONObject(parsing: body),
      JavaText.equals(object.optString(fieldId), id)
    else { return nil }
    let blob = object.optString(fieldBlob)
    return blob.count == blobChars ? blob : nil
  }

  private static func isId(_ id: String) -> Bool {
    Base64Url.decode(id)?.count == 16
  }
}
