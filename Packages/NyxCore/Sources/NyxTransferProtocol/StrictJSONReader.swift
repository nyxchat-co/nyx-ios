/// A reader of JSON text that takes what gson's `JsonReader` takes in `Strictness.STRICT` and
/// refuses the rest, for the QR text of a transfer: `TransferQrPayload.parse` reads it as nyx-android
/// does (`readStrictObject`), where `JsonReader` and `JsonParser` of gson 2.13.2 decide.
///
/// What that comes to, each case pinned by `transfer_fixture.json`:
/// - whitespace between tokens is a space, tab, line feed or carriage return, and nothing else;
///   a byte order mark in front of the text is skipped, once;
/// - no comments, no single-quoted or unquoted strings or names, no `=`, `=>` or `;` for `:`
///   or `,`, no trailing comma, no `NaN` or `Infinity`;
/// - a number is `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`, `true`, `false` and `null` are
///   lower case;
/// - a string holds no raw control character, and its escapes are `\"`, `\\`, `\/`, `\b`, `\f`,
///   `\n`, `\r`, `\t` and `\uXXXX` (a lone surrogate included); `\'` is refused;
/// - a duplicate member name keeps the last value;
/// - containers nest at most 255 deep, the outer object counted;
/// - only whitespace follows the value.
///
/// A byte of 0x80 or more inside a string is kept as it is: Java decodes the text's UTF-8 first
/// and turns every invalid sequence into U+FFFD, which a string takes as it takes any character.
struct StrictJSONReader {
  /// A value of the text. A number keeps its literal text, as gson's `LazilyParsedNumber` does.
  indirect enum Value {
    case object([[UInt16]: Value])
    case array([Value])
    case string([UInt16])
    case number(String)
    case bool(Bool)
    case null
  }

  /// The nesting limit of gson's `JsonReader`: opening a container at this depth fails.
  private static let maxNesting = 255

  private let bytes: [UInt8]
  private var position = 0

  private init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  /// The value `bytes` hold, or nil for any text gson's strict reader refuses.
  static func read(_ bytes: [UInt8]) -> Value? {
    var reader = StrictJSONReader(bytes)
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { reader.position = 3 }
    reader.skipWhitespace()
    guard let value = reader.value(depth: 0) else { return nil }
    reader.skipWhitespace()
    return reader.position == bytes.count ? value : nil
  }

  private mutating func skipWhitespace() {
    while position < bytes.count {
      switch bytes[position] {
      case 0x20, 0x09, 0x0A, 0x0D: position += 1
      default: return
      }
    }
  }

  private mutating func take(_ byte: UInt8) -> Bool {
    guard position < bytes.count, bytes[position] == byte else { return false }
    position += 1
    return true
  }

  private mutating func value(depth: Int) -> Value? {
    guard position < bytes.count else { return nil }
    switch bytes[position] {
    case UInt8(ascii: "{"): return object(depth: depth)
    case UInt8(ascii: "["): return array(depth: depth)
    case UInt8(ascii: "\""): return string().map(Value.string)
    case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return number()
    case UInt8(ascii: "t"): return literal("true", .bool(true))
    case UInt8(ascii: "f"): return literal("false", .bool(false))
    case UInt8(ascii: "n"): return literal("null", .null)
    default: return nil
    }
  }

  private mutating func object(depth: Int) -> Value? {
    guard depth < Self.maxNesting else { return nil }
    position += 1
    var members: [[UInt16]: Value] = [:]
    skipWhitespace()
    if take(UInt8(ascii: "}")) { return .object(members) }
    while true {
      skipWhitespace()
      guard position < bytes.count, bytes[position] == UInt8(ascii: "\""), let name = string()
      else { return nil }
      skipWhitespace()
      guard take(UInt8(ascii: ":")) else { return nil }
      skipWhitespace()
      guard let member = value(depth: depth + 1) else { return nil }
      members[name] = member
      skipWhitespace()
      if take(UInt8(ascii: "}")) { return .object(members) }
      guard take(UInt8(ascii: ",")) else { return nil }
    }
  }

