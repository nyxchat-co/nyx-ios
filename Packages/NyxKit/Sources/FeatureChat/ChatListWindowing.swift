import SwiftUI

/// The rules of a message list that holds the newest messages only: what the screen derives from
/// which rows are on screen. Rows are counted from the newest, index 0, as `buildChatRows` lists
/// them and as Android's `reverseLayout` list indexes them.
///
/// The rules are values and functions so the screen and its tests apply the same ones; the screen
/// only measures what is visible.
enum ChatListWindowing {
  /// `LOAD_OLDER_THRESHOLD`: how close to the oldest row held the last visible row gets before the
  /// next page is asked for.
  static let loadOlderThreshold = 30

  /// `LOAD_OLDER_SAMPLE_MS`: how often what is visible is looked at, so the ask goes out while a
  /// fling is still moving and the page is there in time.
  static let sampleInterval = Duration.milliseconds(100)

  /// The indexes of the first and the last row on screen, the newest and the oldest of them.
  struct VisibleRange: Equatable {
    var first: Int
    var last: Int
  }

  /// The range the rows in `visible` span in `keys`, the row keys newest first; nil when none of
  /// them is a row of `keys`.
  static func visibleRange(of visible: Set<String>, in keys: [String]) -> VisibleRange? {
    var first: Int?
    var last: Int?
    for (index, key) in keys.enumerated() where visible.contains(key) {
      first = first ?? index
      last = index
    }
    guard let first, let last else { return nil }
    return VisibleRange(first: first, last: last)
  }

  /// Whether the list has been scrolled away from the newest message, past the rows that still
  /// follow it (`ChatListScrolling.followLatestAnchorIndex`).
  static func isAwayFromLatest(_ range: VisibleRange?) -> Bool {
    guard let range else { return false }
    return range.first > ChatListScrolling.followLatestAnchorIndex
  }

  /// Whether the list asks for the page of older messages: the last visible row is within
  /// `loadOlderThreshold` rows of the oldest one held.
  static func shouldLoadOlder(_ range: VisibleRange?, rowCount: Int) -> Bool {
    guard let range, rowCount > 0 else { return false }
    return range.last >= rowCount - loadOlderThreshold
  }

  /// The row to hold still when the oldest row held changed, because older rows were added or the
  /// oldest ones dropped: the oldest of the rows on screen that `new` still has; nil when the
  /// oldest row is the same, or none of the rows on screen is left.
  static func anchorAfterWindowChange(old: [String], new: [String], visible: Set<String>) -> String?
  {
    guard let oldest = old.last, let newOldest = new.last, oldest != newOldest,
      let range = visibleRange(of: visible, in: old)
    else { return nil }
    let kept = Set(new)
    return old[range.first...range.last].last { kept.contains($0) }
  }

  /// Where in the row and in the viewport to put `scrollTo`'s anchor so that the top of a row of
  /// `rowHeight` lands at `top`, in the viewport's coordinates: the point of the row that sits at
  /// fraction `y` of its height lands at the same fraction of the viewport's.
  static func anchorPoint(placingTopAt top: CGFloat, rowHeight: CGFloat, viewportHeight: CGFloat)
    -> UnitPoint
  {
    let room = viewportHeight - rowHeight
    // A row as tall as the viewport has one place only
    guard abs(room) >= 1 else { return .top }
    return UnitPoint(x: 0.5, y: top / room)
  }
}

/// The count on the jump-to-latest button: messages from others that arrived while the list was
/// scrolled away from the newest one.
struct ArrivalTally: Equatable {
  /// What the button's badge shows.
  private(set) var unseenCount = 0

  /// The ids on screen at the last look; nil until the list has been seen, so what is in it at
  /// first is history.
  private var knownIds: Set<String>?

  /// The list now holds `rows`, with `firstVisibleIndex` the newest row on screen and
  /// `isAway` whether it is scrolled away from the newest message. Arrivals count while away only.
  mutating func rowsChanged(_ rows: [ChatRow], firstVisibleIndex: Int, isAway: Bool) {
    let arrivals = countArrivals(rows, known: knownIds, firstVisibleIndex: firstVisibleIndex)
    if isAway { unseenCount += arrivals }
    knownIds = messageIdsOf(rows)
  }

  /// The user is back at the newest message, or jumped there: nothing is unseen.
  mutating func backAtLatest() {
    unseenCount = 0
  }
}
