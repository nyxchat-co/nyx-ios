import Foundation
import NyxDomain
import NyxFoundation

/// What the app does with a piece of the wake log: match the entries against the tags the store
/// holds for the page's day, post the one neutral notification when a slot that is not muted hit,
/// remember which slots hit, and move the cursor past what was read and the stored days with it. It reads and writes the `WakeTagStore` and posts through
/// the `WakeNotifier` of the push path. A tag, a key and a count never reach a log line.
public struct WakeHits: Sendable {
  private let store: WakeTagStore
  private let notifier: any WakeNotifier
  private let now: @Sendable () -> Int64
  private let log = NyxLog(.push)

  public init(
    store: WakeTagStore, notifier: any WakeNotifier,
    now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis }
  ) {
    self.store = store
    self.notifier = notifier
    self.now = now
  }

  /// The ids of the slots `page` hit, each once; entries before the cursor hit nothing, nor do those
  /// of a day the store holds no tags for.
  @discardableResult
  public func apply(_ page: WakeLogPage) -> Set<String> {
    let state = store.read()
    // A day the store holds no tags for yet, one past its newest: the entries are read again once
    // the days are built, so the cursor stays before them
    guard let newest = state.days.keys.max(), page.day <= newest else { return [] }
    var skip = 0
    if let cursor = state.cursor {
      if page.day < cursor.day || (page.day == cursor.day && page.endIndex <= cursor.index) {
        return []
      }
      if page.day == cursor.day, cursor.index > page.firstIndex {
        skip = Int(min(cursor.index - page.firstIndex, UInt64(page.entries.count)))
      }
    }

    var owners: [UInt64: WakeSlot] = [:]
    let perDay = AppConstants.Mailbox.tagsPerDay
    let width = AppConstants.Mailbox.tagBytes
    if let tags = state.days[page.day], tags.count == state.slots.count * perDay * width {
      let bytes = [UInt8](tags)
      for (index, slot) in state.slots.enumerated() {
        for n in 0..<perDay {
          let start = (index * perDay + n) * width
          owners[bytes[start..<start + width].reduce(0) { $0 << 8 | UInt64($1) }] = slot
        }
      }
    }
    var hit: [String: WakeSlot] = [:]
    for entry in page.entries.dropFirst(skip) {
      if let slot = owners[entry] { hit[slot.id] = slot }
    }

    let moment = now()
    let notify = hit.values.contains { $0.muteUntilMs <= moment }
    let hitIds = Set(hit.keys)
    let latest = UInt32(max(0, moment / WakeClock.dayMs + 1))
    do {
      try store.update { state in
        var next = state
        next.cursor = WakeCursor(day: page.day, index: page.endIndex)
        if page.day <= latest { next.days = state.days.filter { $0.key >= page.day } }
        next.pending.formUnion(hitIds)
        return next
      }
    } catch {
      log.warning("Wake cursor not written")
    }
    if notify { notifier.notifyWake([.message]) }
    return hitIds
  }
}
