/// The body of a `navia/1.0/message-delete` frame (`docs/protocols/whistles.md`, "Messages,
/// receipts and the ratchet"): `{"ids": ["<message id>", ...]}`. Its author asks the other side to
/// remove messages it sent. The targets are the messages stored under the proven sender and each
/// id, so only an author can delete, and the frame names no conversation.
///
/// A body carries 1 to `maxIds` ids, as the writer of Android's frame requires: `init(ids:)` is nil
/// for none or for more, and `chunks(of:)` splits a longer selection into bodies that fit. The
/// frame that carries a body leaves under a fresh id, never the id of a message it names, or the
/// inbound journal would take it for a duplicate of that message.
public struct MessageDeleteBody: Sendable, Equatable, CustomStringConvertible {
  /// The most ids one frame carries, and the most a receiver reads from one.
  public static let maxIds = 100

  private static let fieldIds = "ids"

  public private(set) var ids: [String]

  /// The body naming `ids`, in the order given; nil when `ids` is empty or holds more than
  /// `maxIds`, which no receiver reads whole.
  public init?(ids: [String]) {
    guard (1...Self.maxIds).contains(ids.count) else { return nil }
    self.ids = ids
  }

  /// `ids` as bodies of at most `maxIds` each, in order, for a selection that is longer than one
  /// frame carries; none for an empty selection.
  public static func chunks(of ids: [String]) -> [MessageDeleteBody] {
    stride(from: 0, to: ids.count, by: maxIds).compactMap { start in
      MessageDeleteBody(ids: Array(ids[start..<min(start + maxIds, ids.count)]))
    }
  }

  /// The ids only as a count: they name messages.
  public var description: String { "MessageDeleteBody(ids=\(ids.count))" }

  /// `{"ids": [...]}`, in the order given.
  public func encoded() -> JSONObject {
    JSONObject([Self.fieldIds: .array(JSONArray(ids))])
  }

  /// The DIDComm document of a `message-delete` frame carrying this body from `from` to `to`,
  /// under a fresh id, so the inbound journal never takes it for a duplicate of the message it
  /// names. The pack stamps its times, as for every control frame, so the frame is built again at
  /// each send and never kept.
  public func frameOf(from: String, to: String, id: String = WireLimits.newID()) -> String {
    var json = JSONObject()
    json.put("id", id)
    json.put("type", DIDCommType.messageDelete.rawValue)
    json.put("from", from)
    json.put("to", JSONArray([to]))
    json.put("body", encoded())
    return json.serialized() ?? ""
  }

  /// The ids `body` names, or nil when the frame is to be dropped: `ids` is not an array, or none
  /// of its entries is a string that breaks no message id rule (`MessageIdRule`). An entry that is
  /// not such a string is skipped; the rest are capped at `maxIds`, in order, and then
  /// de-duplicated, the order a `delivered` receipt reads its ids in.
  public static func decode(_ body: JSONValue?) -> MessageDeleteBody? {
    guard let entries = body?.objectValue?.opt(fieldIds)?.arrayValue else { return nil }
    var valid: [String] = []
    for entry in entries {
      guard valid.count < maxIds else { break }
      if let id = entry?.stringValue, MessageIdRule.isValid(id) { valid.append(id) }
    }
    var seen = Set<[UInt8]>()
    let ids = valid.filter { seen.insert(Array($0.utf8)).inserted }
    return MessageDeleteBody(ids: ids)
  }
}
