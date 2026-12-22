import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxL10n
@testable import NyxPush

/// `BackupReminderNotifierImpl`, over the fake of the notification center: nyx-android's
/// `BackupReminderNotifierImpl` has no test of its own, so these are iOS's, and they pin what its
/// doc promises. The text is generic (the interval's days and nothing of the account), it is set
/// under an identifier, a category and a thread of its own, it never raises the permission dialog
/// and it replaces what an earlier plan left.
@Suite(.timeLimit(.minutes(1)))
struct BackupReminderNotifierImplTests {
  private static let at: Int64 = 1_800_000_000_000

  private let center = FakeUserNotificationCenter()
  private let sink = RecordingLogSink()
  private let localizer: Localizer
  private let notifier: BackupReminderNotifierImpl

  init() throws {
    let defaults = try #require(UserDefaults(suiteName: "NyxPushTests.\(UUID().uuidString)"))
    localizer = Localizer(defaults: defaults, systemLanguages: { ["en-US"] })
    localizer.preferredLanguage = .english
    notifier = BackupReminderNotifierImpl(
      center: center, localizer: localizer, log: sink.log(.push))
  }

  private func scheduled(sourceLocation: SourceLocation = #_sourceLocation) throws
    -> ScheduledNotification
  {
    let scheduled = center.scheduled
    try #require(scheduled.count == 1, "\(scheduled.count) set", sourceLocation: sourceLocation)
    return scheduled[0]
  }

  @Test("should set Time to back up with what the user never did, for the instant it is due")
  func neverBackedUp() async throws {
    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))

