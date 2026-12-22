import Foundation
import NyxDomain
import Testing

@testable import FeatureChat

/// The line under a note with a reminder.
@Suite
struct ReminderTextTests {
  private static let zone = TimeZone(identifier: "Europe/Belgrade") ?? .gmt
  private static let locale = Locale(identifier: "en_GB")

  private static func millis(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Int64 {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)
    return Int64((calendar.date(from: parts) ?? .distantPast).timeIntervalSince1970 * 1_000)
  }

  /// Monday 14 December 2026, 10:00.
  private static let now = millis(14, 10)

  @Test(
    "should say today and tomorrow in words, a short weekday within the week and the date after it",
    arguments: [
      (millis(14, 14, 30), "Today 14:30"),
      (millis(15, 9), "Tomorrow 09:00"),
      (millis(16, 9), "Wed 09:00"),
      (millis(20, 9), "Sun 09:00"),
      (millis(21, 9), "21 Dec 2026 09:00"),
    ])
  func words(at: Int64, expected: String) {
    let line = ReminderText.line(
      for: NoteReminder(at: at, repeats: .none), now: Self.now, timeZone: Self.zone,
      locale: Self.locale)

    #expect(line == expected)
  }

  @Test("should say when a repeating reminder next fires, and nothing for one that has fired")
  func repeating() {
    let daily = NoteReminder(at: Self.millis(10, 9), repeats: .daily)
    let fired = NoteReminder(at: Self.millis(10, 9), repeats: .none)

    #expect(
      ReminderText.line(for: daily, now: Self.now, timeZone: Self.zone, locale: Self.locale)
        == "Tomorrow 09:00")
    #expect(
      ReminderText.line(for: fired, now: Self.now, timeZone: Self.zone, locale: Self.locale) == nil)
  }
}
