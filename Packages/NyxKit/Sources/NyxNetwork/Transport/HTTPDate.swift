import Foundation

/// An HTTP date header read as OkHttp's `Headers.getDate` reads it: the port of what nyx-android's
/// `WebSocketManager.onOpen` takes from the upgrade reply's `Date`.
///
/// The three formats HTTP allows are read, in OkHttp's order: RFC 1123 (`Sun, 06 Nov 1994 08:49:37
/// GMT`), RFC 850 (`Sunday, 06-Nov-94 08:49:37 GMT`) and ANSI C's `asctime` (`Sun Nov  6 08:49:37
/// 1994`). Any other text reads as nil, as does a date a formatter refuses.
enum HTTPDate {
  private static let formats = [
    "EEE, dd MMM yyyy HH:mm:ss zzz",
    "EEEE, dd-MMM-yy HH:mm:ss zzz",
    "EEE MMM d HH:mm:ss yyyy",
  ]

  /// `text` in unix milliseconds, or nil when it is none of the three formats.
  static func millis(_ text: String?) -> Int64? {
    guard let text else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    for format in formats {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(identifier: "GMT")
      formatter.dateFormat = format
      formatter.isLenient = false
      if let date = formatter.date(from: trimmed) {
        return Int64((date.timeIntervalSince1970 * 1_000).rounded())
      }
    }
    return nil
  }
}