    let reminder = try scheduled()
    #expect(reminder.title == "Time to back up")
    #expect(reminder.body == "You haven't backed up yet")
    #expect(reminder.fireDate == Date(timeIntervalSince1970: 1_800_000_000))
  }

  @Test("should say how many days it has been since the last backup")
  func daysSinceBackup() async throws {
    #expect(await notifier.schedule(.daysSinceBackup(33), at: Self.at))

    #expect(try scheduled().body == "Last backup was 33 days ago")
  }

  @Test("should say one day in the singular")
  func oneDay() async throws {
    #expect(await notifier.schedule(.daysSinceBackup(1), at: Self.at))

    #expect(try scheduled().body == "Last backup was 1 day ago")
  }

  @Test("should set the text in the language picked in Nyx")
  func pickedLanguage() async throws {
    localizer.preferredLanguage = .serbian

    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))

    #expect(try scheduled().title == localizer.string(.backupReminderTitle))
    #expect(try scheduled().title != "Time to back up")
  }

  @Test("should set it under an identifier, a category and a thread of its own")
  func ownIdentity() async throws {
    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))

    let reminder = try scheduled()
    #expect(reminder.identifier == "nyx.backup-reminder")
    #expect(reminder.categoryIdentifier == "com.nyx.nyxchat.backup-reminder")
    #expect(reminder.threadIdentifier == "com.nyx.nyxchat.notification.backup-reminder")
    for kind in NotificationKind.allCases {
      #expect(reminder.identifier != "nyx.kind.\(kind.rawValue.lowercased())")
      #expect(!reminder.threadIdentifier.hasSuffix(".\(kind.rawValue.lowercased())"))
    }
  }

  @Test("should name no account, contact or message: only the fixed text and the days")
  func genericText() async throws {
    #expect(await notifier.schedule(.daysSinceBackup(12), at: Self.at))

    let reminder = try scheduled()
    #expect(reminder.title == "Time to back up")
    #expect(reminder.body == "Last backup was 12 days ago")
  }

  @Test("should replace the reminder that was set before, not add a second")
  func replacesTheEarlierOne() async throws {
    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))
    #expect(await notifier.schedule(.daysSinceBackup(30), at: Self.at + 86_400_000))

    let reminder = try scheduled()
    #expect(reminder.body == "Last backup was 30 days ago")
    #expect(reminder.fireDate == Date(timeIntervalSince1970: 1_800_086_400))
  }

  @Test("should drop the reminder waiting before it sets the next, and leave the one on screen")
  func leavesWhatIsOnScreen() async throws {
    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))
    center.fire(identifier: "nyx.backup-reminder")

    #expect(await notifier.schedule(.neverBackedUp, at: Self.at + 86_400_000))

    #expect(center.removedPending == [["nyx.backup-reminder"], ["nyx.backup-reminder"]])
    #expect(center.removed.isEmpty, "nothing is taken off the screen")
    #expect(center.onScreen.map(\.identifier) == ["nyx.backup-reminder"])
    #expect(try scheduled().fireDate == Date(timeIntervalSince1970: 1_800_086_400))
  }

  @Test("should leave the reminder on screen even when nothing new is set")
  func leavesWhatIsOnScreenWhenNotAllowed() async {
    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))
    center.fire(identifier: "nyx.backup-reminder")
    center.settings = NotificationSettingsSnapshot(authorization: .denied, alertsEnabled: false)

    #expect(await !notifier.schedule(.neverBackedUp, at: Self.at))

    #expect(center.onScreen.map(\.identifier) == ["nyx.backup-reminder"])
  }

  @Test("should set nothing and not ask for the permission when notifications are not allowed")
  func notAllowed() async {
    for authorization in [NotificationSettingsSnapshot.Authorization.denied, .notDetermined] {
      center.settings = NotificationSettingsSnapshot(
        authorization: authorization, alertsEnabled: true)

      #expect(await !notifier.schedule(.neverBackedUp, at: Self.at))
    }

    #expect(center.scheduled.isEmpty)
    #expect(center.authorizationRequests == 0, "the reminder never raises the dialog")
  }

  @Test("should set nothing when the alerts are turned off")
  func alertsOff() async {
    center.settings = NotificationSettingsSnapshot(authorization: .authorized, alertsEnabled: false)

    #expect(await !notifier.schedule(.neverBackedUp, at: Self.at))
    #expect(center.scheduled.isEmpty)
  }

  @Test("should take back a reminder it set when the user turned notifications off since")
  func turnedOffSince() async {
    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))
    center.settings = NotificationSettingsSnapshot(authorization: .denied, alertsEnabled: false)

    #expect(await !notifier.schedule(.neverBackedUp, at: Self.at))

    #expect(center.scheduled.isEmpty)
  }

  @Test("should answer false and log the error's type only when the system refuses")
  func systemRefuses() async {
    struct Refused: Error, CustomStringConvertible {
      var description: String { "secret reason" }
    }
    center.scheduleFailure = Refused()

    #expect(await !notifier.schedule(.neverBackedUp, at: Self.at))

    #expect(center.scheduled.isEmpty)
    #expect(sink.messages(at: .warning) == ["Backup reminder not set: Refused"])
  }

  @Test("should set nothing for a plan that decided nothing")
  func nothingDecided() async {
    #expect(await !notifier.schedule(.nothing, at: Self.at))

    #expect(center.scheduled.isEmpty)
    #expect(center.removed.isEmpty)
    #expect(center.removedPending.isEmpty)
  }

  @Test("should take the reminder back, the one waiting and the one on screen")
  func cancel() async {
    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))

    await notifier.cancel()

    #expect(center.scheduled.isEmpty)
    #expect(center.removed.last == ["nyx.backup-reminder"])
  }

  @Test("should take back the reminder on screen too")
  func cancelTakesTheShownOneToo() async {
    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))
    center.fire(identifier: "nyx.backup-reminder")

    await notifier.cancel()

    #expect(center.onScreen.isEmpty)
  }

  @Test("should leave every other notification alone")
  func leavesOthersAlone() async {
    center.deliverWakeAlert(.asSent, identifier: "nyx.wake")

    #expect(await notifier.schedule(.neverBackedUp, at: Self.at))
    await notifier.cancel()

    #expect(center.onScreen.map(\.identifier) == ["nyx.wake"])
  }
}
