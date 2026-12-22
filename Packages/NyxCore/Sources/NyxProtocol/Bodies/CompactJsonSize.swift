/// The byte length of a JSON value this app built, written compactly, the way it crosses the wire.
///
/// Navia packs a body as serde_json's compact form: no whitespace, `"`, `\` and the C0 controls
/// escaped (`\b \f \n \r \t` as two bytes, the other C0 controls as six), everything else written
/// as UTF-8 as it is. That is the text `JSONValue.compactText` writes, so for a body the app builds
/// this is the UTF-8 length of that text. Member order does not change the length.
///
/// The count is exact for strings, booleans, null and integers, which is all an outgoing body
/// holds (`AttachmentDescriptorCodec.build`). A `double` reads as over
/// the limit, as it does on Android, where `org.json` no longer has the digits the sender wrote.
/// This is therefore no measure of a peer's body; a receiver measures the text Navia hands over
/// instead (`AttachmentDescriptorCodec.parse`).
public enum CompactJsonSize {
  /// The compact UTF-8 length of `value`, or some number above `limit` as soon as the count passes
  /// it or `value` holds a `double`: a 64 KiB cap needs no more than that to answer.
  ///
  /// - Precondition: `limit` is at least 0 and below `Int.max`, which leaves a number above it.
  public static func of(_ value: JSONObject, limit: Int) -> Int {
    precondition((0..<Int.max).contains(limit), "The limit needs a number above it")
    var counter = Counter(limit: limit)
    counter.object(value)
    return counter.total
  }

  private static let nullLength = 4
  private static let trueLength = 4
  private static let falseLength = 5

  private struct Counter {
    let limit: Int
    var total = 0

    var over: Bool { total > limit }

    mutating func measure(_ value: JSONValue) {
      if over { return }
      switch value {
      case .null: total += nullLength
      case .string(let text): string(text)
      case .bool(let flag): total += flag ? trueLength : falseLength
      case .integer(let number): total += String(number).utf8.count
      case .object(let object): self.object(object)
      case .array(let elements): array(elements)
      case .double: total = limit + 1
      }
    }

    mutating func object(_ object: JSONObject) {
      total += 2
      for (index, entry) in object.entries.enumerated() {
        if over { return }
        if index > 0 { total += 1 }
        string(entry.name)
        total += 1
        measure(entry.value)
      }
    }

    mutating func array(_ elements: JSONArray) {
      total += 2
      for (index, element) in elements.enumerated() {
        if over { return }
        if index > 0 { total += 1 }
        measure(element ?? .null)
      }
    }

    mutating func string(_ text: String) {
      var length = 2
      for scalar in text.unicodeScalars {
        switch scalar.value {
        case 0x22, 0x5C: length += 2
        case 0x08, 0x0C, 0x0A, 0x0D, 0x09: length += 2
        case 0x00..<0x20: length += 6
        case 0x20..<0x80: length += 1
        case 0x80..<0x800: length += 2
        case 0x800..<0x10000: length += 3
        default: length += 4
        }
        if total + length > limit { break }
      }
      total += length
    }
  }
}
