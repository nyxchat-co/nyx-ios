import Foundation
import Testing

@testable import NyxDomain

/// `ScheduleRules`: nyx-android's `ScheduleRulesTest`. Which chats take a scheduled message, which
/// times are refused, and the presets.
struct ScheduleRulesTests {
  private func conversation(_ type: ConversationType, _ status: ConversationStatus = .active)
    -> Conversation
  {
    Conversation(
      id: "c", name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }

  private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
    return calendar
  }

  private func millis(
    _ calendar: Calendar, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0
  ) -> Int64 {
    let parts = DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)
    return Int64((calendar.date(from: parts) ?? .distantPast).timeIntervalSince1970 * 1_000)
  }

  @Test(
    "takes only an active direct chat or group",
    arguments: [
      (ConversationType.direct, ConversationStatus.active, true),
      (.group, .active, true),
      (.whistle, .active, false),
      (.noteToSelf, .active, false),
      (.direct, .pending, false),
      (.group, .closed, false),
    ])
  func takes(type: ConversationType, status: ConversationStatus, expected: Bool) {
    #expect(ScheduleRules.takes(conversation(type, status)) == expected)
  }

  @Test("takes no chat that is gone")
  func takesNoChat() {
    #expect(!ScheduleRules.takes(nil))
  }

  @Test(
    "refuses a time that is not strictly in the future",
    arguments: [(1_001 as Int64, true), (1_000, false), (999, false)])
  func acceptable(at: Int64, expected: Bool) {
    #expect(ScheduleRules.isAcceptable(at: at, now: 1_000) == expected)
  }

  @Test(
    "offers later today three hours ahead rounded up to the full hour, and not when that is tomorrow",
    arguments: [
      (10, 20, 14 as Int?),
      (10, 0, 13),
      (21, 5, nil),
      (23, 59, nil),
    ])
  func laterToday(hour: Int, minute: Int, expected: Int?) {
    let belgrade = calendar("Europe/Belgrade")

    let at = ScheduleRules.laterToday(
      now: millis(belgrade, 11, 26, hour, minute), calendar: belgrade)

    #expect(at == expected.map { millis(belgrade, 11, 26, $0) })
  }

  @Test(
    "offers tomorrow morning at eight on the calendar of the zone, whatever the hour",
    arguments: ["Europe/Belgrade", "America/Los_Angeles", "Asia/Tokyo"], [(23, 30), (0, 5)])
  func tomorrowMorning(zone: String, now: (hour: Int, minute: Int)) {
    let calendar = calendar(zone)

    let at = ScheduleRules.tomorrowMorning(
      now: millis(calendar, 11, 26, now.hour, now.minute), calendar: calendar)

    #expect(at == millis(calendar, 11, 27, 8))
  }

  @Test("keeps eight o'clock across the change of clocks")
  func tomorrowMorningAcrossDst() {
    let belgrade = calendar("Europe/Belgrade")

    // The night of 28 to 29 March 2026 loses an hour
    let at = ScheduleRules.tomorrowMorning(now: millis(belgrade, 3, 28, 22), calendar: belgrade)

    #expect(at == millis(belgrade, 3, 29, 8))
  }
}
