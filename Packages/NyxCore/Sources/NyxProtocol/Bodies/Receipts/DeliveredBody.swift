/// The body of a `navia/1.0/delivered` receipt (`docs/protocols/whistles.md`, "Messages, receipts
/// and the ratchet"): the ids of the messages the sender of the receipt persisted. nyx-android
/// builds it in `MessageRepositoryImpl.deliveredEnvelope` and reads it in
/// `IncomingDeliveredReceiptHandler.readIds`.
public struct DeliveredBody: Sendable, Equatable {
  /// The most ids one receipt is applied for; the rest of a longer receipt is ignored.
  public static let maxIds = 256

  public var ids: [String]

  public init(ids: [String]) {
    self.ids = ids
  }

  /// `{"ids": [...]}`, in the order given.
  public func encoded() -> JSONObject {
    JSONObject(["ids": .array(JSONArray(ids))])
  }

  /// The ids the receipt in `body` is applied for: none when `body` is not an object or its `ids`
  /// is not an array.
  ///
  /// Each entry reads as `optString` reads it (`AndroidText.optString`, so `7` is the id `7` and
  /// `null` the id `null`), and only those that pass the protocol id rule count. Of those, the
  /// first `maxIds` are kept, each once, in order.
  public static func decode(_ body: JSONValue?) -> DeliveredBody {
    guard let entries = body?.objectValue?["ids"]?.arrayValue else { return DeliveredBody(ids: []) }
    var kept = 0
    var seen = Set<String>()
    var ids: [String] = []
    for entry in entries where kept < maxIds {
      guard let id = AndroidText.optString(entry), MessageIdRule.isValid(id) else { continue }
      kept += 1
      if seen.insert(id).inserted { ids.append(id) }
    }
    return DeliveredBody(ids: ids)
  }
}
