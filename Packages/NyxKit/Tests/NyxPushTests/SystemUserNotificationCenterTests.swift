import Foundation
import NyxDomain
import NyxPushCore
import Testing
import UserNotifications

@testable import NyxPush

/// Pins what `SystemUserNotificationCenter` hands the system and reads back from it, without the
/// app's `UNUserNotificationCenter`, which a test bundle cannot use: each local notification's
/// request carries its fixed text as the body and nothing else that names a sender, a conversation
/// or a count, the kind the tap routes by and never the wake alert's kinds, and alerts or shows
/// passively as the notifier says; a wake alert the notification service extension delivered reads
/// back as one; and the settings read as the access repository and the registrar expect. The iOS
/// side of the notification fields nyx-android's `SystemIncomingNotifierTest` checks.
@Suite
struct SystemUserNotificationCenterTests {
  static let alerting = LocalNotification(
    identifier: "nyx.kind.chat", kind: .chat, body: "New message",
    threadIdentifier: "com.nyx.nyxchat.notification.chat", alerts: true)

  @Test("should show the fixed text as the body, and nothing else that names a sender or a count")
  func requestContent() {
    // When
    let request = SystemUserNotificationCenter.request(for: Self.alerting)

    // Then
    let content = request.content
    #expect(request.identifier == "nyx.kind.chat")
    #expect(request.trigger == nil)
    #expect(content.body == "New message")
    #expect(content.title.isEmpty)
    #expect(content.subtitle.isEmpty)
    #expect(content.badge == nil)
    #expect(content.attachments.isEmpty)
    #expect(content.categoryIdentifier.isEmpty)
    #expect(content.targetContentIdentifier == nil)
    #expect(content.threadIdentifier == "com.nyx.nyxchat.notification.chat")
    #expect(content.launchImageName.isEmpty)
  }

