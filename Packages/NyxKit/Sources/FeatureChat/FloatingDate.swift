import Foundation
import NyxL10n

/// How long the floating date stays after the list stops moving: nyx-android's
/// `FLOATING_DATE_HIDE_DELAY_MS`.
let floatingDateHideDelay = Duration.milliseconds(1_500)

/// What the floating date pill says: a relative day the screen words from a string, or a ready
/// text (nyx-android's `FloatingDate`).
public enum FloatingDate: Equatable, Sendable {
  case today
  case yesterday
  /// A weekday name or a localized date, already in the language asked for.
  case text(String)

  /// What the pill shows.
  public var label: String {
    switch self {
    case .today: L10n.string(.chatDateToday)
    case .yesterday: L10n.string(.chatDateYesterday)
    case .text(let value): value
    }
  }
}

/// The label for the day of `timestamp` (epoch millis), read on the calendar of `timeZone` at
/// `now`: Today, Yesterday, the weekday for the days before that up to six back, and the localized
/// date from a week back on. A timestamp ahead of `now` by a day or more (a clock that is behind)
/// is a date, never a relative day.
public func floatingDateLabel(
  timestamp: Int64, now: Int64, timeZone: TimeZone = .current, locale: Locale = L10n.locale
) -> FloatingDate {
  let language = inAppScript(locale)
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = timeZone
  let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(timestamp) / 1_000))
  let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(now) / 1_000))
  let apart = calendar.dateComponents([.day], from: day, to: today).day ?? 0
  switch apart {
  case 0: return .today
  case 1: return .yesterday
  case 2...6:
    let formatter = DateFormatter()
    formatter.locale = language
    formatter.timeZone = timeZone
    formatter.dateFormat = "cccc"
    return .text(titlecased(first: formatter.string(from: day), in: language))
  default:
    let formatter = DateFormatter()
    formatter.locale = language
    formatter.timeZone = timeZone
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    return .text(formatter.string(from: day))
  }
}

/// `locale` with the script the app's own strings are in: Serbian is Latin there, where the
/// locale's default script is Cyrillic, so a Serbian locale names its weekdays and months in Latin
/// too: nyx-android's `inAppScript`. Foundation reads `sr-Cyrl` as the bare `sr`, so unlike Android
/// a Cyrillic Serbian cannot be asked for, and the app has none. The region and the clock stay.
func inAppScript(_ locale: Locale) -> Locale {
  guard locale.language.languageCode == .serbian, locale.language.script != .latin else {
    return locale
  }
  var components = Locale.Components(locale: locale)
  components.languageComponents.script = .latin
  return Locale(components: components)
}

/// `text` with its first character in title case, as Kotlin's `titlecase(locale)` makes it.
func titlecased(first text: String, in locale: Locale) -> String {
  guard let first = text.first else { return text }
  return String(first).capitalized(with: locale) + text.dropFirst()
}

/// The day the top of the list shows: of the `visibleIndices` (positions in `rows`, newest first)
/// the highest one is the topmost on screen, and its day is that of the first separator at or
/// after it. Nil when nothing visible has a separator above it (the encryption notice, an item
/// that is not a row).
func topmostDateTimestamp(rows: [ChatRow], visibleIndices: [Int]) -> Int64? {
  guard let top = visibleIndices.filter({ rows.indices.contains($0) }).max() else { return nil }
  for index in top..<rows.count {
    if case .date(let row) = rows[index] { return row.timestamp }
  }
  return nil
}

/// Whether the user is moving the list, from the moment a drag starts to the moment the list comes
/// to rest, a fling after it included. A scroll nobody dragged, such as the list following a new
/// message to the bottom, is not the user's: nyx-android's `userScrolling`, one input at a time.
struct UserScrolling: Equatable, Sendable {
  private(set) var dragged = false
  private(set) var moving = false
  private var byUser = false

  /// Whether the user is moving the list now.
  var isScrolling: Bool { byUser && (dragged || moving) }

  /// Takes the finger going down or up; true while the user scrolls.
  mutating func drag(_ isDragged: Bool) -> Bool {
    dragged = isDragged
    return settle()
  }

  /// Takes the list starting or coming to rest, for any reason; true while the user scrolls.
  mutating func move(_ isMoving: Bool) -> Bool {
    moving = isMoving
    return settle()
  }

  private mutating func settle() -> Bool {
    if dragged { byUser = true }
    if !dragged && !moving { byUser = false }
    return isScrolling
  }
}

/// Whether the floating date is shown: at once when the user starts scrolling, and
/// `floatingDateHideDelay` after they stop, unless they start again first: nyx-android's
/// `floatingDateVisible`.
///
/// The controller reads two signals of the list, the finger (`drag(_:)`) and its offset
/// (`offsetChanged()`), the list being at rest once its offset has not changed for `restDelay`.
/// iOS 17 gives no scroll phase, so this is how a fling is told from a stop. `onVisibility` is
/// told each change of whether the pill shows.
@MainActor
final class FloatingDateController {
  /// How long an offset that does not change makes a list at rest.
  static let restDelay = Duration.milliseconds(120)

  private var scrolling = UserScrolling()
  private var restTask: Task<Void, Never>?
  private var hideTask: Task<Void, Never>?
  private let clock: any Clock<Duration>
  private(set) var isVisible = false
  private var wasScrolling = false

  /// Told whenever the pill shows or hides.
  var onVisibility: (Bool) -> Void = { _ in }

  init(clock: any Clock<Duration> = ContinuousClock()) {
    self.clock = clock
  }

  /// A finger went down on the list, or came up.
  func drag(_ isDragged: Bool) {
    apply(scrolling.drag(isDragged))
    // A finger that lifts leaves the list moving until its offset stops changing
    if !isDragged { scheduleRest() }
  }

  /// The list's offset changed, by the user's scroll, a fling or the list's own moves.
  func offsetChanged() {
    apply(scrolling.move(true))
    scheduleRest()
  }

  private func scheduleRest() {
    restTask?.cancel()
    restTask = Task { [weak self, clock] in
      try? await clock.sleep(for: Self.restDelay)
      guard let self, !Task.isCancelled else { return }
      apply(scrolling.move(false))
    }
  }

  /// Acts on `isScrolling` when it differs from the last one, as `distinctUntilChanged` does.
  private func apply(_ isScrolling: Bool) {
    guard isScrolling != wasScrolling else { return }
    wasScrolling = isScrolling
    hideTask?.cancel()
    if isScrolling {
      hideTask = nil
      show(true)
    } else if isVisible {
      hideTask = Task { [weak self, clock] in
        try? await clock.sleep(for: floatingDateHideDelay)
        guard let self, !Task.isCancelled else { return }
        show(false)
      }
    }
  }

  private func show(_ visible: Bool) {
    guard isVisible != visible else { return }
    isVisible = visible
    onVisibility(visible)
  }

  deinit {
    restTask?.cancel()
    hideTask?.cancel()
  }
}
