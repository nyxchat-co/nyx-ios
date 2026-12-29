import Foundation
import NyxDomain
import NyxPushCore
import UserNotifications

/// What the app's notifications need from `UNUserNotificationCenter`: its settings, the local
/// notifications it posts and takes back, the ones on screen, and the permission dialog. A seam,
/// so the notifier, the access repository and the permission requester are tested without the
/// system's center, which a test bundle cannot use. `SystemUserNotificationCenter` is the one
/// implementation.
public protocol UserNotificationCenter: Sendable {
  /// What the user allows the app's notifications to do right now.
  func settings() async -> NotificationSettingsSnapshot

  /// Shows `notification` at once, replacing the one of its identifier when it is on screen.
  ///
  /// - Throws: what the system answers, as when notifications are not allowed.
  func add(_ notification: LocalNotification) async throws

  /// Sets `notification` to show at its date, in place of the one of its identifier that is
  /// waiting for its time.
  ///
  /// - Throws: what the system answers, as when notifications are not allowed.
  func schedule(_ notification: ScheduledNotification) async throws

  /// The identifiers of the notifications waiting for their time.
  func pendingIdentifiers() async -> [String]

  /// The app's notifications on screen, local ones and wake alerts.
  func deliveredNotifications() async -> [DeliveredNotification]

  /// Takes the notifications of `identifiers` off the screen, and drops any of them not shown
  /// yet.
  func removeNotifications(withIdentifiers identifiers: [String])

  /// Drops the notifications of `identifiers` that are not shown yet, and leaves the ones on
  /// screen where they are.
  func removePendingNotifications(withIdentifiers identifiers: [String])

  /// Raises the system's notification permission dialog, for alerts and sounds, and returns the
  /// user's answer: true when they allowed notifications. Without a dialog, when the user decided
  /// before, it returns that decision.
  ///
  /// - Throws: what the system answers when it cannot ask.
  func requestAuthorization() async throws -> Bool
}

/// What the user allows the app's notifications to do, as `UNNotificationSettings` says it.
public struct NotificationSettingsSnapshot: Sendable, Hashable {
  /// `UNAuthorizationStatus`, which the app reads.
  public enum Authorization: Sendable, Hashable, CaseIterable {
    /// The user has not been asked yet: asking shows the system dialog.
    case notDetermined
    /// The user does not allow notifications.
    case denied
    /// The user allows notifications.
    case authorized
    /// Notifications go to Notification Center quietly until the user decides.
    case provisional
    /// An App Clip's notifications for a limited time.
    case ephemeral
  }

  public var authorization: Authorization

  /// The alert setting (`UNNotificationSettings.alertSetting`) is on: the notifications show on
  /// the lock screen, in Notification Center or as banners, in at least one of them.
  public var alertsEnabled: Bool

  public init(authorization: Authorization, alertsEnabled: Bool) {
    self.authorization = authorization
    self.alertsEnabled = alertsEnabled
  }

  /// Whether the user lets the app post notifications at all: Android's `POST_NOTIFICATIONS`
  /// granted and `areNotificationsEnabled()`.
  public var allowsNotifications: Bool {
    switch authorization {
    case .authorized, .provisional, .ephemeral: true
    case .notDetermined, .denied: false
    }
  }

  /// Whether a notification the app posts shows somewhere: allowed, and its alerts on, as an
  /// Android notification shows while its channel is not set to off.
  public var showsNotifications: Bool { allowsNotifications && alertsEnabled }
}

/// A local notification of one `NotificationKind` (`docs/protocols/push.md`, "What a woken app
/// does"): one fixed text and nothing else.
public struct LocalNotification: Sendable, Hashable {
  /// The kind's own identifier, so a new one replaces the one on screen.
  public var identifier: String
  /// The kind it announces, which the tap routes by.
  public var kind: NotificationKind
  /// The kind's fixed text, the notification's body, as in a wake alert.
  public var body: String
  /// The kind's thread, so Notification Center groups each kind apart.
  public var threadIdentifier: String
  /// Whether it alerts: the default sound and an active interruption. Otherwise it shows
  /// passively, without a sound, lighting the screen or a banner.
  public var alerts: Bool