  @Test("should name the kind the tap routes by, and never the wake alert's kinds")
  func requestUserInfo() {
    for kind in NotificationKind.allCases {
      var notification = Self.alerting
      notification.kind = kind

      let userInfo = SystemUserNotificationCenter.request(for: notification).content.userInfo

      #expect(userInfo.count == 1)
      #expect(userInfo["nyx.kind"] as? String == kind.rawValue)
      #expect(userInfo[WakeContent.kindsKey] == nil)
    }
    #expect(
      NotificationKind.allCases.map(\.rawValue) == [
        "CHAT", "WHISTLE", "CONNECTION", "MESSAGE", "REACTION", "MISSED_CALL", "CALL_ENDED",
        "MISSED_GROUP_CALL",
      ])
  }

  // MARK: - A notification set for a date

  static let reminder = ScheduledNotification(
    identifier: "nyx.backup-reminder", categoryIdentifier: "com.nyx.nyxchat.backup-reminder",
    threadIdentifier: "com.nyx.nyxchat.notification.backup-reminder", title: "Time to back up",
    body: "You haven't backed up yet", fireDate: Date(timeIntervalSince1970: 1_800_000_000))

  @Test("should set a scheduled notification once, at its date, under its own identifier")
  func scheduledRequestTrigger() throws {
    // When
    let request = SystemUserNotificationCenter.request(
      for: Self.reminder, timeZone: try #require(TimeZone(identifier: "UTC")))

    // Then - 2027-01-15 08:00:00 UTC
    let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
    #expect(request.identifier == "nyx.backup-reminder")
    #expect(!trigger.repeats)
    #expect(trigger.dateComponents.year == 2027)
    #expect(trigger.dateComponents.month == 1)
    #expect(trigger.dateComponents.day == 15)
    #expect(trigger.dateComponents.hour == 8)
    #expect(trigger.dateComponents.minute == 0)
    #expect(trigger.dateComponents.second == 0)
    #expect(trigger.nextTriggerDate() == Self.reminder.fireDate)
  }

  @Test("should name the same instant in the phone's zone, whatever it is")
  func scheduledRequestZones() throws {
    for name in ["UTC", "Europe/Belgrade", "America/Los_Angeles", "Pacific/Kiritimati"] {
      let zone = try #require(TimeZone(identifier: name))

      let request = SystemUserNotificationCenter.request(for: Self.reminder, timeZone: zone)

      let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = zone
      #expect(calendar.date(from: trigger.dateComponents) == Self.reminder.fireDate, "\(name)")
    }
  }

  @Test("should carry the title, the text, the category and the thread, and nothing else")
  func scheduledRequestContent() {
    let content = SystemUserNotificationCenter.request(for: Self.reminder).content

    #expect(content.title == "Time to back up")
    #expect(content.body == "You haven't backed up yet")
    #expect(content.categoryIdentifier == "com.nyx.nyxchat.backup-reminder")
    #expect(content.threadIdentifier == "com.nyx.nyxchat.notification.backup-reminder")
    #expect(content.userInfo.isEmpty, "no kind: a tap on it routes by its category")
    #expect(content.subtitle.isEmpty)
    #expect(content.badge == nil)
    #expect(content.sound == nil)
    #expect(content.attachments.isEmpty)
    #expect(content.targetContentIdentifier == nil)
  }

  @Test("should show a scheduled notification passively, as a low-priority reminder")
  func scheduledRequestIsPassive() {
    let content = SystemUserNotificationCenter.request(for: Self.reminder).content

    #expect(content.interruptionLevel == .passive)
  }

  @Test("should not read a local notification back as a wake alert")
  func localIsNotWakeAlert() {
    let request = SystemUserNotificationCenter.request(for: Self.alerting)

    #expect(SystemUserNotificationCenter.delivered(request, at: Date()).wakeAlert == nil)
  }

  @Test("should alert with the default sound, or show passively without one")
  func alerting() {
    let alerting = SystemUserNotificationCenter.request(for: Self.alerting).content
    var quiet = Self.alerting
    quiet.alerts = false
    let passive = SystemUserNotificationCenter.request(for: quiet).content

    #expect(alerting.sound == .default)
    #expect(alerting.interruptionLevel == .active)
    #expect(passive.sound == nil)
    #expect(passive.interruptionLevel == .passive)
  }

  @Test("should read a wake alert the extension delivered back as one")
  func wakeAlertBack() {
    // Given - a wake alert as the extension writes it
    let content = UNMutableNotificationContent()
    content.body = "New message"
    content.userInfo = [
      WakeContent.kindsKey: ["CHAT", "WHISTLE"], WakeContent.unrecordedKey: ["WHISTLE"],
      WakeContent.olderKey: ["CHAT"],
    ]
    let request = UNNotificationRequest(identifier: "m", content: content, trigger: nil)

    // When
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let delivered = SystemUserNotificationCenter.delivered(request, at: date)

    // Then
    #expect(delivered.identifier == "m")
    #expect(delivered.wakeAlert == .kinds([.chat, .whistle], unrecorded: [.whistle]))
    #expect(delivered.date == date)
    #expect(delivered.olderKinds == [.chat])
  }

  @Test(
    "should read each authorization status, and an alert setting other than enabled as off",
    arguments: [
      (
        UNAuthorizationStatus.notDetermined,
        NotificationSettingsSnapshot.Authorization.notDetermined
      ),
      (.denied, .denied),
      (.authorized, .authorized),
      (.provisional, .provisional),
      (.ephemeral, .ephemeral),
    ])
  func snapshot(
    status: UNAuthorizationStatus, authorization: NotificationSettingsSnapshot.Authorization
  ) {
    #expect(
      SystemUserNotificationCenter.snapshot(authorizationStatus: status, alertSetting: .enabled)
        == NotificationSettingsSnapshot(authorization: authorization, alertsEnabled: true))
    for setting in [UNNotificationSetting.disabled, .notSupported] {
      #expect(
        !SystemUserNotificationCenter.snapshot(authorizationStatus: status, alertSetting: setting)
          .alertsEnabled)
    }
  }

  @Test("should let the app post while allowed, and show what it posts while alerts are on too")
  func allowsAndShows() {
    let allowing: Set<NotificationSettingsSnapshot.Authorization> = [
      .authorized, .provisional, .ephemeral,
    ]
    for authorization in NotificationSettingsSnapshot.Authorization.allCases {
      let on = NotificationSettingsSnapshot(authorization: authorization, alertsEnabled: true)
      let off = NotificationSettingsSnapshot(authorization: authorization, alertsEnabled: false)

      #expect(on.allowsNotifications == allowing.contains(authorization), "\(authorization)")
      #expect(on.showsNotifications == allowing.contains(authorization), "\(authorization)")
      #expect(off.allowsNotifications == allowing.contains(authorization), "\(authorization)")
      #expect(!off.showsNotifications, "\(authorization)")
    }
  }

  @Test("should ask for alerts and sounds, and no badge")
  func authorizationOptions() {
    #expect(SystemUserNotificationCenter.authorizationOptions == [.alert, .sound])
  }
}
