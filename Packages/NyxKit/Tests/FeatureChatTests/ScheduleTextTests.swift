import Foundation
import Testing

@testable import FeatureChat

/// The words of a scheduled send: nyx-android's `ScheduleTextTest`, and the two steps of the time
/// sheet that are arithmetic on the calendar.
@Suite
struct ScheduleTextTests {
  private static let zone = TimeZone(identifier: "Europe/Belgrade") ?? .gmt
  private static let locale = Locale(identifier: "en_GB")

  private static var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
  }

  private static func millis(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Int64 {
    let parts = DateComponents(
      year: 2026, month: month, day: day, hour: hour, minute: minute)
    return Int64((calendar.date(from: parts) ?? .distantPast).timeIntervalSince1970 * 1_000)
  }

  /// Monday 14 December 2026, 10:00.
  private static let now = millis(14, 10)

  @Test(
    "should read a time as today, tomorrow, a weekday or a date by its day on the calendar",
    arguments: [
      (millis(14, 17), ScheduledMoment.today(time: "17:00")),
      // The day changes at midnight, not 24 hours on
      (millis(14, 23, 59), .today(time: "23:59")),
      (millis(15, 0, 5), .tomorrow(time: "00:05")),
      (millis(16, 8), .day("Wednesday", time: "08:00")),
      (millis(20, 8), .day("Sunday", time: "08:00")),
      (millis(21, 8), .day("21 Dec 2026", time: "08:00")),
    ])
  func readsTheDay(at: Int64, expected: ScheduledMoment) {
    #expect(
      ScheduledMoment.of(at, now: Self.now, timeZone: Self.zone, locale: Self.locale) == expected)
  }

  @Test("should word a moment from the app's own strings")
  func wordsAMoment() {
    #expect(ScheduledMoment.today(time: "17:00").sendsAtText == "Sends today at 17:00")
    #expect(ScheduledMoment.tomorrow(time: "08:00").sendsAtText == "Sends tomorrow at 08:00")
    #expect(ScheduledMoment.day("Monday", time: "08:00").sendsAtText == "Sends Monday at 08:00")
  }

  @Test(
    "should open the time step on the next full hour today and on 8:00 any other day",
    arguments: [
      (millis(14, 9, 30), millis(14, 10)),
      (millis(14, 9), millis(14, 10)),
      (millis(15, 9, 30), millis(15, 8)),
    ])
  func timeStepStart(day: Int64, expected: Int64) {
    let start = ScheduleTimeSheet.timeStepStart(
      day: Date(timeIntervalSince1970: Double(day) / 1_000),
      now: Date(timeIntervalSince1970: Double(Self.millis(14, 9, 30)) / 1_000),
      calendar: Self.calendar)

    #expect(Int64(start.timeIntervalSince1970 * 1_000) == expected)
  }

  @Test("should join the picked day and the picked time of day")
  func joinsDayAndTime() {
    let day = Date(timeIntervalSince1970: Double(Self.millis(18, 3)) / 1_000)
    let time = Date(timeIntervalSince1970: Double(Self.millis(14, 17, 45)) / 1_000)

    #expect(
      ScheduleTimeSheet.moment(day: day, time: time, calendar: Self.calendar)
        == Self.millis(18, 17, 45))
  }
}