  public init(
    identifier: String, kind: NotificationKind, body: String, threadIdentifier: String,
    alerts: Bool
  ) {
    self.identifier = identifier
    self.kind = kind
    self.body = body
    self.threadIdentifier = threadIdentifier
    self.alerts = alerts
  }
}

/// A notification the system shows at a date, with a category of its own: the backup reminder and
/// the reminder of a note. Not one of the `NotificationKind`s: it names no kind, so a tap on it
/// routes by its category and never as a chat, a connection or a whistle.
public struct ScheduledNotification: Sendable, Hashable {
  /// The request's identifier, so a new one replaces the one waiting.
  public var identifier: String
  /// The category the tap routes by.
  public var categoryIdentifier: String
  /// The thread, so Notification Center groups it apart from every kind.
  public var threadIdentifier: String
  public var title: String
  public var body: String
  /// When the system shows it.
  public var fireDate: Date
  /// Whether it alerts: the default sound and an active interruption. Otherwise it waits in
  /// Notification Center without lighting the screen.
  public var alerts: Bool
  /// What the tap reads. Never the text of anything.
  public var userInfo: [String: String]
  /// How the system repeats it from its date on: by the time of day, by the weekday and time of
  /// day, or by the day of the month and time of day. `none` shows it once.
  public var repeats: ReminderRepeat

  public init(
    identifier: String, categoryIdentifier: String, threadIdentifier: String, title: String,
    body: String, fireDate: Date, alerts: Bool = false, userInfo: [String: String] = [:],
    repeats: ReminderRepeat = .none
  ) {
    self.identifier = identifier
    self.categoryIdentifier = categoryIdentifier
    self.threadIdentifier = threadIdentifier
    self.title = title
    self.body = body
    self.fireDate = fireDate
    self.alerts = alerts
    self.userInfo = userInfo
    self.repeats = repeats
  }
}

/// One of the app's notifications on screen, as the notifier reads it.
public struct DeliveredNotification: Sendable, Hashable {
  /// The request's identifier.
  public var identifier: String
  /// What it shows when it is a wake alert the notification service extension delivered
  /// (`WakeContent.alert(of:)`), or nil for any other notification.
  public var wakeAlert: WakeAlert?
  /// When it went on screen.
  public var date: Date
  /// The kinds of a wake alert that waited on screen before it (`WakeContent.olderKey`).
  public var olderKinds: Set<NotificationKind>

  public init(
    identifier: String, wakeAlert: WakeAlert? = nil, date: Date = .distantPast,
    olderKinds: Set<NotificationKind> = []
  ) {
    self.identifier = identifier
    self.wakeAlert = wakeAlert
    self.date = date
    self.olderKinds = olderKinds
  }
}

/// `UserNotificationCenter` over the app's `UNUserNotificationCenter`.
///
/// Constructing it asks the system nothing. `UNUserNotificationCenter` may be called from any
/// thread, so the one value this type keeps is safe to share.
public final class SystemUserNotificationCenter: UserNotificationCenter, @unchecked Sendable {
  /// The `userInfo` key of a local notification's kind: its raw value, which the tap routes by.
  /// Not `WakeContent.kindsKey`, which marks a wake alert for the notification service extension.
  public static let kindKey = "nyx.kind"

  /// What the permission dialog asks for: alerts and sounds. No badge: no notification carries a
  /// count.
  static let authorizationOptions: UNAuthorizationOptions = [.alert, .sound]

  private let center: UNUserNotificationCenter

  /// The center of the app: `UNUserNotificationCenter.current()`, which the app passes.
  public init(center: UNUserNotificationCenter) {
    self.center = center
  }

  public func settings() async -> NotificationSettingsSnapshot {
    await withCheckedContinuation { continuation in
      center.getNotificationSettings { settings in
        continuation.resume(
          returning: Self.snapshot(
            authorizationStatus: settings.authorizationStatus,
            alertSetting: settings.alertSetting))
      }
    }
  }