  private mutating func array(depth: Int) -> Value? {
    guard depth < Self.maxNesting else { return nil }
    position += 1
    var elements: [Value] = []
    skipWhitespace()
    if take(UInt8(ascii: "]")) { return .array(elements) }
    while true {
      skipWhitespace()
      guard let element = value(depth: depth + 1) else { return nil }
      elements.append(element)
      skipWhitespace()
      if take(UInt8(ascii: "]")) { return .array(elements) }
      guard take(UInt8(ascii: ",")) else { return nil }
    }
  }

  private mutating func literal(_ word: StaticString, _ value: Value) -> Value? {
    let expected = Array(word.withUTF8Buffer { Array($0) })
    guard position + expected.count <= bytes.count,
      Array(bytes[position..<(position + expected.count)]) == expected
    else { return nil }
    position += expected.count
    return value
  }

  private mutating func number() -> Value? {
    let start = position
    _ = take(UInt8(ascii: "-"))
    guard position < bytes.count else { return nil }
    if bytes[position] == UInt8(ascii: "0") {
      position += 1
    } else if isDigit(bytes[position]) {
      skipDigits()
    } else {
      return nil
    }
    if take(UInt8(ascii: ".")) {
      guard position < bytes.count, isDigit(bytes[position]) else { return nil }
      skipDigits()
    }
    if position < bytes.count,
      bytes[position] == UInt8(ascii: "e") || bytes[position] == UInt8(ascii: "E")
    {
      position += 1
      if position < bytes.count,
        bytes[position] == UInt8(ascii: "+") || bytes[position] == UInt8(ascii: "-")
      {
        position += 1
      }
      guard position < bytes.count, isDigit(bytes[position]) else { return nil }
      skipDigits()
    }
    return .number(String(decoding: bytes[start..<position], as: UTF8.self))
  }

  private mutating func skipDigits() {
    while position < bytes.count, isDigit(bytes[position]) { position += 1 }
  }

  private func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

  /// The UTF-16 code units of the string at `position`, which is its opening quote.
  private mutating func string() -> [UInt16]? {
    position += 1
    var units: [UInt16] = []
    var pending: [UInt8] = []
    func flush() {
      if !pending.isEmpty {
        units.append(contentsOf: String(decoding: pending, as: UTF8.self).utf16)
      }
      pending.removeAll(keepingCapacity: true)
    }
    while position < bytes.count {
      let byte = bytes[position]
      position += 1
      switch byte {
      case UInt8(ascii: "\""):
        flush()
        return units
      case UInt8(ascii: "\\"):
        flush()
        guard let unit = escape() else { return nil }
        units.append(unit)
      case 0x00..<0x20: return nil
      default: pending.append(byte)
      }
    }
    return nil
  }

  /// The code unit of the escape after a backslash.
  private mutating func escape() -> UInt16? {
    guard position < bytes.count else { return nil }
    let byte = bytes[position]
    position += 1
    switch byte {
    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return UInt16(byte)
    case UInt8(ascii: "b"): return 0x08
    case UInt8(ascii: "f"): return 0x0C
    case UInt8(ascii: "n"): return 0x0A
    case UInt8(ascii: "r"): return 0x0D
    case UInt8(ascii: "t"): return 0x09
    case UInt8(ascii: "u"):
      guard position + 4 <= bytes.count else { return nil }
      var unit: UInt16 = 0
      for offset in 0..<4 {
        guard let digit = hexValue(bytes[position + offset]) else { return nil }
        unit = unit << 4 | digit
      }
      position += 4
      return unit
    default: return nil
    }
  }

  private func hexValue(_ byte: UInt8) -> UInt16? {
    switch byte {
    case 0x30...0x39: UInt16(byte - 0x30)
    case 0x41...0x46: UInt16(byte - 0x41 + 10)
    case 0x61...0x66: UInt16(byte - 0x61 + 10)
    default: nil
    }
  }
}
