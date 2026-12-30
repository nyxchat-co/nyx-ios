import Foundation
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The floating date at the top of the chat list: nyx-android's `FloatingDateTest`, case for case.
/// The visibility reads two signals of the list where Android reads `isScrollInProgress`
/// (`FloatingDateController`), and its timers run on a `TestClock`.
struct FloatingDateTests {
  private static let utc = TimeZone(identifier: "UTC") ?? .gmt
  private static let english = Locale(identifier: "en")

  /// Wednesday 25 November 2026, the fake clock's day.
  private static func at(
    _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0, month: Int = 11,
    zone: TimeZone = utc
  ) -> Int64 {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = DateComponents(
      year: 2026, month: month, day: day, hour: hour, minute: minute, second: second)
    return Int64((calendar.date(from: parts) ?? .distantPast).timeIntervalSince1970 * 1_000)
  }

  private static func label(
    _ timestamp: Int64, now: Int64 = at(25), zone: TimeZone = utc, locale: Locale = english
  ) -> FloatingDate {
    floatingDateLabel(timestamp: timestamp, now: now, timeZone: zone, locale: locale)
  }

  @Test("any time today is Today, including the first and last second")
  func todayIsToday() {
    #expect(Self.label(Self.at(25, 0, 0, 0)) == .today)
    #expect(Self.label(Self.at(25, 23, 59, 59), now: Self.at(25, 0, 0, 1)) == .today)
  }

  @Test("the second before midnight is Yesterday when the clock has crossed midnight")
  func yesterdayAcrossMidnight() {
    #expect(Self.label(Self.at(24, 23, 59, 59), now: Self.at(25, 0, 0, 0)) == .yesterday)
    #expect(Self.label(Self.at(24, 0, 0, 0), now: Self.at(25, 23, 59, 59)) == .yesterday)
  }

  @Test("two to six days back is the weekday name in the given language")
  func weekdayName() {
    #expect(Self.label(Self.at(23)) == .text("Monday"))
    #expect(Self.label(Self.at(19), locale: Self.english) == .text("Thursday"))
    #expect(Self.label(Self.at(23), locale: Locale(identifier: "de")) == .text("Montag"))
  }

  @Test("a week back or more is the localized date")
  func localizedDate() {
    #expect(Self.label(Self.at(18)) == .text("Nov 18, 2026"))
    #expect(Self.label(Self.at(18), locale: Locale(identifier: "de")) == .text("18.11.2026"))
    #expect(Self.label(Self.at(2, month: 1)) == .text("Jan 2, 2026"))
  }

  @Test("the weekday window follows calendar days, not 24 hour spans")
  func calendarDays() {
    // Six days back by the calendar, seven by the hours: still a weekday
    #expect(Self.label(Self.at(19, 23, 59), now: Self.at(25, 0, 1)) == .text("Thursday"))
    // Seven calendar days back, only just over six by the hours: a date
    #expect(Self.label(Self.at(18, 23, 59), now: Self.at(25, 0, 1)) == .text("Nov 18, 2026"))
  }