  public func add(_ notification: LocalNotification) async throws {
    let request = Self.request(for: notification)
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      center.add(request) { error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume()
        }
      }
    }
  }

  public func schedule(_ notification: ScheduledNotification) async throws {
    let request = Self.request(for: notification)
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      center.add(request) { error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume()
        }
      }
    }
  }

  public func pendingIdentifiers() async -> [String] {
    await withCheckedContinuation { continuation in
      center.getPendingNotificationRequests { requests in
        continuation.resume(returning: requests.map(\.identifier))
      }
    }
  }

  public func deliveredNotifications() async -> [DeliveredNotification] {
    await withCheckedContinuation { continuation in
      center.getDeliveredNotifications { notifications in
        continuation.resume(
          returning: notifications.map { Self.delivered($0.request, at: $0.date) })
      }
    }
  }

  public func removeNotifications(withIdentifiers identifiers: [String]) {
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
  }

  public func removePendingNotifications(withIdentifiers identifiers: [String]) {
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
  }

  public func requestAuthorization() async throws -> Bool {
    try await OwnSystemUIPresence.shared.during {
      try await withCheckedThrowingContinuation { continuation in
        center.requestAuthorization(options: Self.authorizationOptions) { granted, error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume(returning: granted)
          }
        }
      }
    }
  }

  // MARK: - Mapping

  /// The settings the system reports as `authorizationStatus` and `alertSetting`. A status this
  /// app does not know reads as denied, and an alert setting other than enabled as off.
  static func snapshot(
    authorizationStatus: UNAuthorizationStatus, alertSetting: UNNotificationSetting
  ) -> NotificationSettingsSnapshot {
    let authorization: NotificationSettingsSnapshot.Authorization =
      switch authorizationStatus {
      case .notDetermined: .notDetermined
      case .denied: .denied
      case .authorized: .authorized
      case .provisional: .provisional
      case .ephemeral: .ephemeral
      @unknown default: .denied
      }
    return NotificationSettingsSnapshot(
      authorization: authorization, alertsEnabled: alertSetting == .enabled)
  }

  /// The request that shows `notification` at once: its text as the body, with no title, no
  /// subtitle, no badge, no attachment and no action, its kind in `userInfo` under `kindKey`, and
  /// the default sound and an active interruption when it alerts, no sound and a passive one
  /// otherwise.
  static func request(for notification: LocalNotification) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = ""
    content.subtitle = ""
    content.body = notification.body
    content.threadIdentifier = notification.threadIdentifier
    content.userInfo = [kindKey: notification.kind.rawValue]
    content.sound = notification.alerts ? .default : nil
    content.interruptionLevel = notification.alerts ? .active : .passive
    return UNNotificationRequest(
      identifier: notification.identifier, content: content, trigger: nil)
  }

  /// The request that shows `notification` at its date: its title and text, its category and its
  /// thread, its `userInfo` and nothing else: no kind, no badge, no attachment and no action. It
  /// alerts with the default sound when it says so, and otherwise is passive, so it waits in
  /// Notification Center without lighting the screen, as Android's low-priority reminder does.
  ///
  /// The trigger names the date on the Gregorian calendar of `timeZone`, the phone's, to the
  /// second, and fires once; a repeating notification names only the parts of the date that come
  /// round (`ReminderRepeat`) and repeats.
  static func request(
    for notification: ScheduledNotification, timeZone: TimeZone = .current
  ) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = notification.title
    content.body = notification.body
    content.threadIdentifier = notification.threadIdentifier
    content.categoryIdentifier = notification.categoryIdentifier
    content.userInfo = notification.userInfo
    content.sound = notification.alerts ? .default : nil
    content.interruptionLevel = notification.alerts ? .active : .passive
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts: Set<Calendar.Component> =
      switch notification.repeats {
      case .none: [.year, .month, .day, .hour, .minute, .second]
      case .daily: [.hour, .minute]
      case .weekly: [.weekday, .hour, .minute]
      case .monthly: [.day, .hour, .minute]
      }
    var components = calendar.dateComponents(parts, from: notification.fireDate)
    components.calendar = calendar
    return UNNotificationRequest(
      identifier: notification.identifier, content: content,
      trigger: UNCalendarNotificationTrigger(
        dateMatching: components, repeats: notification.repeats != .none))
  }

  /// The notification on screen of `request`, a wake alert when its content says so.
  static func delivered(_ request: UNNotificationRequest, at date: Date) -> DeliveredNotification {
    DeliveredNotification(
      identifier: request.identifier, wakeAlert: WakeContent.alert(of: request.content), date: date,
      // Read at the alert's own time: only what it took over
      olderKinds: WakeContent.older(in: request.content, deliveredAt: date, now: date))
  }
}
