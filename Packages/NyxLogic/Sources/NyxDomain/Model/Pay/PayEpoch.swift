import Foundation

/// A UTC calendar month, the unit a batch of payment tokens is issued and spent for
/// (`docs/protocols/pay.md`, "Epoch"). Written `YYYY-MM`.
public struct PayEpoch: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let year: Int
  public let month: Int

  /// Tokens of an epoch are issued and accepted from this long before it starts.
  public static let earlyMillis: Int64 = 7 * 24 * 3_600_000

  public init?(year: Int, month: Int) {
    guard (2000...9999).contains(year), (1...12).contains(month) else { return nil }
    self.year = year
    self.month = month
  }

  /// The epoch written as `YYYY-MM`, or nil for any other text.
  public init?(id: String) {
    let parts = id.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
      let year = Int(parts[0]), let month = Int(parts[1])
    else { return nil }
    self.init(year: year, month: month)
  }

  /// The month `unixMillis` falls in, in UTC.
  public init(unixMillis: Int64) {
    let parts = Self.calendar.dateComponents(
      [.year, .month], from: Date(timeIntervalSince1970: Double(unixMillis) / 1000))
    self.year = parts.year ?? 2000
    self.month = parts.month ?? 1
  }

  public var id: String { String(format: "%04d-%02d", year, month) }

  public var description: String { id }

  /// The month after this one.
  public var next: PayEpoch {
    month == 12
      ? PayEpoch(year: year + 1, month: 1) ?? self : PayEpoch(year: year, month: month + 1) ?? self
  }

  /// The month before this one.
  public var previous: PayEpoch {
    month == 1
      ? PayEpoch(year: year - 1, month: 12) ?? self
      : PayEpoch(year: year, month: month - 1) ?? self
  }

  /// The first instant of the month, in Unix milliseconds.
  public var startMillis: Int64 {
    let date =
      Self.calendar.date(
        from: DateComponents(year: year, month: month, day: 1)) ?? Date(timeIntervalSince1970: 0)
    return Int64(date.timeIntervalSince1970 * 1000)
  }

  /// Whether tokens of this epoch may be issued and spent at `now`: from 7 days before it starts,
  /// until the month ends.
  public func isOpen(at now: Int64) -> Bool {
    now >= startMillis - Self.earlyMillis && now < next.startMillis
  }

  public static func < (lhs: PayEpoch, rhs: PayEpoch) -> Bool {
    (lhs.year, lhs.month) < (rhs.year, rhs.month)
  }

  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    return calendar
  }()

  /// The first instant of the UTC day written `YYYY-MM-DD`, in Unix milliseconds, or nil.
  public static func startOfDay(_ text: String) -> Int64? {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
      let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
      let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
      calendar.dateComponents([.month, .day], from: date).month == month
    else { return nil }
    return Int64(date.timeIntervalSince1970 * 1000)
  }
}