  @Test("the day boundary is the zone's, not UTC's")
  func zoneBoundary() throws {
    let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
    let now = Self.at(25, 0, 30, zone: berlin)
    #expect(
      Self.label(Self.at(24, 23, 30, zone: berlin), now: now, zone: berlin) == .yesterday)
    #expect(Self.label(Self.at(25, 0, 10, zone: berlin), now: now, zone: berlin) == .today)
  }

  @Test("a message stamped ahead of a clock that is behind is a date, never Today")
  func futureIsADate() {
    #expect(Self.label(Self.at(30)) == .text("Nov 30, 2026"))
  }

  @Test("a bare Serbian locale names the weekday in Latin, capitalised like Today and Yesterday")
  func serbianLatin() {
    #expect(Self.label(Self.at(23), locale: Locale(identifier: "sr")) == .text("Ponedeljak"))
    #expect(Self.label(Self.at(23), locale: Locale(identifier: "sr-Latn")) == .text("Ponedeljak"))
  }

  @Test("a bare Serbian locale words the date in Latin too")
  func serbianDate() {
    guard case .text(let date) = Self.label(Self.at(18), locale: Locale(identifier: "sr")) else {
      Issue.record("not a date")
      return
    }
    #expect(date.unicodeScalars.allSatisfy { !(0x0400...0x04FF).contains($0.value) }, "\(date)")
  }

  @Test("making a Serbian locale Latin keeps the phone's region and clock")
  func serbianKeepsTheClock() {
    let locale = inAppScript(Locale(identifier: "sr_RS@hours=h12"))

    #expect(locale.language.script == .latin)
    #expect(locale.region == .serbia)
    #expect(locale.hourCycle == .oneToTwelve)
  }

  @Test("weekdays start with a capital in languages whose names are lowercase in a sentence")
  func capitalised() {
    #expect(Self.label(Self.at(23), locale: Locale(identifier: "es")) == .text("Lunes"))
    #expect(Self.label(Self.at(23), locale: Locale(identifier: "fr")) == .text("Lundi"))
  }

  // MARK: topmostDateTimestamp

  private static let rows: [ChatRow] = [
    .message(message("a", startsRun: true)),
    .message(message("b", startsRun: false)),
    .date(ChatRow.DateRow(date: "d2", timestamp: 200, day: "2")),
    .message(message("c", startsRun: true)),
    .date(ChatRow.DateRow(date: "d1", timestamp: 100, day: "1")),
    .encryptionNotice,
  ]

  private static func message(_ id: String, startsRun: Bool) -> ChatRow.MessageRow {
    ChatRow.MessageRow(
      id: id, senderId: "s", content: "", time: "", status: .sent, isOwn: false,
      startsRun: startsRun)
  }

  @Test("the topmost visible row takes the date of the separator above its group")
  func topmostTakesSeparator() {
    #expect(topmostDateTimestamp(rows: Self.rows, visibleIndices: [0, 1]) == 200)
    #expect(topmostDateTimestamp(rows: Self.rows, visibleIndices: [1, 2, 3]) == 100)
  }

  @Test("a visible separator is its own date")
  func separatorIsItsOwn() {
    #expect(topmostDateTimestamp(rows: Self.rows, visibleIndices: [1, 2]) == 200)
  }

  @Test("nothing visible, the notice alone or an item past the rows gives no date")
  func noDate() {
    #expect(topmostDateTimestamp(rows: Self.rows, visibleIndices: []) == nil)
    #expect(topmostDateTimestamp(rows: Self.rows, visibleIndices: [5]) == nil)
    #expect(topmostDateTimestamp(rows: Self.rows, visibleIndices: [Self.rows.count]) == nil)
    #expect(topmostDateTimestamp(rows: [], visibleIndices: [0]) == nil)
  }

  @Test("the loading-older item past the rows does not hide the date of the rows under it")
  func olderItemPastRows() {
    #expect(topmostDateTimestamp(rows: Self.rows, visibleIndices: [3, Self.rows.count]) == 100)
  }

  // MARK: UserScrolling

  @Test(
    "a drag and the fling after it are the user's scrolling, and the list coming to rest ends it")
  func dragThenFling() {
    var scrolling = UserScrolling()
    let dragging = scrolling.drag(true)
    let moving = scrolling.move(true)
    // The finger lifts, the fling goes on
    let flinging = scrolling.drag(false)
    // The list comes to rest
    let resting = scrolling.move(false)
    #expect(dragging)
    #expect(moving)
    #expect(flinging)
    #expect(!resting)
  }

  @Test("a scroll nobody dragged is not the user's")
  func programmaticScroll() {
    var scrolling = UserScrolling()
    let moving = scrolling.move(true)
    let resting = scrolling.move(false)
    #expect(!moving)
    #expect(!resting)
  }

  @Test("a programmatic scroll after a user's is not the user's either")
  func programmaticAfterUser() {
    var scrolling = UserScrolling()
    _ = scrolling.drag(true)
    _ = scrolling.drag(false)
    _ = scrolling.move(false)
    let moving = scrolling.move(true)
    #expect(!moving)
  }

  // MARK: FloatingDateController

  /// A controller on a `TestClock`, with the visibility it told.
  @MainActor
  private final class Rig {
    let clock = TestClock()
    let controller: FloatingDateController
    private(set) var seen: [Bool] = []

    init() {
      controller = FloatingDateController(clock: clock)
      controller.onVisibility = { [unowned self] in seen.append($0) }
    }

    /// A drag that moves the list and lifts, and the list's coming to rest: the pill is up, and
    /// the wait to hide it has begun.
    func userScroll() async {
      controller.drag(true)
      controller.offsetChanged()
      controller.drag(false)
      await settle()
      clock.advance(by: FloatingDateController.restDelay)
      await settle()
    }

    /// Lets the tasks the controller started run to their next sleep.
    func settle() async {
      for _ in 0..<20 { await Task.yield() }
    }
  }

  @MainActor
  @Test(
    "the pill is hidden until the user scrolls, shows at once, and hides 1500 ms after it stops")
  func showAndHide() async {
    let rig = Rig()
    rig.clock.advance(by: .seconds(5))
    #expect(!rig.controller.isVisible)

    rig.controller.drag(true)
    #expect(rig.controller.isVisible)
    rig.controller.offsetChanged()
    rig.controller.drag(false)
    await rig.settle()
    rig.clock.advance(by: FloatingDateController.restDelay)
    await rig.settle()
    // The fling is over: the wait begins
    #expect(rig.controller.isVisible)
    rig.clock.advance(by: floatingDateHideDelay - .milliseconds(1))
    await rig.settle()
    #expect(rig.controller.isVisible)
    rig.clock.advance(by: .milliseconds(2))
    await rig.settle()
    #expect(!rig.controller.isVisible)
    #expect(rig.seen == [true, false])
  }

  @MainActor
  @Test("scrolling again before the delay ends keeps the pill and restarts the wait")
  func scrollAgain() async {
    let rig = Rig()
    await rig.userScroll()

    rig.clock.advance(by: floatingDateHideDelay - .milliseconds(100))
    await rig.settle()
    rig.controller.drag(true)
    rig.controller.offsetChanged()
    await rig.settle()
    rig.clock.advance(by: floatingDateHideDelay * 3)
    await rig.settle()
    #expect(rig.controller.isVisible)

    // The finger lifts from a list that does not move: the wait begins at once
    rig.controller.drag(false)
    await rig.settle()
    rig.clock.advance(by: floatingDateHideDelay - .milliseconds(1))
    await rig.settle()
    #expect(rig.controller.isVisible)
    rig.clock.advance(by: .milliseconds(2))
    await rig.settle()
    #expect(!rig.controller.isVisible)
    // Only ever one hide per stop: no flicker from the cancelled wait
    #expect(rig.seen == [true, false])
  }

  @MainActor
  @Test("a scroll nobody dragged leaves the pill hidden")
  func nobodyDragged() async {
    let rig = Rig()
    // The list following a new message to the bottom
    rig.controller.offsetChanged()
    await rig.settle()
    rig.clock.advance(by: .milliseconds(500))
    await rig.settle()
    rig.clock.advance(by: floatingDateHideDelay * 2)
    await rig.settle()
    #expect(rig.seen.isEmpty)
    #expect(!rig.controller.isVisible)
  }

  @MainActor
  @Test("the offset changing while a finger is down keeps the list in the user's hands")
  func offsetWhileDragging() async {
    let rig = Rig()
    rig.controller.drag(true)
    rig.controller.offsetChanged()
    await rig.settle()
    rig.clock.advance(by: .seconds(10))
    await rig.settle()
    // The finger is still down: the list is not at rest however long its offset holds
    #expect(rig.controller.isVisible)
  }

  @MainActor
  @Test("a drag the system cancels ends as a lift does: the pill hides, and the next scroll is new")
  func cancelledDrag() async {
    let rig = Rig()
    rig.controller.drag(true)
    rig.controller.offsetChanged()
    await rig.settle()
    #expect(rig.controller.isVisible)

    // The list reports the end of the drag once, from the reset of its drag state, with no lift
    rig.controller.drag(false)
    await rig.settle()
    rig.clock.advance(by: FloatingDateController.restDelay)
    await rig.settle()
    rig.clock.advance(by: floatingDateHideDelay + .milliseconds(1))
    await rig.settle()
    #expect(!rig.controller.isVisible)
    #expect(rig.seen == [true, false])

    // The list following a new message to the bottom is not the user's after it
    rig.controller.offsetChanged()
    await rig.settle()
    rig.clock.advance(by: FloatingDateController.restDelay)
    await rig.settle()
    #expect(rig.seen == [true, false])
  }

  @MainActor
  @Test("an end told twice, by a lift and by the reset of the drag state, changes nothing")
  func endTold() async {
    let rig = Rig()
    await rig.userScroll()
    rig.controller.drag(false)
    await rig.settle()
    rig.clock.advance(by: floatingDateHideDelay + .milliseconds(1))
    await rig.settle()
    #expect(rig.seen == [true, false])
  }
}
