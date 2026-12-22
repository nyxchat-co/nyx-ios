import Foundation
import NyxDomain
import NyxL10n
import NyxProtocol

/// How the directory verified an organisation (`docs/protocols/whistles.md`, "Signed directory",
/// `verification.method`).
///
/// The directory publishes the method as free text. The screen shows a sentence per known method
/// instead, so the reader sees what the check meant rather than the directory's own vocabulary.
public enum OrgVerificationMethod: String, Sendable, Hashable, CaseIterable {
  /// `manual`: the Nyx team onboarded and checked the organisation itself (Phase 1).
  case manual = "MANUAL"

  /// `did:web`: the organisation proved control of its own web domain (Phase 2).
  case didWeb = "DID_WEB"

  /// Any method this version does not recognise. Its label states only what always holds: the
  /// entry comes from the signed Nyx directory.
  case other = "OTHER"

  /// The sentence the detail screen shows for this method: `labelRes()`.
  public var labelKey: L10nKey {
    switch self {
    case .manual: .whistlesDirectoryVerificationManual
    case .didWeb: .whistlesDirectoryVerificationDidWeb
    case .other: .whistlesDirectoryVerificationOther
    }
  }
}

/// A calendar day, with no time and no zone: the `java.time.LocalDate` the verification line
/// shows.
public struct OrgVerificationDay: Sendable, Hashable {
  public var year: Int
  public var month: Int
  public var day: Int

  public init(year: Int, month: Int, day: Int) {
    self.year = year
    self.month = month
    self.day = day
  }
}

private let methodManual = "manual"
private let methodDidWeb = "did:web"
private let methodDidWebUnderscore = "did_web"

/// Reads the directory's `verification.method`, case- and whitespace-insensitively:
/// `verificationMethodOf`.
///
/// - Returns: nil when the directory published no method, so the screen leaves the line out.
func verificationMethodOf(_ raw: String?) -> OrgVerificationMethod? {
  guard let raw else { return nil }
  let method = AndroidText.lowercase(KotlinText.trim(raw))
  guard !method.isEmpty else { return nil }
  if KotlinText.equals(method, methodManual) { return .manual }
  if KotlinText.equals(method, methodDidWeb) || KotlinText.equals(method, methodDidWebUnderscore) {
    return .didWeb
  }
  return .other
}

/// Reads the directory's `verification.verified_at` as a calendar day: `parseVerificationDate`.
///
/// The day is taken in the offset the directory published (UTC per spec) and kept there, so a
/// verification stamped 00:00Z reads as that same day on a device in the Americas. A plain
/// `yyyy-MM-dd` date is accepted as well. Both are read as `java.time` reads them,
/// `OffsetDateTime.parse` and then `LocalDate.parse` (`ISOTimestamp`).
///
/// - Returns: nil for a missing or unreadable value, so the screen hides the line rather than
///   printing whatever text the directory sent.
func parseVerificationDate(_ raw: String?) -> OrgVerificationDay? {
  guard let raw else { return nil }
  let value = KotlinText.trim(raw)
  guard !value.isEmpty else { return nil }
  return ISOTimestamp.offsetDateTimeDay(value) ?? ISOTimestamp.localDate(value)
}

/// A verification day as the reader's locale writes a medium-length date, without a time:
/// `formatVerificationDate`. The day is written in the Gregorian calendar whatever the locale's
/// own, as `java.time`'s ISO chronology writes it.
func formatVerificationDate(_ date: OrgVerificationDay, locale: Locale) -> String {
  var calendar = Calendar(identifier: .gregorian)
  let utc = TimeZone(identifier: "UTC") ?? .gmt
  calendar.timeZone = utc
  let components = DateComponents(year: date.year, month: date.month, day: date.day)
  guard let instant = calendar.date(from: components) else { return "" }
  // The locale's own medium date pattern, as `FormatStyle.MEDIUM` takes it, rather than a
  // skeleton: German writes "23.08.2026" there, not "23. Aug. 2026".
  let formatter = DateFormatter()
  formatter.locale = locale
  formatter.calendar = calendar
  formatter.timeZone = utc
  formatter.dateStyle = .medium
  formatter.timeStyle = .none
  return formatter.string(from: instant)
}

