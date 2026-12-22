import Foundation
import NyxL10n

/// When a scheduled message goes, as the words of the screen choose them: today and tomorrow are
/// words of the app's own strings, the days after them a weekday name, and anything further a
/// date. `time` is the time of day in the locale's own style.
enum ScheduledMoment: Equatable {
  case today(time: String)
  case tomorrow(time: String)
  /// `day` is a weekday name with a capital, or a localized date a week or more away.
  case day(String, time: String)

  var time: String {
    switch self {
    case .today(let time), .tomorrow(let time), .day(_, let time): time
    }
  }

  /// `at` (epoch millis) read on the calendar of `timeZone` against `now`: nyx-android's
  /// `scheduledMoment`. The locale is made script-explicit (`inAppScript`), and a weekday is the
  /// standalone form with its first letter titlecased, as the floating date's.
  static func of(
    _ at: Int64, now: Int64, timeZone: TimeZone = .current, locale: Locale = L10n.locale
  ) -> ScheduledMoment {
    let language = inAppScript(locale)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let moment = Date(timeIntervalSince1970: Double(at) / 1_000)
    let clock = DateFormatter()
    clock.locale = language
    clock.timeZone = timeZone
    clock.dateStyle = .none
    clock.timeStyle = .short
    let time = clock.string(from: moment)

    let day = calendar.startOfDay(for: moment)
    let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(now) / 1_000))
    switch calendar.dateComponents([.day], from: today, to: day).day ?? 0 {
    case 0: return .today(time: time)
    case 1: return .tomorrow(time: time)
    case 2...6:
      let weekday = DateFormatter()
      weekday.locale = language
      weekday.timeZone = timeZone
      weekday.dateFormat = "cccc"
      return .day(titlecased(first: weekday.string(from: day), in: language), time: time)
    default:
      let date = DateFormatter()
      date.locale = language
      date.timeZone = timeZone
      date.dateStyle = .medium
      date.timeStyle = .none
      return .day(date.string(from: day), time: time)
    }
  }

  /// "Sends today at 17:00", "Sends tomorrow at 08:00", "Sends Monday at 08:00".
  var sendsAtText: String {
    switch self {
    case .today(let time): L10n.string(.scheduleSendsToday, time)
    case .tomorrow(let time): L10n.string(.scheduleSendsTomorrow, time)
    case .day(let day, let time): L10n.string(.scheduleSendsDay, day, time)
    }
  }
}
