import Foundation
import Testing

@testable import NyxDomain

@Suite
struct ReminderRulesTests {
  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Belgrade")!
    return calendar
  }()

  private static func millis(
    _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9, _ minute: Int = 0
  )
    -> Int64
  {
    let date = calendar.date(
      from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    return Int64(date.timeIntervalSince1970 * 1_000)
  }

  @Test(
    "the picker starts on the next full hour today, else on 9:00 tomorrow",
    arguments: [
      (millis(2026, 12, 7, 13, 20), millis(2026, 12, 7, 14, 0)),
      (millis(2026, 12, 7, 14, 0), millis(2026, 12, 7, 15, 0)),
      (millis(2026, 12, 7, 22, 59), millis(2026, 12, 7, 23, 0)),
      (millis(2026, 12, 7, 23, 0), millis(2026, 12, 8, 9, 0)),
      (millis(2026, 12, 31, 23, 40), millis(2027, 1, 1, 9, 0)),
    ])
  func defaultTime(now: Int64, expected: Int64) {
    #expect(ReminderRules.defaultTime(now: now, calendar: Self.calendar) == expected)
  }

  @Test("a time that is not ahead is refused")
  func pastTime() {
    #expect(!ReminderRules.isAcceptable(at: 1_000, now: 1_000))
    #expect(!ReminderRules.isAcceptable(at: 999, now: 1_000))
    #expect(ReminderRules.isAcceptable(at: 1_001, now: 1_000))
  }

  @Test(
    "the next fire rolls forward from the first time, and a one-time reminder has none after it",
    arguments: [
      // not yet fired: its own time
      (
        ReminderRepeat.none, millis(2026, 12, 10), millis(2026, 12, 7),
        Int64?.some(millis(2026, 12, 10))
      ),
      (.daily, millis(2026, 12, 10), millis(2026, 12, 7), millis(2026, 12, 10)),
      // fired and gone
      (.none, millis(2026, 12, 1), millis(2026, 12, 7), Int64?.none),
      // daily and weekly step from the first time
      (.daily, millis(2026, 12, 1), millis(2026, 12, 7, 8), millis(2026, 12, 7)),
      (.daily, millis(2026, 12, 1), millis(2026, 12, 7, 9), millis(2026, 12, 8)),
      (.weekly, millis(2026, 12, 1), millis(2026, 12, 7), millis(2026, 12, 8)),
      (.weekly, millis(2026, 12, 1), millis(2026, 12, 8, 9), millis(2026, 12, 15)),
      // wall-clock time holds across the end of daylight saving time
      (.daily, millis(2026, 10, 20), millis(2026, 10, 26, 10), millis(2026, 10, 27)),
      (.monthly, millis(2026, 11, 7), millis(2026, 12, 7, 9), millis(2027, 1, 7)),
    ])
  func nextFire(repeats: ReminderRepeat, at: Int64, now: Int64, expected: Int64?) {
    let reminder = NoteReminder(at: at, repeats: repeats)
    #expect(ReminderRules.nextFire(of: reminder, after: now, calendar: Self.calendar) == expected)
  }

  @Test(
    "a monthly reminder on the 29th to 31st falls back to the last day of a short month and returns",
    arguments: [
      (millis(2026, 12, 31), millis(2027, 1, 20), millis(2027, 1, 31)),
      (millis(2026, 12, 31), millis(2027, 2, 1), millis(2027, 2, 28)),
      (millis(2026, 12, 31), millis(2027, 3, 1), millis(2027, 3, 31)),
      (millis(2027, 1, 30), millis(2027, 2, 1), millis(2027, 2, 28)),
      (millis(2027, 1, 31), millis(2028, 2, 1), millis(2028, 2, 29)),
      (millis(2027, 1, 31), millis(2027, 4, 1), millis(2027, 4, 30)),
    ])
  func monthClamp(at: Int64, now: Int64, expected: Int64) {
    let reminder = NoteReminder(at: at, repeats: .monthly)
    #expect(ReminderRules.nextFire(of: reminder, after: now, calendar: Self.calendar) == expected)
  }

  @Test(
    "the system repeats only a reminder whose first fire is within one repetition, and a monthly one only on a day every month has",
    arguments: [
      (
        ReminderRepeat.none, millis(2026, 12, 10),
        ReminderPlan(fireAt: millis(2026, 12, 10), repeats: .none)
      ),
      (.daily, millis(2026, 12, 8), ReminderPlan(fireAt: millis(2026, 12, 8), repeats: .daily)),
      (.daily, millis(2026, 12, 20), ReminderPlan(fireAt: millis(2026, 12, 20), repeats: .none)),
      (.weekly, millis(2026, 12, 14), ReminderPlan(fireAt: millis(2026, 12, 14), repeats: .weekly)),
      (.weekly, millis(2026, 12, 25), ReminderPlan(fireAt: millis(2026, 12, 25), repeats: .none)),
      (
        .monthly, millis(2026, 12, 28),
        ReminderPlan(fireAt: millis(2026, 12, 28), repeats: .monthly)
      ),
      (.monthly, millis(2026, 12, 31), ReminderPlan(fireAt: millis(2026, 12, 31), repeats: .none)),
      (.monthly, millis(2027, 3, 7), ReminderPlan(fireAt: millis(2027, 3, 7), repeats: .none)),
    ])
  func plan(repeats: ReminderRepeat, at: Int64, expected: ReminderPlan) {
    let now = Self.millis(2026, 12, 7, 12)
    let plan = ReminderRules.plan(
      for: NoteReminder(at: at, repeats: repeats), now: now, calendar: Self.calendar)
    #expect(plan == expected)
  }

  @Test("a one-time reminder that has fired has no plan")
  func firedHasNoPlan() {
    let reminder = NoteReminder(at: Self.millis(2026, 12, 1), repeats: .none)
    #expect(
      ReminderRules.plan(for: reminder, now: Self.millis(2026, 12, 7), calendar: Self.calendar)
        == nil)
  }
}
