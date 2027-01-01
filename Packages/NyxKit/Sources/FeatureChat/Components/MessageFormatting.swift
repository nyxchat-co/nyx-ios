import Foundation
import NyxL10n

/// The grouping key `formatMessageDate` gives a message of today: `TODAY_KEY`. It is a key, not
/// copy: `DateSeparator` swaps it for a localized label before anything is drawn.
let todayKey = "__today__"

/// The grouping key `formatMessageDate` gives a message of yesterday: `YESTERDAY_KEY`.
let yesterdayKey = "__yesterday__"

/// The time of a message as its bubble shows it: hours and minutes on a 24 hour clock,
/// `SimpleDateFormat("HH:mm", Locale.getDefault())` in the device's time zone.
func formatMessageTime(
  _ timestamp: Int64, locale: Locale = L10n.locale, timeZone: TimeZone = .current
) -> String {
  let formatter = DateFormatter()
  formatter.locale = locale
  formatter.timeZone = timeZone
  formatter.dateFormat = "HH:mm"
  return formatter.string(from: date(of: timestamp))
}

/// The date a message is grouped under: `todayKey` and `yesterdayKey` for the two relative days in
/// the device's calendar, otherwise the day and month in the order and punctuation of `locale`, with
/// the year when it is not this one, so the same day of two years reads as two days.
func formatMessageDate(
  _ timestamp: Int64, now: Date = Date(), locale: Locale = L10n.locale,
  timeZone: TimeZone = .current
) -> String {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = timeZone
  let date = date(of: timestamp)
  if calendar.isDate(date, inSameDayAs: now) { return todayKey }
  if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
    calendar.isDate(date, inSameDayAs: yesterday)
  {
    return yesterdayKey
  }
  let formatter = DateFormatter()
  // The Gregorian of the years compared below, whatever the language counts in
  formatter.calendar = calendar
  formatter.locale = inAppScript(locale)
  formatter.timeZone = timeZone
  let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
  formatter.setLocalizedDateFormatFromTemplate(sameYear ? "dMMM" : "dMMMy")
  return formatter.string(from: date)
}

/// The label a date separator shows for a key of `formatMessageDate`: the localized relative day,
/// or the formatted date itself.
func dateSeparatorLabel(_ date: String) -> String {
  switch date {
  case todayKey: L10n.string(.chatDateToday)
  case yesterdayKey: L10n.string(.chatDateYesterday)
  default: date
  }
}

private func date(of timestamp: Int64) -> Date {
  Date(timeIntervalSince1970: TimeInterval(timestamp) / 1_000)
}
