import Foundation

/// RFC 8785 JSON Canonicalization Scheme (JCS), restricted to the grammar the signed organisation
/// directory uses (`docs/protocols/whistles.md`, "Signed directory").
///
/// The signature covers bytes, not a JSON document, so the app and the Rust signer have to agree on
/// exactly one serialisation of the same values. org.json's own writer (`serialized()`) would not
/// do: it neither sorts names nor pins the escaping.
///
/// What it writes, and what the shared vector `directory_fixture.json` pins byte for byte:
///
/// - object members sorted by the UTF-16 code units of their names, as Kotlin's
///   `String.compareTo` sorts them (not by Swift's `String` order, which goes by Unicode scalars
///   of the canonically composed text);
/// - no whitespace anywhere;
/// - strings with only the mandatory JSON escapes: `\"`, `\\`, and U+0000 to U+001F as `\b \t \n
///   \f \r` where those exist and a lowercase four-digit `\u00xx` otherwise. Everything else,
///   all non-ASCII included, is written as it is, in UTF-8;
/// - numbers as plain decimal integers, because the directory forbids floats outright. A number
///   org.json reads as a double (a fraction, an exponent, an integer beyond the `Long` range, a
///   NaN or an infinity in an array) fails the canonicalisation rather than being rounded;
/// - an absent array element (`[1,,2]`) as `null`, as Kotlin writes the Java `null` there.
///
/// It reads the values of the org.json port, which holds no lone surrogate: an escape that
/// decodes to one (`"\ud800"`) is U+FFFD here and is written as its UTF-8, where Android's
/// `toByteArray` writes the surrogate as `?`.
public enum JsonCanonicalizer {
  /// The canonical UTF-8 bytes of `value`.
  ///
  /// Callers hand this the parsed document with its `sig` member already removed: the signature
  /// covers the document without its own signature.
  ///
  /// - Throws: `JsonCanonicalizationError` when the document holds a number that is not an
  ///   integer.
  public static func canonicalize(_ value: JSONObject) throws(JsonCanonicalizationError) -> Data {
    var out: [UInt8] = []
    try writeObject(value, into: &out)
    return Data(out)
  }

  private static func writeValue(
    _ value: JSONValue?, into out: inout [UInt8]
  ) throws(JsonCanonicalizationError) {
    switch value {
    case nil, .null: out.append(contentsOf: "null".utf8)
    case .object(let object): try writeObject(object, into: &out)
    case .array(let array): try writeArray(array, into: &out)
    case .string(let text): writeString(text, into: &out)
    case .bool(let flag): out.append(contentsOf: (flag ? "true" : "false").utf8)
    case .integer(let number): out.append(contentsOf: String(number).utf8)
    // org.json reads any number it cannot fit in a Long as a double, so this is where an
    // out-of-range integer and a genuine float both land. Both are outside the grammar.
    case .double: throw .nonIntegralNumber
    }
  }

  private static func writeObject(
    _ value: JSONObject, into out: inout [UInt8]
  ) throws(JsonCanonicalizationError) {
    let members = value.entries.sorted { $0.name.utf16.lexicographicallyPrecedes($1.name.utf16) }
    out.append(UInt8(ascii: "{"))
    for (index, member) in members.enumerated() {
      if index > 0 { out.append(UInt8(ascii: ",")) }
      writeString(member.name, into: &out)
      out.append(UInt8(ascii: ":"))
      try writeValue(member.value, into: &out)
    }
    out.append(UInt8(ascii: "}"))
  }

  private static func writeArray(
    _ value: JSONArray, into out: inout [UInt8]
  ) throws(JsonCanonicalizationError) {
    out.append(UInt8(ascii: "["))
    for (index, element) in value.enumerated() {
      if index > 0 { out.append(UInt8(ascii: ",")) }
      try writeValue(element, into: &out)
    }
    out.append(UInt8(ascii: "]"))
  }

  /// A JSON string with the minimal escape set. Every character that needs escaping is ASCII, so
  /// walking the scalars escapes what Kotlin's walk over UTF-16 units escapes, and writes the rest
  /// as the same UTF-8.
  private static func writeString(_ value: String, into out: inout [UInt8]) {
    out.append(UInt8(ascii: "\""))
    for scalar in value.unicodeScalars {
      switch scalar.value {
      case 0x22: out.append(contentsOf: #"\""#.utf8)
      case 0x5C: out.append(contentsOf: #"\\"#.utf8)
      case 0x08: out.append(contentsOf: #"\b"#.utf8)
      case 0x09: out.append(contentsOf: #"\t"#.utf8)
      case 0x0A: out.append(contentsOf: #"\n"#.utf8)
      case 0x0C: out.append(contentsOf: #"\f"#.utf8)
      case 0x0D: out.append(contentsOf: #"\r"#.utf8)
      case 0x00..<0x20:
        out.append(contentsOf: #"\u00"#.utf8)
        out.append(hexDigits[Int(scalar.value >> 4)])
        out.append(hexDigits[Int(scalar.value & 0xF)])
      default:
        UTF8.encode(scalar) { out.append($0) }
      }
    }
    out.append(UInt8(ascii: "\""))
  }

  /// Lowercase, as `String.format("\\u%04x", …)` writes them.
  private static let hexDigits = Array("0123456789abcdef".utf8)
}

/// A document that cannot be canonicalised, and therefore cannot be verified: nyx-android's
/// `JsonCanonicalizationException`.
///
/// Its other case on Android, a value of a type outside the JCS grammar, has no counterpart: a
/// `JSONValue` is always one of the grammar's types.
public enum JsonCanonicalizationError: Error, Equatable, Sendable, CustomStringConvertible {
  /// A number that is not an integer within the `Long` range.
  case nonIntegralNumber

  public var description: String {
    switch self {
    case .nonIntegralNumber: "Non-integral number in a document that allows integers only"
    }
  }
}
