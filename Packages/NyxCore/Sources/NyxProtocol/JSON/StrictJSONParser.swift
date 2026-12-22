// A strict RFC 8259 reader of the org.json values, for text serde_json wrote: a body as the Navia
// FFI hands it over. Android reads that text with org.json (`JSONObject(parsing:)` here), which
// reads every text serde_json writes to the same values; this reader also refuses what serde_json
// never writes. A mediator frame, which anyone can write, is read with org.json's lenient reader.

/// Why a text is not one strict JSON value. Names the rule and the byte offset, never any of the
/// text.
public struct JSONParseError: Error, Sendable, Equatable, CustomStringConvertible {
  /// The UTF-8 offset at which the rule broke.
  public let offset: Int
  /// The rule, in our own words.
  public let reason: String

  public var description: String { "Not JSON at byte \(offset): \(reason)" }
}

extension JSONValue {
  /// The deepest nesting `parseStrict(_:)` reads: 127 arrays and objects, the most serde_json
  /// reads (its recursion limit of 128 refuses the 128th level). Every body the Navia FFI hands
  /// over went through serde_json, so it is never deeper. org.json's reader here stops at
  /// `JSONTokener.maxNestingDepth`.
  public static let strictMaxDepth = 127

  /// The one JSON value `text` holds, with whitespace around it allowed (RFC 8259).
  ///
  /// The parse is strict: no comments, no unquoted or single-quoted strings, no leading zeros, no
  /// control characters inside a string, no lone surrogate escapes and no text after the value.
  /// Every text serde_json writes passes, which is every body Navia hands over. Android's org.json
  /// is lenient and reads all of those (`JSONObject(parsing:)`); `docs/parity.md` lists where that
  /// shows.
  ///
  /// The values are org.json's readings of the text: as Android's `JSONObject` does, a duplicate
  /// member name keeps its first position and its last value, names are told apart by their code
  /// units, a number with no fraction or exponent that fits a `Long` is an `integer` and any other
  /// a `double`, and an object member whose number is beyond a `Double` (`1e999`) fails the parse,
  /// while such a number inside an array is kept as an infinite `double`.
  public static func parseStrict(_ text: String) throws(JSONParseError) -> JSONValue {
    var parser = JSONParser(Array(text.utf8))
    parser.skipWhitespace()
    let value = try parser.value(depth: 0)
    parser.skipWhitespace()
    guard parser.isAtEnd else { throw parser.error("text after the value") }
    return value
  }
}

extension JSONObject {
  /// The JSON object `text` holds, under the rules of `JSONValue.parseStrict(_:)`.
  public static func parseStrict(_ text: String) throws(JSONParseError) -> JSONObject {
    guard case .object(let object) = try JSONValue.parseStrict(text) else {
      throw JSONParseError(offset: 0, reason: "not an object")
    }
    return object
  }
}

/// The recursive-descent reader behind `JSONValue.parseStrict(_:)`, over the text's UTF-8 bytes.
private struct JSONParser {
  private let bytes: [UInt8]
  private var position = 0

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  var isAtEnd: Bool { position == bytes.count }

  func error(_ reason: String) -> JSONParseError {
    JSONParseError(offset: position, reason: reason)
  }

  mutating func skipWhitespace() {
    while position < bytes.count {
      switch bytes[position] {
      case 0x20, 0x09, 0x0A, 0x0D: position += 1
      default: return
      }
    }
  }

  mutating func value(depth: Int) throws(JSONParseError) -> JSONValue {
    guard position < bytes.count else { throw error("end of text where a value was expected") }
    switch bytes[position] {
    case UInt8(ascii: "{"): return .object(try object(depth: depth + 1))
    case UInt8(ascii: "["): return .array(try array(depth: depth + 1))
    case UInt8(ascii: "\""): return .string(try string())
    case UInt8(ascii: "t"):
      try literal("true")
      return .bool(true)
    case UInt8(ascii: "f"):
      try literal("false")
      return .bool(false)
    case UInt8(ascii: "n"):
      try literal("null")
      return .null
    case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return try number()
    default: throw error("unexpected character")
    }
  }

  private mutating func object(depth: Int) throws(JSONParseError) -> JSONObject {
    guard depth <= JSONValue.strictMaxDepth else { throw error("nested deeper than the limit") }
    position += 1
    var object = JSONObject()
    skipWhitespace()
    if position < bytes.count, bytes[position] == UInt8(ascii: "}") {
      position += 1
      return object
    }
    while true {
      skipWhitespace()
      guard position < bytes.count, bytes[position] == UInt8(ascii: "\"") else {
        throw error("a member name must be a string")
      }
      let name = try string()
      skipWhitespace()
      try expect(UInt8(ascii: ":"), "':' after a member name")
      skipWhitespace()
      let memberStart = position
      let member = try value(depth: depth)
      if case .double(let number) = member, !number.isFinite {
        throw JSONParseError(offset: memberStart, reason: "a member's number is beyond a Double")
      }
      object[name] = member
      skipWhitespace()
      guard position < bytes.count else { throw error("unterminated object") }
      switch bytes[position] {
      case UInt8(ascii: ","): position += 1
      case UInt8(ascii: "}"):
        position += 1
        return object
      default: throw error("',' or '}' expected in an object")
      }
    }
  }

