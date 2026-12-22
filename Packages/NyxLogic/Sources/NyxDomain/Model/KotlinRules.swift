import NyxProtocol

/// The few Kotlin standard library rules the domain's ported checks depend on, so a string or a
/// time reads the same on both platforms.
enum KotlinRules {
  /// Kotlin's `Char.isWhitespace`: Java's `Character.isWhitespace` or `isSpaceChar`. That is tab,
  /// newline, vertical tab, form feed, carriage return, U+001C to U+001F, and every space, line and
  /// paragraph separator, the no-break spaces included. U+0085, which Swift's `isWhitespace`
  /// counts, is not one. The one rule the body codecs and the transport use too
  /// (`AndroidText.isWhitespace`).
  static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    AndroidText.isWhitespace(scalar)
  }
}

extension String {
  /// Kotlin's `isBlank`: empty, or nothing but whitespace (`KotlinText.isBlank(_:)`).
  var isBlank: Bool { KotlinText.isBlank(self) }
}

extension Duration {
  /// The duration in whole milliseconds, rounded toward zero, as nyx-android's `_MS` constants
  /// hold it.
  var milliseconds: Int64 {
    components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
  }
}
