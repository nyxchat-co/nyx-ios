import Foundation

/// How often a store plan bills.
public enum SubscriptionBilling: Sendable, Hashable {
  case monthly
  case yearly
}

/// The one date the Subscription section shows, as a UTC calendar day.
public struct SubscriptionDate: Sendable, Hashable {
  public enum Kind: Sendable, Hashable {
    case renewsOn
    case endsOn
    case validUntil
    case endedOn
  }

  public let kind: Kind
  /// Midnight UTC of the day, shown as that calendar day in every zone.
  public let day: Date
  /// Whole days from today to `day`, only when the end is within a month.
  public let daysLeft: Int?

  public init(kind: Kind, day: Date, daysLeft: Int? = nil) {
    self.kind = kind
    self.day = day
    self.daysLeft = daysLeft
  }
}

/// The rule for the date of the Subscription section. The dates are for display only: they never
/// decide a tier or a send.
public enum SubscriptionDates {
  /// The longest time to the end that is told as "N days left".
  static let daysLeftWithin = 30

  /// The issuer's date for a code that never ends. It is never shown or kept as a date.
  public static let lifetimeDay = "9999-12-31"

  /// `lastPaid` is the last paid day of a store plan, from the store. `paidThrough` is the first day
  /// the issuer does not cover, from its answer to a code.
  public static func date(
    plan: SubscriptionPlan?, tier: SubscriptionTier, autoRenews: Bool?, entitled: Bool,
    hasBatch: Bool, lastPaid: Date?, paidThrough: Date?, now: Date
  ) -> SubscriptionDate? {
    let monthEnd = hasBatch ? lastDayOfMonth(now) : nil
    let issuerLast = paidThrough.map { utc.date(byAdding: .day, value: -1, to: $0) ?? $0 }
    if tier == .ended {
      guard let ended = (lastPaid ?? issuerLast).map(day), ended < day(now) else { return nil }
      return SubscriptionDate(kind: .endedOn, day: ended)
    }
    switch plan {
    case nil, .familyMember, .lifetime:
      return nil
    case .activation:
      guard let end = latest(issuerLast, monthEnd) else { return nil }
      return counted(.validUntil, end, now: now)
    case .monthly, .yearly, .family:
      guard entitled else { return counted(.endsOn, lastDayOfMonth(now), now: now) }
      if autoRenews == true {
        return lastPaid.map { counted(.renewsOn, $0, now: now) }
      }
      guard let end = latest(lastPaid, monthEnd) else { return nil }
      return counted(.endsOn, end, now: now)
    }
  }

  /// The UTC calendar day of an issuer date, "YYYY-MM-DD"; nil for anything else.
  public static func parse(_ text: String) -> Date? {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
      let year = Int(parts[0]), let month = Int(parts[1]), let dayOfMonth = Int(parts[2])
    else { return nil }
    let components = DateComponents(
      calendar: utc, timeZone: utc.timeZone, year: year, month: month, day: dayOfMonth)
    guard let date = utc.date(from: components), Self.text(date) == text else { return nil }
    return date
  }

  /// The issuer's text of a day, which sorts as the day does.
  public static func text(_ day: Date) -> String {
    let c = utc.dateComponents([.year, .month, .day], from: day)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return calendar
  }()

  private static func day(_ date: Date) -> Date { utc.startOfDay(for: date) }

  private static func latest(_ a: Date?, _ b: Date?) -> Date? {
    switch (a, b) {
    case (let a?, let b?): max(a, b)
    default: a ?? b
    }
  }

  private static func lastDayOfMonth(_ now: Date) -> Date {
    let start = utc.dateInterval(of: .month, for: now)?.start ?? day(now)
    let next = utc.date(byAdding: .month, value: 1, to: start) ?? start
    return utc.date(byAdding: .day, value: -1, to: next) ?? start
  }

  private static func counted(_ kind: SubscriptionDate.Kind, _ end: Date, now: Date)
    -> SubscriptionDate
  {
    let end = day(end)
    let left = utc.dateComponents([.day], from: day(now), to: end).day ?? -1
    return SubscriptionDate(
      kind: kind, day: end, daysLeft: (0...daysLeftWithin).contains(left) ? left : nil)
  }
}
