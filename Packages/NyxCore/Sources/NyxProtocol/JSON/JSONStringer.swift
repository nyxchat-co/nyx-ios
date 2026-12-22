/// The port of Android's `org.json.JSONStringer` with no indent, the writer of
/// `JSONObject.toString()` and `JSONArray.toString()`.
///
/// Compact: no space anywhere. A string escapes `"`, `\` and `/` with a backslash, writes tab,
/// backspace, LF, CR and form feed as `\t`, `\b`, `\n`, `\r` and `\f` and every other character
/// below U+0020 as `\u00xx` in lowercase hex, and writes everything else as it is, U+2028 and
/// U+2029 included. A number goes through `numberText(_:)`, and `null`, `true` and `false` as
/// their words; an absent array element is `null` too.
enum JSONStringer {
  /// The text of `object`, or nil when it holds a NaN or an infinity.
  static func text(of object: JSONObject) -> String? {
    var out: [UInt8] = []
    guard write(object, to: &out) else { return nil }
    return String(decoding: out, as: UTF8.self)
  }

  /// The text of `array`, or nil when it holds a NaN or an infinity.
  static func text(of array: JSONArray) -> String? {
    var out: [UInt8] = []
    guard write(array, to: &out) else { return nil }
    return String(decoding: out, as: UTF8.self)
  }

  /// `JSONObject.numberToString(number)`: `-0` for a negative zero, the integer when the double
  /// equals its `(long)` cast (`1e5` is `100000`, and 2^63 is `9223372036854775807`), and
  /// `Double.toString` otherwise (`1.5`, `1.0E20`); nil for a NaN or an infinity.
  static func numberText(_ value: Double) -> String? {
    guard value.isFinite else { return nil }
    if value == 0 && value.sign == .minus { return "-0" }
    let long = JavaText.toLong(value)
    if value == Double(long) { return String(long) }
    return JavaText.doubleToString(value)
  }

  private static func write(_ object: JSONObject, to out: inout [UInt8]) -> Bool {
    out.append(UInt8(ascii: "{"))
    var first = true
    for (name, value) in object.entries {
      if !first { out.append(UInt8(ascii: ",")) }
      first = false
      quote(name, to: &out)
      out.append(UInt8(ascii: ":"))
      guard write(value, to: &out) else { return false }
    }
    out.append(UInt8(ascii: "}"))
    return true
  }

  private static func write(_ array: JSONArray, to out: inout [UInt8]) -> Bool {
    out.append(UInt8(ascii: "["))
    for (index, element) in array.enumerated() {
      if index > 0 { out.append(UInt8(ascii: ",")) }
      guard let element else {
        out += "null".utf8
        continue
      }
      guard write(element, to: &out) else { return false }
    }
    out.append(UInt8(ascii: "]"))
    return true
  }

  private static func write(_ element: JSONValue, to out: inout [UInt8]) -> Bool {
    switch element {
    case .string(let text): quote(text, to: &out)
    case .bool(let value): out += (value ? "true" : "false").utf8
    case .integer(let value): out += String(value).utf8
    case .double(let value):
      guard let text = numberText(value) else { return false }
      out += text.utf8
    case .object(let object): return write(object, to: &out)
    case .array(let array): return write(array, to: &out)
    case .null: out += "null".utf8
    }
    return true
  }

  private static let hexDigits = Array("0123456789abcdef".utf8)

  /// `text` as a quoted JSON string, escaped as `JSONStringer.string` escapes it.
  private static func quote(_ text: String, to out: inout [UInt8]) {
    out.append(UInt8(ascii: "\""))
    // Every escape is of an ASCII character, and no byte of a multi-byte UTF-8 sequence is ASCII
    for byte in text.utf8 {
      switch byte {
      case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"):
        out.append(UInt8(ascii: "\\"))
        out.append(byte)
      case 0x09: out += #"\t"#.utf8
      case 0x08: out += #"\b"#.utf8
      case 0x0A: out += #"\n"#.utf8
      case 0x0D: out += #"\r"#.utf8
      case 0x0C: out += #"\f"#.utf8
      case 0x00..<0x20:
        out += #"\u00"#.utf8
        out.append(hexDigits[Int(byte >> 4)])
        out.append(hexDigits[Int(byte & 0x0F)])
      default:
        out.append(byte)
      }
    }
    out.append(UInt8(ascii: "\""))
  }
}
