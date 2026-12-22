import Foundation

/// How a reminder comes round again. The raw values are the wire names of the backup.
public enum ReminderRepeat: String, Sendable, Hashable, CaseIterable {
  case none
  case daily
  case weekly
  case monthly

  /// The calendar unit one repetition steps by, nil for a reminder that does not repeat.
  var unit: Calendar.Component? {
    switch self {
    case .none: nil
    case .daily: .day
    case .weekly: .weekOfYear
    case .monthly: .month
    }
  }
}

/// A reminder on a note: the first time it fires, epoch millis, and how it repeats from there.
public struct NoteReminder: Sendable, Hashable {
  public var at: Int64
  public var repeats: ReminderRepeat

  public init(at: Int64, repeats: ReminderRepeat) {
    self.at = at
    self.repeats = repeats
  }
}

/// How the system is asked to fire a reminder: at `fireAt`, and from there on every `repeats`
/// when that is not `none`.
public struct ReminderPlan: Sendable, Hashable {
  public var fireAt: Int64
  public var repeats: ReminderRepeat

  public init(fireAt: Int64, repeats: ReminderRepeat) {
    self.fireAt = fireAt
    self.repeats = repeats
  }
}

/// The dates of a reminder: where the picker starts, what it accepts, when a repeating reminder
/// fires next and how the system is asked to fire it.
public enum ReminderRules {
  /// The hour of tomorrow a reminder starts on when the next full hour is no longer today.
  public static let fallbackHour = 9

  /// The most reminders the system is asked to hold: a share of the 64 pending notifications an
  /// app may have, which the backup reminder takes one of.
  public static let maxScheduled = 48

  /// How long after a reminder's time a pass leaves it to the system, which fires it then, and
  /// the timer of the app waits past it: a pass at the very moment would take the notification
  /// or re-set it under the system's hands. Millis.
  public static let fireGrace: Int64 = 60_000

  /// How many occurrences after the next one a repeating reminder is set for as one-time
  /// notifications, where the system cannot repeat it itself.
  public static let followingOccurrences = 6

  /// Whether `message` can be given a reminder: a live note of the Note to self chat.
  public static func canRemind(_ message: Message, in conversation: Conversation?) -> Bool {
    conversation?.type == .noteToSelf && !message.isDeleted && message.status != .scheduled
  }

  /// Whether `at` is a time a reminder can be set for at `now`: strictly in the future.
  public static func isAcceptable(at: Int64, now: Int64) -> Bool { at > now }

  /// Where the picker starts: the next full hour today, else `fallbackHour` tomorrow.
  public static func defaultTime(now: Int64, calendar: Calendar = .current) -> Int64 {
    let moment = date(now)
    if let hour = calendar.dateInterval(of: .hour, for: moment)?.start,
      let next = calendar.date(byAdding: .hour, value: 1, to: hour),
      calendar.isDate(next, inSameDayAs: moment)
    {
      return millis(next)
    }
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: moment) ?? moment
    let morning = calendar.date(bySettingHour: fallbackHour, minute: 0, second: 0, of: tomorrow)
    return millis(morning ?? tomorrow)
  }

  /// The first time `reminder` fires after `now`: its own time while that is ahead, else the next
  /// repetition, counted from its time so a monthly one set on the 31st is back on the 31st after
  /// a short month. Nil for a reminder that does not repeat and has passed.
  public static func nextFire(
    of reminder: NoteReminder, after now: Int64, calendar: Calendar = .current
  ) -> Int64? {
    if reminder.at > now { return reminder.at }
    guard let unit = reminder.repeats.unit else { return nil }
    let anchor = date(reminder.at)
    let elapsed = calendar.dateComponents([unit], from: anchor, to: date(now))
    var step = max(1, (elapsed.value(for: unit) ?? 0) - 1)
    while let candidate = calendar.date(byAdding: unit, value: step, to: anchor) {
      if millis(candidate) > now { return millis(candidate) }
      step += 1
    }
    return nil
  }

  /// How the system is asked to fire `reminder`, nil when it never fires again. A repeating
  /// request counts from its first fire, so it is made only when that is within one repetition
  /// of `now`, and a monthly one only for a day every month has: the others are one-shot, set
  /// again each time the app runs.
  public static func plan(
    for reminder: NoteReminder, now: Int64, calendar: Calendar = .current
  ) -> ReminderPlan? {
    guard let next = nextFire(of: reminder, after: now, calendar: calendar) else { return nil }
    guard let unit = reminder.repeats.unit,
      let horizon = calendar.date(byAdding: unit, value: 1, to: date(now)),
      date(next) <= horizon
    else { return ReminderPlan(fireAt: next, repeats: .none) }
    let everyMonthHasTheDay =
      reminder.repeats != .monthly || calendar.component(.day, from: date(reminder.at)) <= 28
    return ReminderPlan(fireAt: next, repeats: everyMonthHasTheDay ? reminder.repeats : .none)
  }

  private static func date(_ millis: Int64) -> Date {
    Date(timeIntervalSince1970: Double(millis) / 1_000)
  }

  private static func millis(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1_000).rounded())
  }
}
