import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import UserNotifications

@testable import NyxL10n
@testable import NyxPush

/// The notifications of the reminders on notes: what they say, when they have a sound, and which
/// of them the system holds.
@Suite(.timeLimit(.minutes(1)))
struct NoteReminderSchedulerImplTests {
  private let center = FakeUserNotificationCenter()
  private let sink = RecordingLogSink()
  private let scheduler: NoteReminderSchedulerImpl

  init() throws {
    let defaults = try #require(UserDefaults(suiteName: "NyxPushTests.\(UUID().uuidString)"))
    let localizer = Localizer(defaults: defaults, systemLanguages: { ["en-US"] })
    localizer.preferredLanguage = .english
    scheduler = NoteReminderSchedulerImpl(
      center: center, localizer: localizer, log: sink.log(.push))
  }

  private func reminder(
    _ id: String, at: Int64 = 1_800_000_000_000, repeats: ReminderRepeat = .none,
    silent: Bool = false, occurrence: Int = 0, due: Bool = false
  ) -> ScheduledNoteReminder {
    ScheduledNoteReminder(
      messageId: id, conversationId: "note",
      plan: ReminderPlan(fireAt: at, repeats: repeats), silent: silent,
      occurrence: occurrence, due: due)
  }

  @Test("the notification says Reminder and Note to self, and carries only the ids a tap opens")
  func neverShowsTheNote() async throws {
    await scheduler.replaceAll([reminder("n1")])

    let set = try #require(center.scheduled.first)
    #expect(set.title == "Reminder")
    #expect(set.body == "Note to self")
    #expect(set.categoryIdentifier == NoteReminderSchedulerImpl.categoryIdentifier)
    #expect(set.userInfo == ["nyx.reminder.message": "n1", "nyx.reminder.chat": "note"])
  }

  @Test("a reminder whose time just came is left to the system, set again or taken away")
  func dueIsLeftAlone() async throws {
    await scheduler.replaceAll([reminder("a", at: 1_800_000_000_000)])
    let waiting = center.scheduled

    await scheduler.replaceAll([reminder("a", at: 1_800_086_400_000, due: true)])

    #expect(center.scheduled == waiting)
  }

  @Test("the occurrences after the next one wait under numbered identifiers")
  func occurrences() async {
    await scheduler.replaceAll([
      reminder("a"), reminder("a", at: 1_800_086_400_000, occurrence: 1),
    ])

    #expect(
      center.scheduled.map(\.identifier).sorted()
        == ["nyx.note-reminder.a", "nyx.note-reminder.a#1"])
  }

  @Test("a reminder alerts with a sound, and one of a muted chat is shown without any")
  func silenceWhenMuted() async throws {
    await scheduler.replaceAll([reminder("loud"), reminder("quiet", silent: true)])

    let byId = Dictionary(uniqueKeysWithValues: center.scheduled.map { ($0.identifier, $0) })
    #expect(byId["nyx.note-reminder.loud"]?.alerts == true)
    #expect(byId["nyx.note-reminder.quiet"]?.alerts == false)
    let content = SystemUserNotificationCenter.request(
      for: try #require(byId["nyx.note-reminder.quiet"])
    ).content
    #expect(content.sound == nil)
    #expect(content.interruptionLevel == .passive)
  }

  @Test("the trigger of a repeat names the parts of the date that come round")
  func triggers() throws {
    let zone = try #require(TimeZone(identifier: "Europe/Belgrade"))
    func parts(_ repeats: ReminderRepeat) throws -> (Set<String>, Bool) {
      let notification = scheduler.notification(for: reminder("n", repeats: repeats))
      let request = SystemUserNotificationCenter.request(for: notification, timeZone: zone)
      let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
      let c = trigger.dateComponents
      var names = Set<String>()
      if c.year != nil { names.insert("year") }
      if c.day != nil { names.insert("day") }
      if c.weekday != nil { names.insert("weekday") }
      if c.hour != nil { names.insert("hour") }
      if c.minute != nil { names.insert("minute") }
      return (names, trigger.repeats)
    }

    #expect(try parts(.none) == (["year", "day", "hour", "minute"], false))
    #expect(try parts(.daily) == (["hour", "minute"], true))
    #expect(try parts(.weekly) == (["weekday", "hour", "minute"], true))
    #expect(try parts(.monthly) == (["day", "hour", "minute"], true))
  }

  @Test("the system holds exactly the reminders it is given: a note that is gone is dropped")
  func replacesWhatWasSet() async {
    await scheduler.replaceAll([reminder("a"), reminder("b")])

    await scheduler.replaceAll([reminder("b")])

    #expect(center.scheduled.map(\.identifier) == ["nyx.note-reminder.b"])
  }

  @Test("a reminder moved to another time replaces the one waiting")
  func movedReminder() async throws {
    await scheduler.replaceAll([reminder("a", at: 1_800_000_000_000)])
    await scheduler.replaceAll([reminder("a", at: 1_800_000_900_000)])

    let set = try #require(center.scheduled.first)
    #expect(center.scheduled.count == 1)
    #expect(set.fireDate == Date(timeIntervalSince1970: 1_800_000_900))
  }

  @Test("another notification of the app is left alone")
  func leavesOthers() async throws {
    try await center.schedule(
      ScheduledNotification(
        identifier: "nyx.backup-reminder", categoryIdentifier: "c", threadIdentifier: "t",
        title: "x", body: "y", fireDate: Date(timeIntervalSince1970: 1_800_000_000)))

    await scheduler.replaceAll([reminder("a")])
    await scheduler.cancelAll()

    #expect(center.scheduled.map(\.identifier) == ["nyx.backup-reminder"])
  }

  @Test("nothing is set while the user does not allow notifications, and the dialog is not raised")
  func notAllowed() async {
    center.settings = NotificationSettingsSnapshot(authorization: .denied, alertsEnabled: false)

    await scheduler.replaceAll([reminder("a")])

    #expect(center.scheduled.isEmpty)
    #expect(center.authorizationRequests == 0)
  }

  @Test("cancelling takes back the ones waiting and the ones on screen")
  func cancelAll() async {
    await scheduler.replaceAll([reminder("a"), reminder("b")])

    await scheduler.cancelAll()

    #expect(center.scheduled.isEmpty)
  }
}
