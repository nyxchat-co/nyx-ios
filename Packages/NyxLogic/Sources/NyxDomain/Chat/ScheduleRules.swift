import Foundation

/// What a scheduled send may be, and when: nyx-android's `ScheduleRules`. One definition for the
/// composer's sheet, which offers the presets, the use cases, which refuse a time in the past, and
/// the tests.
///
/// Only a direct chat or a group takes a scheduled message: a whistle thread has the
/// organisation's record to keep, and the note to self sends nothing. The chat must be active, as
/// for any message that leaves.
public enum ScheduleRules {
  /// "Later today" is this far ahead, rounded up to the next full hour.
  public static let laterTodayAheadHours = 3

  /// "Tomorrow morning" is this hour of tomorrow, on the calendar of the device's zone.
  public static let tomorrowMorningHour = 8

  /// Whether `conversation` takes a scheduled message: an active direct chat or group.
  public static func takes(_ conversation: Conversation?) -> Bool {
    guard let conversation, conversation.status == .active else { return false }
    return conversation.type == .direct || conversation.type == .group
  }

  /// Whether `at` is a time a message can be scheduled for at `now`: strictly in the future.
  public static func isAcceptable(at: Int64, now: Int64) -> Bool { at > now }

  /// "Later today": `laterTodayAheadHours` after `now`, rounded up to the next full hour, on
  /// `calendar`; nil when that is no longer today, so the preset is not offered late in the
  /// evening, where it would be tomorrow's.
  public static func laterToday(now: Int64, calendar: Calendar = .current) -> Int64? {
    let start = Date(timeIntervalSince1970: Double(now) / 1_000)
    guard
      let ahead = calendar.date(byAdding: .hour, value: laterTodayAheadHours, to: start),
      let hour = calendar.dateInterval(of: .hour, for: ahead)?.start
    else { return nil }
    // Rounded up: a time past the hour moves to the next one
    let target = hour < ahead ? calendar.date(byAdding: .hour, value: 1, to: hour) : hour
    guard let target, calendar.isDate(target, inSameDayAs: start) else { return nil }
    return Int64((target.timeIntervalSince1970 * 1_000).rounded())
  }

  /// "Tomorrow morning": `tomorrowMorningHour`:00 of the day after `now`'s, on `calendar`.
  public static func tomorrowMorning(now: Int64, calendar: Calendar = .current) -> Int64? {
    let start = Date(timeIntervalSince1970: Double(now) / 1_000)
    guard
      let tomorrow = calendar.date(byAdding: .day, value: 1, to: start),
      let morning = calendar.date(
        bySettingHour: tomorrowMorningHour, minute: 0, second: 0, of: tomorrow)
    else { return nil }
    return Int64((morning.timeIntervalSince1970 * 1_000).rounded())
  }
}
