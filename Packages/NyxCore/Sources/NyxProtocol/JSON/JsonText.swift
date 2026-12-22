/// Cheap checks on JSON text from a peer, run before the JSON reader takes it.
///
/// Android's `org.json` recurses once per nesting level, so a few thousand `[` in a message body
/// overflow its stack, and it reads forms JSON does not have (unquoted words, single quotes,
/// comments, `=` and `;`). Both checks are one pass over the UTF-16 code units, outside strings
/// only, and need no recursion.
public enum JsonText {
  /// Deeper than any body the app or the gateway writes; anything past it stays plain text.
  public static let maxDepth = 64

  /// Whether `text` nests brackets deeper than `maxDepth`, counting only brackets outside strings.
  public static func exceedsDepth(_ text: String, maxDepth: Int = JsonText.maxDepth) -> Bool {
    scan(Array(text.utf16), maxDepth: maxDepth, strict: false) == .tooDeep
  }

  /// Whether `text` stays inside strict JSON's vocabulary and within `maxDepth`: outside strings
  /// only structure characters, digits and number signs, whitespace and the words `true`, `false`
  /// and `null`. It does not check the grammar; the parser still does. Its job is to refuse what
  /// the parser would read as something else, such as `{text:hi}` or `{'text':'hi'}`.
  public static func isStrictBounded(_ text: String) -> Bool {
    scan(Array(text.utf16), maxDepth: maxDepth, strict: true) == .ok
  }

  private enum Scan { case ok, tooDeep, lenient }

  private static let quote: UInt16 = 0x22
  private static let backslash: UInt16 = 0x5C

  /// Java's `Character.isLetter(char)` for a UTF-16 unit: a surrogate half is no letter.
  private static func isLetter(_ unit: UInt16) -> Bool {
    guard let scalar = Unicode.Scalar(unit) else { return false }
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
      return true
    default:
      return false
    }
  }

  /// Java's `Character.isDigit(char)` for a UTF-16 unit: a decimal digit of any script.
  private static func isDigit(_ unit: UInt16) -> Bool {
    guard let scalar = Unicode.Scalar(unit) else { return false }
    return scalar.properties.generalCategory == .decimalNumber
  }

  private static func isTokenChar(_ unit: UInt16) -> Bool {
    isLetter(unit) || isDigit(unit) || unit == 0x2E || unit == 0x2D || unit == 0x2B  // . - +
  }

  /// Kotlin's `Char.isWhitespace()` for a UTF-16 unit.
  private static func isWhitespace(_ unit: UInt16) -> Bool {
    Unicode.Scalar(unit).map(JavaText.isKotlinWhitespace) ?? false
  }

  private static func scan(_ text: [UInt16], maxDepth: Int, strict: Bool) -> Scan {
    var depth = 0
    var index = 0
    while index < text.count {
      let unit = text[index]
      switch unit {
      case quote:
        index += 1
        while index < text.count && text[index] != quote {
          index += text[index] == backslash ? 2 : 1
        }
        if index >= text.count { return strict ? .lenient : .ok }
      case 0x7B, 0x5B:  // { [
        depth += 1
        if depth > maxDepth { return .tooDeep }
      case 0x7D, 0x5D:  // } ]
        depth -= 1
      default:
        if !strict { break }
        if unit == 0x2C || unit == 0x3A || isWhitespace(unit) {  // , :
          break
        } else if isDigit(unit) || unit == 0x2D {
          // A number, exponent included
          while index + 1 < text.count && isTokenChar(text[index + 1]) { index += 1 }
        } else if isLetter(unit) {
          let start = index
          while index + 1 < text.count && isTokenChar(text[index + 1]) { index += 1 }
          let word = Array(text[start...index])
          if word != Array("true".utf16) && word != Array("false".utf16)
            && word != Array("null".utf16)
          {
            return .lenient
          }
        } else {
          return .lenient
        }
      }
      index += 1
    }
    return .ok
  }
}
