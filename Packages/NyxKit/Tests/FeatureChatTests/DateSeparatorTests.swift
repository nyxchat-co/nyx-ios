import Foundation
import Testing

@testable import FeatureChat

struct DateSeparatorTests {
  /// Thursday 31 December 2026, 12:00 UTC.
  private static let now = Date(timeIntervalSince1970: 1_798_718_400)

  @Test(
    "a date separator takes the order and punctuation of the language, and names another year",
    arguments: [
      ("en", Int64(1_796_083_200_000), "Dec 1"),
      ("de", 1_796_083_200_000, "1. Dez."),
      ("ja", 1_796_083_200_000, "12月1日"),
      ("de", 1_764_547_200_000, "1. Dez. 2025"),
      ("ja", 1_764_547_200_000, "2025年12月1日"),
      // Persian in its own digits, in the Gregorian calendar the year is compared in
      ("fa", 1_796_083_200_000, "۱ دسامبر"),
      ("fa", 1_764_547_200_000, "۱ دسامبر ۲۰۲۵"),
    ])
  func order(language: String, timestamp: Int64, expected: String) throws {
    let utc = try #require(TimeZone(identifier: "UTC"))

    #expect(
      formatMessageDate(
        timestamp, now: Self.now, locale: Locale(identifier: language), timeZone: utc) == expected)
  }
}
