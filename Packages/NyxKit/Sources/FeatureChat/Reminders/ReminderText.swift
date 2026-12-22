import Foundation
import NyxDomain
import NyxL10n

/// What the line under a note says of its reminder: "Today 14:30", "Tomorrow 09:00", a short
/// weekday and the time within the week, and the date and the time after that.
enum ReminderText {
  /// The next time `reminder` fires after `now` (epoch millis), nil for a reminder that has fired.
  static func line(
    for reminder: NoteReminder, now: Int64, timeZone: TimeZone = .current,
    locale: Locale = L10n.locale
  ) -> String? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    guard let at = ReminderRules.nextFire(of: reminder, after: now, calendar: calendar) else {
      return nil
    }
    let language = inAppScript(locale)
    let moment = Date(timeIntervalSince1970: Double(at) / 1_000)

    let clock = DateFormatter()
    clock.locale = language
    clock.timeZone = timeZone
    clock.dateStyle = .none
    clock.timeStyle = .short
    let time = clock.string(from: moment)

    let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(now) / 1_000))
    let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: moment))
    switch days.day ?? 0 {
    case 0: return L10n.string(.noteReminderToday, time)
    case 1: return L10n.string(.noteReminderTomorrow, time)
    case 2...6:
      let weekday = DateFormatter()
      weekday.locale = language
      weekday.timeZone = timeZone
      weekday.setLocalizedDateFormatFromTemplate("EEE")
      return L10n.string(.noteReminderDay, weekday.string(from: moment), time)
    default:
      let date = DateFormatter()
      date.locale = language
      date.timeZone = timeZone
      date.dateStyle = .medium
      date.timeStyle = .none
      return L10n.string(.noteReminderDay, date.string(from: moment), time)
    }
  }
}
