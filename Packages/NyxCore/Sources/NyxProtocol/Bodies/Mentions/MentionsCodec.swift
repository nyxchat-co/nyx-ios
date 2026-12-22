/// One `@Name` a group message names: `text` holds it at UTF-16 offsets `start` and `len`, and
/// `did` is the group DID of the member it points at.
public struct Mention: Sendable, Hashable, CustomStringConvertible {
  public var start: Int
  public var len: Int
  public var did: String

  public init(start: Int, len: Int, did: String) {
    self.start = start
    self.len = len
    self.did = did
  }

  /// The range only: the DID is who the sender wrote to, and no log line or failure text names it.
  public var description: String { "Mention(start=\(start), len=\(len))" }
}

/// The `mentions` array of a group message and of an edit: `[{"start", "len", "did"}]`, offsets in
/// UTF-16 code units of the wire `text`, formatting markers included.
///
/// The rules are structural only. Whether a DID is a member is not a wire rule: the reader checks
/// it when it draws the text, so a roster that lags costs one entry its style and never the array.
public enum MentionsCodec {
  public static let fieldMentions = "mentions"

  public static let maxCount = 20

  /// An `@` and the longest display name, 64 code points of two units each at most.
  public static let minLen = 2
  public static let maxLen = 129

  private static let fieldStart = "start"
  private static let fieldLen = "len"
  private static let fieldDid = "did"
  private static let at: UInt16 = 0x40

  /// The array as its JSON value.
  public static func toJSON(_ mentions: [Mention]) -> JSONArray {
    var array = JSONArray()
    for mention in mentions {
      var entry = JSONObject()
      entry.put(fieldStart, Int64(mention.start))
      entry.put(fieldLen, Int64(mention.len))
      entry.put(fieldDid, WireLimits.withoutNul(mention.did))
      array.put(.object(entry))
    }
    return array
  }

  /// The array as the JSON text the database keeps, nil for none.
  public static func encode(_ mentions: [Mention]) -> String? {
    mentions.isEmpty ? nil : toJSON(mentions).serialized()
  }

  /// `mentions` as far as they hold for `text`: all of them, or none.
  public static func validated(_ mentions: [Mention], text: String) -> [Mention] {
    decode(.array(toJSON(mentions)), text: text)
  }

  /// The mentions the stored text `json` holds, checked against `text` again, or none.
  public static func decode(stored json: String?, text: String) -> [Mention] {
    guard let json, let array = try? JSONArray(parsing: json) else { return [] }
    return decode(.array(array), text: text)
  }

  /// The mentions `value` holds for `text`, or none when anything about the array breaks a rule:
  /// not an array, more than `maxCount` entries, an entry that is not an object with integer
  /// `start` and `len` and a string `did`, a range outside `text` or not on an `@`, one that ends
  /// inside a surrogate pair, entries that are not ascending and apart, or a DID that does not
  /// start with `did:`, is over `ReplyToCodec.maxDIDBytes` or holds U+0000.
  public static func decode(_ value: JSONValue?, text: String) -> [Mention] {
    guard let array = value?.arrayValue, array.count <= maxCount else { return [] }
    let units = Array(text.utf16)
    var mentions: [Mention] = []
    var previousEnd: Int64 = 0
    for index in 0..<array.count {
      guard let entry = array.optJSONObject(index),
        let start = entry.opt(fieldStart)?.integerValue,
        let len = entry.opt(fieldLen)?.integerValue,
        let did = entry.opt(fieldDid)?.stringValue,
        start >= previousEnd, start < Int64(units.count),
        (Int64(minLen)...Int64(maxLen)).contains(len), len <= Int64(units.count) - start,
        units[Int(start)] == at, !splitsPair(units, end: Int(start + len)), isDID(did)
      else { return [] }
      mentions.append(Mention(start: Int(start), len: Int(len), did: did))
      previousEnd = start + len
    }
    return mentions
  }

  private static func splitsPair(_ units: [UInt16], end: Int) -> Bool {
    guard end < units.count else { return false }
    return (0xD800...0xDBFF).contains(units[end - 1]) && (0xDC00...0xDFFF).contains(units[end])
  }

  private static func isDID(_ did: String) -> Bool {
    did.hasPrefix("did:") && did.utf8.count <= ReplyToCodec.maxDIDBytes
      && !did.unicodeScalars.contains("\u{0}")
  }
}
