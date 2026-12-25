/// Makes a name that came from another person safe to put on screen: no control, format, line or
/// paragraph separator characters (the bidi overrides U+202A to U+202E and the isolates U+2066 to
/// U+2069 are format characters, Cf), whitespace collapsed to single spaces, and at most
/// `maxCodePoints` code points, never cutting a surrogate pair in two. The port of nyx-android's
/// `utils/DisplayNameSanitizer`.
///
/// The result may be empty; the caller decides what a blank name means.
public enum DisplayNameSanitizer {
  public static let maxCodePoints = 64

  public static func sanitize(_ raw: String, limit: Int = maxCodePoints) -> String {
    var out = String.UnicodeScalarView()
    var pendingSpace = false
    var count = 0
    for scalar in raw.unicodeScalars {
      if count >= limit { break }
      if isStripped(scalar) { continue }
      if AndroidText.isWhitespace(scalar) {
        pendingSpace = !out.isEmpty
        continue
      }
      if pendingSpace {
        out.append(" ")
        count += 1
        pendingSpace = false
        if count >= limit { break }
      }
      out.append(scalar)
      count += 1
    }
    return String(out)
  }

  /// `name` cut to `maxCodePoints` code points and otherwise as it came.
  public static func cut(_ name: String) -> String {
    String(name.unicodeScalars.prefix(maxCodePoints))
  }

  private static func isStripped(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator: true
    default: false
    }
  }
}
