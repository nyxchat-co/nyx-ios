/// The text rules of Android's org.json and of Kotlin's strings that nyx-android's body readers
/// rest on, so a body reads on iOS as it reads there. Each one is the rule the org.json port and the
/// transport code use (`JavaText`, `JSONValue`), for the modules outside NyxProtocol.
public enum AndroidText {
  /// The text Android's `optString(name, fallback)` reads for `value`, or nil when the member is
  /// absent, where Android returns the fallback.
  ///
  /// org.json writes any value it finds as text (`JSON.toString`): a string as it is, `null` as
  /// `null`, a boolean as `true` or `false`, an integer in decimal, a fraction as Java's
  /// `Double.toString` writes it (`1.5`, `1.0E10`), and an object or array as org.json writes it
  /// (`serialized()`). So a group invite whose `nonce` is `null` or `7` reads as the nonce `null`
  /// or `7` there, and here. An object or array that org.json cannot write, one holding a NaN or an
  /// infinity, gives nil too, where Android's `optString` returns the fallback.
  public static func optString(_ value: JSONValue?) -> String? {
    value?.javaString
  }

  /// Kotlin's `Char.isWhitespace()` on the JVM, `Character.isWhitespace || Character.isSpaceChar`:
  /// U+0009 to U+000D, U+001C to U+001F, and the space, line and paragraph separators (U+0020,
  /// U+00A0, U+1680, U+2000 to U+200A, U+2028, U+2029, U+202F, U+205F, U+3000).
  ///
  /// Not Swift's `Character.isWhitespace`, which also takes U+0085 and leaves out U+001C to U+001F.
  public static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    JavaText.isKotlinWhitespace(scalar)
  }

  /// Kotlin's `String.isBlank()`: empty, or whitespace only by `isWhitespace(_:)`.
  public static func isBlank(_ text: String) -> Bool {
    JavaText.isKotlinBlank(text)
  }

  /// Kotlin's `String.trim()`: `text` without its leading and trailing whitespace
  /// (`isWhitespace(_:)`).
  public static func trim(_ text: String) -> String {
    String(JavaText.kotlinTrim(text))
  }

  /// Kotlin's `String.lowercase()` on Android, `toLowerCase(Locale.ROOT)`: Unicode's lowercase
  /// mapping, with a final `Σ` written `ς` by the rule libcore's `CaseMapper` or ICU applies to the
  /// string (`JavaText.kotlinLowercase`), where Swift's `lowercased()` always writes `σ`.
  public static func lowercase(_ text: String) -> String {
    JavaText.kotlinLowercase(text)
  }

  /// Kotlin's `String.take(count)`: the first `count` UTF-16 code units of `text`, as Android's
  /// `String.length` counts. A cut that would split a surrogate pair drops its first half too,
  /// where Kotlin keeps a lone surrogate, which a Swift string cannot hold.
  public static func prefix(_ text: String, utf16Units count: Int) -> String {
    guard text.utf16.count > count else { return text }
    var result = String.UnicodeScalarView()
    var units = 0
    for scalar in text.unicodeScalars {
      units += scalar.utf16.count
      guard units <= count else { break }
      result.append(scalar)
    }
    return String(result)
  }

  /// `text` without U+0000: `MessageText.withoutNul`, the rule every outgoing text leaves under,
  /// which is `WireLimits.withoutNul` here.
  public static func withoutNul(_ text: String) -> String {
    WireLimits.withoutNul(text)
  }

  /// Kotlin's `String.toLong()`, `java.lang.Long.parseLong(text)`: an optional `+` or `-`, then at
  /// least one decimal digit of any script (`Character.digit`, so `١٢` reads as 12), within the
  /// `Long` range; nil where Android throws `NumberFormatException`, whitespace included.
  public static func parseLong(_ text: String) -> Int64? {
    JavaText.parseLong(Array(text.utf16)[...], radix: 10)
  }

  /// Kotlin's `String.toInt()`, `Integer.parseInt(text)`: as `parseLong(_:)` within the `Int`
  /// range.
  public static func parseInt(_ text: String) -> Int32? {
    JavaText.parseInt(Array(text.utf16)[...], radix: 10)
  }
}
