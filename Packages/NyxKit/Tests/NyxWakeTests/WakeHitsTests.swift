import Foundation
import NyxDomain
import NyxFoundation
import Testing

@testable import NyxWake

struct WakeHitsTests {
  private let folder = StoreFolder()
  private let notifier = RecordingWakeNotifier()
  private let day: UInt32 = 20_000
  private let key = Base64Url.encode(wakeKeyBytes)
  private let slot = wakeSlotId
  private let otherKey = Base64Url.encode(otherKeyBytes)

  private func hits(store: WakeTagStore, now: Int64 = 20_000 * 86_400_000 + 1_000) -> WakeHits {
    WakeHits(store: store, notifier: notifier, now: { now })
  }

  private func own(_ n: Int) -> UInt64 { WakeTags.tag(key: wakeKeyBytes, day: day, n: n) }

  @Test("a log with one own tag gives one notification and a pending hit")
  func oneHit() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])

    let hit = hits(store: store).apply(
      WakeLogPage(day: day, firstIndex: 0, entries: [11, own(3), 12]))

    #expect(hit == [slot])
    #expect(notifier.calls == [[.message]])
    #expect(store.read().pending == [slot])
    #expect(store.read().cursor == WakeCursor(day: day, index: 3))
  }

  @Test("two own tags of one slot still give one notification")
  func twoTags() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])

    hits(store: store).apply(WakeLogPage(day: day, firstIndex: 0, entries: [own(0), own(1)]))

    #expect(notifier.calls == [[.message]])
  }

  @Test("a muted key gives no notification but is still pending")
  func muted() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.mute(key, untilMs: 20_000 * 86_400_000 + 1_001)

    hits(store: store).apply(WakeLogPage(day: day, firstIndex: 0, entries: [own(0)]))

    #expect(notifier.calls.isEmpty)
    #expect(store.read().pending == [slot])
  }

  @Test("a mute that has ended gives the notification again")
  func muteEnded() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.mute(key, untilMs: 20_000 * 86_400_000 + 1_000)

    hits(store: store).apply(WakeLogPage(day: day, firstIndex: 0, entries: [own(0)]))

    #expect(notifier.calls.count == 1)
  }

  @Test("an entry before the cursor gives nothing")
  func beforeCursor() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day, index: 2)
      return next
    }

    let hit = hits(store: store).apply(WakeLogPage(day: day, firstIndex: 0, entries: [own(0), 5]))

    #expect(hit.isEmpty)
    #expect(notifier.calls.isEmpty)
    #expect(store.read().cursor == WakeCursor(day: day, index: 2))
  }

  @Test("an entry at or after the cursor of a page that straddles it counts")
  func straddles() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day, index: 1)
      return next
    }

    let hit = hits(store: store).apply(
      WakeLogPage(day: day, firstIndex: 0, entries: [own(0), own(1)]))

    #expect(hit == [slot])
    #expect(store.read().cursor == WakeCursor(day: day, index: 2))
  }

  @Test("a page of an earlier day than the cursor is ignored")
  func earlierDay() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day + 1, index: 0)
      return next
    }

    #expect(
      hits(store: store).apply(WakeLogPage(day: day, firstIndex: 0, entries: [own(0)])).isEmpty)
    #expect(notifier.calls.isEmpty)
  }

  @Test("a tag of another day does not match")
  func otherDay() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])

    #expect(
      hits(store: store).apply(WakeLogPage(day: day + 1, firstIndex: 0, entries: [own(0)])).isEmpty)
  }

  @Test("hits of two slots notify once and mark both pending")
  func twoSlots() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key), WakeKey(key: otherKey)])
    let other = WakeTags.tag(key: otherKeyBytes, day: day, n: 0)

    let hit = hits(store: store).apply(
      WakeLogPage(day: day, firstIndex: 0, entries: [own(0), other]))

    #expect(hit == [slot, otherSlotId])
    #expect(notifier.calls == [[.message]])
  }

  @Test("a day outside the stored window hits nothing")
  func outsideWindow() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let far = day + 9
    let page = WakeLogPage(
      day: far, firstIndex: 0, entries: [WakeTags.tag(key: wakeKeyBytes, day: far, n: 0)])

    #expect(hits(store: store, now: Int64(day + 20) * 86_400_000).apply(page).isEmpty)
    #expect(notifier.calls.isEmpty)
  }

  @Test("a page of a day past the stored days leaves the cursor where it was")
  func cursorStaysBeforeUnstoredDays() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let far = (store.read().days.keys.max() ?? day) + 1

    hits(store: store).apply(WakeLogPage(day: far, firstIndex: 0, entries: [1, 2, 3]))

    #expect(store.read().cursor == nil)
  }

  @Test("moving the cursor to a day drops the earlier days")
  func dropsDays() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let before = Set(store.read().days.keys)

    hits(store: store).apply(WakeLogPage(day: day, firstIndex: 0, entries: [own(0)]))

    #expect(Set(store.read().days.keys) == before.filter { $0 >= day })
  }

  @Test("a muted slot alone notifies nobody, an unmuted one still does")
  func mutedBesideUnmuted() throws {
    let store = folder.store()
    try store.sync([
      WakeKey(key: key, muteUntilMs: 20_000 * 86_400_000 + 1_001), WakeKey(key: otherKey),
    ])
    let other = WakeTags.tag(key: otherKeyBytes, day: day, n: 0)

    hits(store: store).apply(WakeLogPage(day: day, firstIndex: 0, entries: [own(0)]))
    #expect(notifier.calls.isEmpty)

    hits(store: store).apply(WakeLogPage(day: day, firstIndex: 1, entries: [other]))
    #expect(notifier.calls.count == 1)
  }
}
