/// The port of Android's `org.json.JSONTokener`, the reader behind `JSONObject(text)` and
/// `JSONArray(text)`, rule for rule.
///
/// It reads more than JSON: between values it skips ` `, tab, CR and LF, and `/* */`, `//` and `#`
/// comments; a name may be any value that reads as a string, so `{a:1}` and `{'a':1}` are
/// `{"a":1}`; `=` and `=>` separate a name from its value, and `;` separates members and elements;
/// `null`, `true` and `false` match in any case; and any other run of characters up to a
/// delimiter is a literal, read as `Long.parseLong` (octal after `0`, hexadecimal after `0x`), then
/// as `Double.valueOf`, and otherwise kept as a string. One leading U+FEFF is dropped.
///
/// It works on the text's UTF-16 code units, as Java's `String` does. An escape that decodes to a
/// lone surrogate (`\ud800`) gives U+FFFD in the string it is read into, as a Swift string holds
/// none.
///
/// Two rules are the port's own. Objects and arrays nest at most `maxNestingDepth` deep. The reader
/// recurses once per level, as Android's does, and a thread's stack here holds a few hundred
/// levels where Android's holds thousands, so deeper text is refused rather than let overflow the
/// stack. No genuine frame comes near it: navia-server and Navia read every JSON value they relay
/// with serde_json, which refuses anything nested deeper than 128. And there are at most
/// `maxContainers` of them, which bounds the memory a text is read into.
public struct JSONTokener {
  /// The deepest objects and arrays nest in text the reader takes.
  public static let maxNestingDepth = 256

  /// The most objects and arrays in text the reader takes, as on Android. The largest frame the app
  /// writes, a device sync of one oversized item, holds a few thousand.
  public static let maxContainers = 50_000

  private let input: [UInt16]
  private var position: Int
  private var depth = 0
  private var containers = 0

  /// A reader at the start of `text`.
  public init(_ text: String) {
    input = Array(text.utf16)
    position = input.first == 0xFEFF ? 1 : 0
  }

  /// `more()`: whether any character is left after the position.
  public var hasMore: Bool { position < input.count }

  /// `nextValue()`: the next value, after any whitespace and comments.
  ///
  /// - Throws: `JSONError` at the end of the input, and for anything that does not read as a value.
  public mutating func nextValue() throws(JSONError) -> JSONValue {
    guard let first = try nextCleanInternal() else { throw syntaxError("End of input") }
    switch first {
    case 0x7B:  // {
      try enterNesting()
      defer { depth -= 1 }
      return .object(try readObject())
    case 0x5B:  // [
      try enterNesting()
      defer { depth -= 1 }
      return .array(try readArray())
    case 0x27, 0x22:  // ' "
      return .string(try nextString(quote: first))
    default:
      position -= 1
      return try readLiteral()
    }
  }

  private mutating func enterNesting() throws(JSONError) {
    guard depth < Self.maxNestingDepth else { throw syntaxError("Nesting too deep") }
    guard containers < Self.maxContainers else { throw syntaxError("Too many objects and arrays") }
    depth += 1
    containers += 1
  }

  /// The next character that is not whitespace or inside a comment, or nil at the end.
  private mutating func nextCleanInternal() throws(JSONError) -> UInt16? {
    while position < input.count {
      let unit = input[position]
      position += 1
      switch unit {
      case 0x09, 0x20, 0x0A, 0x0D:
        continue
      case 0x2F:  // /
        guard position < input.count else { return unit }
        switch input[position] {
        case 0x2A:  // *: a /* block */ comment
          position += 1
          guard let end = firstIndex(of: [0x2A, 0x2F], from: position) else {
            throw syntaxError("Unterminated comment")
          }
          position = end + 2
          continue
        case 0x2F:  // /: a // comment to the end of the line
          position += 1
          skipToEndOfLine()
          continue
        default:
          return unit
        }
      case 0x23:  // #: a comment to the end of the line
        skipToEndOfLine()
        continue
      default:
        return unit
      }
    }
    return nil
  }

  private mutating func skipToEndOfLine() {
    while position < input.count {
      let unit = input[position]
      position += 1
      if unit == 0x0D || unit == 0x0A { break }
    }
  }

  /// The index of the first occurrence of `needle` at or after `start`.
  private func firstIndex(of needle: [UInt16], from start: Int) -> Int? {
    var index = start
    while index + needle.count <= input.count {
      if input[index..<(index + needle.count)].elementsEqual(needle) { return index }
      index += 1
    }
    return nil
  }