/// The two `java.time` readings `parseVerificationDate` tries, by their ISO formatters'
/// grammars, strictly resolved: `ISO_OFFSET_DATE_TIME` (`OffsetDateTime.parse`) and
/// `ISO_LOCAL_DATE` (`LocalDate.parse`).
enum ISOTimestamp {
  /// The day of an `ISO_OFFSET_DATE_TIME` text, in its own offset, or nil for any other text.
  ///
  /// `uuuu-MM-dd`, `T`, `HH:mm`, optionally `:ss` and a fraction of up to nine digits, then `Z` or
  /// an offset of at most 18 hours (`+HH`, `+HH:MM`, `+HHMM`, `+HH:MM:SS` or `+HHMMSS`), the
  /// letters in either case.
  static func offsetDateTimeDay(_ text: String) -> OrgVerificationDay? {
    var scanner = UnitScanner(text)
    guard let day = scanner.localDate(),
      scanner.take({ $0 == ascii("T") || $0 == ascii("t") }),
      let hour = scanner.digits(2), hour <= 23,
      scanner.take(ascii(":")),
      let minute = scanner.digits(2), minute <= 59
    else { return nil }
    if scanner.take(ascii(":")) {
      guard let second = scanner.digits(2), second <= 59 else { return nil }
      if scanner.take(ascii(".")) {
        var fraction = 0
        while fraction < 9, scanner.digits(1) != nil { fraction += 1 }
      }
    }
    guard scanner.offset(), scanner.isAtEnd else { return nil }
    return day
  }

  /// The day of an `ISO_LOCAL_DATE` text, or nil for any other text.
  static func localDate(_ text: String) -> OrgVerificationDay? {
    var scanner = UnitScanner(text)
    guard let day = scanner.localDate(), scanner.isAtEnd else { return nil }
    return day
  }

  fileprivate static func ascii(_ character: Unicode.Scalar) -> UInt16 {
    UInt16(character.value)
  }

  /// Days in `month` of `year`, in the proleptic Gregorian calendar `java.time` counts in.
  fileprivate static func daysIn(month: Int, year: Int) -> Int {
    switch month {
    case 2:
      let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
      return leap ? 29 : 28
    case 4, 6, 9, 11: return 30
    default: return 31
    }
  }
}

/// Reads a text's UTF-16 code units left to right, as a `java.time` parser walks its text.
private struct UnitScanner {
  private let units: [UInt16]
  private var position = 0

  init(_ text: String) {
    units = Array(text.utf16)
  }

  var isAtEnd: Bool { position == units.count }

  /// Steps over the next unit when `matches` accepts it.
  mutating func take(_ matches: (UInt16) -> Bool) -> Bool {
    guard position < units.count, matches(units[position]) else { return false }
    position += 1
    return true
  }

  mutating func take(_ unit: UInt16) -> Bool {
    take { $0 == unit }
  }

  /// Exactly `count` ASCII digits, as a number.
  mutating func digits(_ count: Int) -> Int? {
    guard position + count <= units.count else { return nil }
    var value = 0
    for unit in units[position..<position + count] {
      guard unit >= 0x30, unit <= 0x39 else { return nil }
      value = value * 10 + Int(unit - 0x30)
    }
    position += count
    return value
  }

  /// ASCII digits as many as stand here, up to `limit`.
  private mutating func digitRun(limit: Int) -> (value: Int, count: Int) {
    var value = 0
    var count = 0
    while count < limit, position < units.count, units[position] >= 0x30, units[position] <= 0x39 {
      value = value * 10 + Int(units[position] - 0x30)
      position += 1
      count += 1
    }
    return (value, count)
  }

  /// `uuuu-MM-dd`, a real day of a real month: the year four digits unsigned, or signed with up
  /// to ten, a `+` only for more than four (`SignStyle.EXCEEDS_PAD`).
  mutating func localDate() -> OrgVerificationDay? {
    let negative = take(ISOTimestamp.ascii("-"))
    let positive = !negative && take(ISOTimestamp.ascii("+"))
    let (magnitude, count) = digitRun(limit: 10)
    if negative || positive {
      guard count >= (positive ? 5 : 4) else { return nil }
    } else {
      guard count == 4 else { return nil }
    }
    guard magnitude <= 999_999_999 else { return nil }
    let year = negative ? -magnitude : magnitude
    guard take(ISOTimestamp.ascii("-")), let month = digits(2), (1...12).contains(month),
      take(ISOTimestamp.ascii("-")), let day = digits(2),
      (1...ISOTimestamp.daysIn(month: month, year: year)).contains(day)
    else { return nil }
    return OrgVerificationDay(year: year, month: month, day: day)
  }

  /// `Z`, or a sign and hours, then minutes and seconds each with or without a colon, at most
  /// 18 hours in all (`appendOffsetId()` read leniently).
  mutating func offset() -> Bool {
    if take({ $0 == ISOTimestamp.ascii("Z") || $0 == ISOTimestamp.ascii("z") }) { return true }
    guard take({ $0 == ISOTimestamp.ascii("+") || $0 == ISOTimestamp.ascii("-") }),
      let hours = digits(2), hours <= 18
    else { return false }
    var seconds = hours * 3600
    for multiplier in [60, 1] {
      let start = position
      _ = take(ISOTimestamp.ascii(":"))
      guard let part = digits(2) else {
        position = start
        break
      }
      guard part <= 59 else { return false }
      seconds += part * multiplier
    }
    return seconds <= 18 * 3600
  }
}