  private mutating func array(depth: Int) throws(JSONParseError) -> JSONArray {
    guard depth <= JSONValue.strictMaxDepth else { throw error("nested deeper than the limit") }
    position += 1
    var elements = JSONArray()
    skipWhitespace()
    if position < bytes.count, bytes[position] == UInt8(ascii: "]") {
      position += 1
      return elements
    }
    while true {
      skipWhitespace()
      elements.put(try value(depth: depth))
      skipWhitespace()
      guard position < bytes.count else { throw error("unterminated array") }
      switch bytes[position] {
      case UInt8(ascii: ","): position += 1
      case UInt8(ascii: "]"):
        position += 1
        return elements
      default: throw error("',' or ']' expected in an array")
      }
    }
  }

  private mutating func literal(_ word: StaticString) throws(JSONParseError) {
    let count = word.utf8CodeUnitCount
    guard position + count <= bytes.count else { throw error("unknown literal") }
    let matches = word.withUTF8Buffer { expected in
      bytes[position..<position + count].elementsEqual(expected)
    }
    guard matches else { throw error("unknown literal") }
    position += count
  }

  private mutating func expect(_ byte: UInt8, _ what: String) throws(JSONParseError) {
    guard position < bytes.count, bytes[position] == byte else { throw error(what) }
    position += 1
  }

  /// RFC 8259 §6: `-? (0 | [1-9][0-9]*) (.[0-9]+)? ([eE][+-]?[0-9]+)?`.
  private mutating func number() throws(JSONParseError) -> JSONValue {
    let start = position
    if bytes[position] == UInt8(ascii: "-") { position += 1 }
    guard position < bytes.count, isDigit(bytes[position]) else { throw error("digit expected") }
    if bytes[position] == UInt8(ascii: "0") {
      position += 1
      if position < bytes.count, isDigit(bytes[position]) {
        throw error("a number with a leading zero")
      }
    } else {
      skipDigits()
    }
    var isInteger = true
    if position < bytes.count, bytes[position] == UInt8(ascii: ".") {
      isInteger = false
      position += 1
      guard position < bytes.count, isDigit(bytes[position]) else {
        throw error("digit expected after '.'")
      }
      skipDigits()
    }
    if position < bytes.count,
      bytes[position] == UInt8(ascii: "e") || bytes[position] == UInt8(ascii: "E")
    {
      isInteger = false
      position += 1
      if position < bytes.count,
        bytes[position] == UInt8(ascii: "+") || bytes[position] == UInt8(ascii: "-")
      {
        position += 1
      }
      guard position < bytes.count, isDigit(bytes[position]) else {
        throw error("digit expected in an exponent")
      }
      skipDigits()
    }
    let token = String(decoding: bytes[start..<position], as: UTF8.self)
    if isInteger, let integer = Int64(token) { return .integer(integer) }
    guard let double = Double(token) else {
      throw JSONParseError(offset: start, reason: "bad number")
    }
    return .double(double)
  }

  private mutating func skipDigits() {
    while position < bytes.count, isDigit(bytes[position]) { position += 1 }
  }

  private func isDigit(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
  }

  private mutating func string() throws(JSONParseError) -> String {
    position += 1
    var utf8: [UInt8] = []
    while true {
      guard position < bytes.count else { throw error("unterminated string") }
      let byte = bytes[position]
      switch byte {
      case UInt8(ascii: "\""):
        position += 1
        return String(decoding: utf8, as: UTF8.self)
      case UInt8(ascii: "\\"):
        position += 1
        try escape(into: &utf8)
      case 0x00..<0x20:
        throw error("a control character inside a string")
      default:
        utf8.append(byte)
        position += 1
      }
    }
  }

  private mutating func escape(into utf8: inout [UInt8]) throws(JSONParseError) {
    guard position < bytes.count else { throw error("unterminated escape") }
    let byte = bytes[position]
    position += 1
    switch byte {
    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): utf8.append(byte)
    case UInt8(ascii: "b"): utf8.append(0x08)
    case UInt8(ascii: "f"): utf8.append(0x0C)
    case UInt8(ascii: "n"): utf8.append(0x0A)
    case UInt8(ascii: "r"): utf8.append(0x0D)
    case UInt8(ascii: "t"): utf8.append(0x09)
    case UInt8(ascii: "u"):
      var code = try hex4()
      if (0xD800...0xDBFF).contains(code) {
        guard position + 1 < bytes.count, bytes[position] == UInt8(ascii: "\\"),
          bytes[position + 1] == UInt8(ascii: "u")
        else { throw error("a lone surrogate escape") }
        position += 2
        let low = try hex4()
        guard (0xDC00...0xDFFF).contains(low) else { throw error("a lone surrogate escape") }
        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
      } else if (0xDC00...0xDFFF).contains(code) {
        throw error("a lone surrogate escape")
      }
      guard let scalar = Unicode.Scalar(code) else { throw error("bad escape") }
      utf8.append(contentsOf: Array(String(Character(scalar)).utf8))
    default:
      throw error("bad escape")
    }
  }

  private mutating func hex4() throws(JSONParseError) -> UInt32 {
    guard position + 4 <= bytes.count else { throw error("short \\u escape") }
    var code: UInt32 = 0
    for _ in 0..<4 {
      let byte = bytes[position]
      let digit: UInt8
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
      case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
      case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
      default: throw error("bad \\u escape")
      }
      code = code << 4 | UInt32(digit)
      position += 1
    }
    return code
  }
}