  /// `nextString(quote)`: the string up to the unescaped `quote`, its escapes decoded.
  private mutating func nextString(quote: UInt16) throws(JSONError) -> String {
    var units: [UInt16] = []
    var start = position
    while position < input.count {
      let unit = input[position]
      position += 1
      if unit == quote {
        units += input[start..<(position - 1)]
        return String(decoding: units, as: UTF16.self)
      }
      if unit == 0x5C {  // \
        guard position < input.count else { throw syntaxError("Unterminated escape sequence") }
        units += input[start..<(position - 1)]
        units.append(try readEscapeCharacter())
        start = position
      }
    }
    throw syntaxError("Unterminated string")
  }

  /// The character an escape stands for, the backslash read: `\uXXXX` by `Integer.parseInt(XXXX,
  /// 16)` cast to a `char`, the five named escapes, and any other character as itself.
  private mutating func readEscapeCharacter() throws(JSONError) -> UInt16 {
    let escaped = input[position]
    position += 1
    switch escaped {
    case 0x75:  // u
      guard position + 4 <= input.count else { throw syntaxError("Unterminated escape sequence") }
      let hex = input[position..<(position + 4)]
      position += 4
      guard let value = JavaText.parseInt(hex, radix: 16) else {
        throw syntaxError("Invalid escape sequence")
      }
      return UInt16(truncatingIfNeeded: value)
    case 0x74: return 0x09  // t
    case 0x62: return 0x08  // b
    case 0x6E: return 0x0A  // n
    case 0x72: return 0x0D  // r
    case 0x66: return 0x0C  // f
    default: return escaped
    }
  }

  /// The characters up to the next delimiter, read as `null`, `true`, `false`, an integer, a
  /// double or a string, in that order.
  private mutating func readLiteral() throws(JSONError) -> JSONValue {
    let literal = nextToInternal()
    guard !literal.isEmpty else { throw syntaxError("Expected literal value") }
    if JavaText.equalsIgnoringCase(literal, "null") { return .null }
    if JavaText.equalsIgnoringCase(literal, "true") { return .bool(true) }
    if JavaText.equalsIgnoringCase(literal, "false") { return .bool(false) }

    if !literal.contains(0x2E) {  // no .
      var number = literal
      var radix = 10
      if number.starts(with: [0x30, 0x78]) || number.starts(with: [0x30, 0x58]) {  // 0x 0X
        number = number.dropFirst(2)
        radix = 16
      } else if number.first == 0x30 && number.count > 1 {  // 0
        number = number.dropFirst()
        radix = 8
      }
      if let value = JavaText.parseLong(number, radix: radix) {
        return .integer(value)
      }
    }
    if let value = JavaText.parseDouble(literal) {
      return .double(value)
    }
    return .string(String(decoding: literal, as: UTF16.self))
  }

  /// The characters up to the next of `{}[]/\:,=;#`, space, tab, form feed, CR or LF.
  private mutating func nextToInternal() -> ArraySlice<UInt16> {
    let start = position
    while position < input.count {
      switch input[position] {
      case 0x7B, 0x7D, 0x5B, 0x5D, 0x2F, 0x5C, 0x3A, 0x2C, 0x3D, 0x3B, 0x23, 0x20, 0x09, 0x0C,
        0x0D, 0x0A:
        return input[start..<position]
      default:
        position += 1
      }
    }
    return input[start...]
  }

  /// `readObject()`, the `{` read.
  private mutating func readObject() throws(JSONError) -> JSONObject {
    var result = JSONObject()
    let first = try nextCleanInternal()
    if first == 0x7D { return result }  // }
    if first != nil { position -= 1 }

    while true {
      guard case .string(let name) = try nextValue() else {
        throw syntaxError("Names must be strings")
      }
      let separator = try nextCleanInternal()
      guard separator == 0x3A || separator == 0x3D else {  // : =
        throw syntaxError("Expected ':' after a name")
      }
      if position < input.count && input[position] == 0x3E {  // >
        position += 1
      }
      try result.put(name, try nextValue())

      switch try nextCleanInternal() {
      case 0x7D: return result  // }
      case 0x3B, 0x2C: continue  // ; ,
      default: throw syntaxError("Unterminated object")
      }
    }
  }

  /// `readArray()`, the `[` read.
  private mutating func readArray() throws(JSONError) -> JSONArray {
    var result = JSONArray()
    var hasTrailingSeparator = false

    while true {
      switch try nextCleanInternal() {
      case nil:
        throw syntaxError("Unterminated array")
      case 0x5D:  // ]
        if hasTrailingSeparator { result.put(nil) }
        return result
      case 0x2C, 0x3B:  // , ;: a separator with no value before it is an absent element
        result.put(nil)
        hasTrailingSeparator = true
        continue
      default:
        position -= 1
      }

      result.put(try nextValue())

      switch try nextCleanInternal() {
      case 0x5D: return result  // ]
      case 0x2C, 0x3B: hasTrailingSeparator = true  // , ;
      default: throw syntaxError("Unterminated array")
      }
    }
  }

  private func syntaxError(_ message: String) -> JSONError {
    JSONError("\(message) at character \(position)")
  }
}
