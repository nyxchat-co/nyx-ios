import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// What the transport fixture tests share: reading a fixture, naming a value's kind as the
/// fixtures do, and comparing text byte for byte with the text Android wrote.
///
/// Text is compared by its UTF-8 bytes, never with `String` equality, which takes canonically
/// equivalent text for the same (`"\u{E9}"` and `"e\u{301}"`, the Kelvin sign `"\u{212A}"` and
/// `"K"`) where Java's `String.equals` does not.
enum TransportFixture {
  /// The fixture `name`, decoded.
  static func load<Fixture: Decodable>(_ name: String, as type: Fixture.Type) throws -> Fixture {
    try JSONDecoder().decode(Fixture.self, from: Fixtures.data(name))
  }

  /// The Java type of an org.json value, as `scripts/fixtures/transport/TransportFixtures.kt`
  /// names it.
  static func kind(of value: JSONValue?) -> String {
    switch value {
    case nil: "absent"
    case .null: "null"
    case .string: "string"
    case .bool: "boolean"
    case .integer: "integer"
    case .double: "double"
    case .object: "object"
    case .array: "array"
    }
  }

  /// Whether `swift` and `android` are the same bytes, or both nil.
  static func sameBytes(_ swift: String?, _ android: String?) -> Bool {
    guard let swift, let android else { return swift == nil && android == nil }
    return swift.utf8.elementsEqual(android.utf8)
  }

  /// Whether `swift` and `android` hold the same texts, each the same bytes, in the same order.
  static func sameBytes(_ swift: [String], _ android: [String]) -> Bool {
    swift.elementsEqual(android) { sameBytes($0, $1) }
  }

  /// Whether `swift`, a number's text from this port, stands for the same double as `android`,
  /// the text the fixture's JDK wrote: the same text, or (where JDK 17's `FloatingDecimal` writes
  /// other digits than the shortest, `9.243699999999999E20` for `9.2437E20`) text in the same
  /// layout, plain or with an exponent, that reads back as the same double.
  static func sameNumber(_ swift: String, _ android: String) -> Bool {
    if sameBytes(swift, android) { return true }
    guard let mine = JavaText.parseDouble(Array(swift.utf16)[...]),
      let theirs = JavaText.parseDouble(Array(android.utf16)[...])
    else { return false }
    return mine.bitPattern == theirs.bitPattern && swift.contains("E") == android.contains("E")
  }

  /// Whether `swift`, JSON text this port wrote, is `android`, the text org.json wrote, byte for
  /// byte, with every number outside a string standing for the same double (`sameNumber(_:_:)`).
  static func sameJSONText(_ swift: String?, _ android: String?) -> Bool {
    guard let swift, let android else { return swift == nil && android == nil }
    var mine = Array(swift.utf8)[...]
    var theirs = Array(android.utf8)[...]
    var inString = false
    while let byte = mine.first, let other = theirs.first {
      if !inString && isNumberStart(byte) && isNumberStart(other) {
        let myNumber = mine.prefix(while: isNumberByte)
        let theirNumber = theirs.prefix(while: isNumberByte)
        guard
          sameNumber(
            String(decoding: myNumber, as: UTF8.self),
            String(decoding: theirNumber, as: UTF8.self)
          )
        else { return false }
        mine = mine.dropFirst(myNumber.count)
        theirs = theirs.dropFirst(theirNumber.count)
        continue
      }
      guard byte == other else { return false }
      if byte == UInt8(ascii: "\\") && inString {
        mine = mine.dropFirst()
        theirs = theirs.dropFirst()
        guard mine.first == theirs.first else { return false }
      } else if byte == UInt8(ascii: "\"") {
        inString.toggle()
      }
      mine = mine.dropFirst()
      theirs = theirs.dropFirst()
    }
    return mine.isEmpty && theirs.isEmpty
  }

  private static func isNumberStart(_ byte: UInt8) -> Bool {
    byte == UInt8(ascii: "-") || isDigit(byte)
  }

  private static func isNumberByte(_ byte: UInt8) -> Bool {
    isDigit(byte) || "+-.E".utf8.contains(byte)
  }

  private static func isDigit(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
  }
}
