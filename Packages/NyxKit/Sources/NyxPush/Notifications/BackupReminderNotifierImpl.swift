import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n

/// `BackupReminderNotifier` over the system's notifications: nyx-android's
/// `BackupReminderNotifierImpl`, which posts the reminder on a channel of its own.
///
/// The reminder is one notification under an identifier, a category and a thread of its own, set
/// for the instant the plan names (`UNCalendarNotificationTrigger`), so it never replaces or joins
/// a kind's notification (`SystemIncomingNotifier`) and a tap on it is told apart by its category
/// (`categoryIdentifier`). The text is generic and in the app's language: "Time to back up" and
/// how many days since the last backup, or that there is none. It names no account, no contact and
/// no message, and carries no count but the days. It is set in the language of the plan, and the
/// next plan, at the next PIN, sets it again in the language then.
///
/// It reads what the user allows and never asks: it does not raise the permission dialog, which
/// belongs to the setup and to Settings (`NotificationPermissionRequester`). A user who has not
/// allowed notifications gets no reminder, and none is set for them.
///
/// `schedule` replaces the pending reminder and leaves the one on screen, which the user has not
/// acted on yet: the next one that shows replaces it under the same identifier, and `cancel` takes
/// both back, as when a backup was made since. The calls never throw.
public final class BackupReminderNotifierImpl: BackupReminderNotifier, Sendable {
  /// The reminder's request identifier.
  public static let identifier = "nyx.backup-reminder"

  /// The reminder's category, which the tap is routed by.
  public static let categoryIdentifier = "com.nyx.nyxchat.backup-reminder"

  /// The reminder's thread.
  static let threadIdentifier = SystemIncomingNotifier.threadPrefix + "backup-reminder"

  private let center: any UserNotificationCenter
  private let localizer: Localizer
  private let log: NyxLog

  /// The notifier of `center`, with the texts of `localizer`.
  public convenience init(center: any UserNotificationCenter, localizer: Localizer = .shared) {
    self.init(center: center, localizer: localizer, log: NyxLog(.push))
  }

  init(center: any UserNotificationCenter, localizer: Localizer, log: NyxLog) {
    self.center = center
    self.localizer = localizer
    self.log = log
  }

  public func schedule(_ decision: ReminderDecision, at showAt: Int64) async -> Bool {
    let body: String
    switch decision {
    case .nothing:
      return false
    case .neverBackedUp:
      body = localizer.string(.backupReminderNever)
    case .daysSinceBackup(let days):
      body = localizer.plural(.backupReminderDaysAgo, count: days)
    }
    center.removePendingNotifications(withIdentifiers: [Self.identifier])
    guard await center.settings().showsNotifications else { return false }
    let notification = ScheduledNotification(
      identifier: Self.identifier, categoryIdentifier: Self.categoryIdentifier,
      threadIdentifier: Self.threadIdentifier, title: localizer.string(.backupReminderTitle),
      body: body, fireDate: Date(timeIntervalSince1970: Double(showAt) / 1_000))
    do {
      try await center.schedule(notification)
      return true
    } catch {
      // The type only
      log.warning("Backup reminder not set: \(errorTypeName(error))")
      return false
    }
  }

  public func cancel() async {
    center.removeNotifications(withIdentifiers: [Self.identifier])
  }
}
