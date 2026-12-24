import Foundation
import NyxDomain

/// The settings of Storage and of the backup reminder in a plain preferences file: nyx-android's
/// `StoragePreferences` (`nyx_storage_settings`), and the build whose update banner was closed,
/// which Android keeps in a file of its own (`nyx_flexible_update`).
///
/// Not the Keychain item that holds `SecurePreferences`: the background auto-delete reads the
/// period before it knows whether there is a session, the reminder is planned without one, and
/// nothing here is secret: a choice or a time, never a name, a key or a message. The suite is
/// readable while the device is locked. An enum is stored by its name; a name this build does not
/// know reads as the default.
public final class StoragePreferences: StorageSettings, BackupReminderSettings, UpdateDismissals,
  @unchecked Sendable
{
  /// The suite of the app's settings; a test gives its own.
  public static let suiteName = "nyx_storage_settings"

  static let autoDeletePeriodKey = "auto_delete_period"
  static let lowSpaceDismissedAtKey = "low_space_dismissed_at"
  static let lastAutoDeleteAtKey = "last_auto_delete_at"
  static let reminderIntervalKey = "backup_reminder_interval"
  static let lastBackupAtKey = "last_backup_at"
  static let reminderStartedAtKey = "backup_reminder_started_at"
  static let lastRemindedAtKey = "backup_last_reminded_at"
  static let pendingRemindedAtKey = "backup_reminder_pending_at"
  static let backupOutdatedAtKey = "backup_outdated_at"
  static let dismissedUpdateBuildKey = "dismissed_update_build"

  /// Every key of the file, which `clear()` forgets.
  static let allKeys = [
    autoDeletePeriodKey, lowSpaceDismissedAtKey, lastAutoDeleteAtKey, reminderIntervalKey,
    lastBackupAtKey, reminderStartedAtKey, lastRemindedAtKey, pendingRemindedAtKey,
    backupOutdatedAtKey, dismissedUpdateBuildKey,
  ]

  // UserDefaults is safe to call from any thread; Foundation does not mark it Sendable
  private let defaults: UserDefaults

  /// The settings in `defaults`; the app's suite when nil.
  public init(defaults: UserDefaults? = nil) {
    self.defaults = defaults ?? UserDefaults(suiteName: Self.suiteName) ?? .standard
  }

  public func autoDeletePeriod() -> AutoDeletePeriod {
    defaults.string(forKey: Self.autoDeletePeriodKey).flatMap(AutoDeletePeriod.init(rawValue:))
      ?? .off
  }

  public func setAutoDeletePeriod(_ period: AutoDeletePeriod) {
    defaults.set(period.rawValue, forKey: Self.autoDeletePeriodKey)
  }

  public func lowSpaceDismissedAt() -> Int64? { value(Self.lowSpaceDismissedAtKey) }

  public func setLowSpaceDismissedAt(_ at: Int64) {
    defaults.set(NSNumber(value: at), forKey: Self.lowSpaceDismissedAtKey)
  }

  public func lastAutoDeleteAt() -> Int64? { value(Self.lastAutoDeleteAtKey) }

  public func setLastAutoDeleteAt(_ at: Int64) {
    defaults.set(NSNumber(value: at), forKey: Self.lastAutoDeleteAtKey)
  }

  /// Monthly until the user chooses otherwise.
  public func interval() -> BackupReminderInterval {
    defaults.string(forKey: Self.reminderIntervalKey).flatMap(
      BackupReminderInterval.init(rawValue:))
      ?? .monthly
  }

  public func setInterval(_ interval: BackupReminderInterval) {
    defaults.set(interval.rawValue, forKey: Self.reminderIntervalKey)
  }

  public func lastBackupAt() -> Int64? { value(Self.lastBackupAtKey) }

  public func setLastBackupAt(_ at: Int64) {
    defaults.set(NSNumber(value: at), forKey: Self.lastBackupAtKey)
  }

  public func startedAt() -> Int64? { value(Self.reminderStartedAtKey) }

  public func setStartedAt(_ at: Int64) {
    defaults.set(NSNumber(value: at), forKey: Self.reminderStartedAtKey)
  }

  public func lastRemindedAt() -> Int64? { value(Self.lastRemindedAtKey) }

  public func setLastRemindedAt(_ at: Int64) {
    defaults.set(NSNumber(value: at), forKey: Self.lastRemindedAtKey)
  }

  public func pendingRemindedAt() -> Int64? { value(Self.pendingRemindedAtKey) }

  public func setPendingRemindedAt(_ at: Int64) {
    defaults.set(NSNumber(value: at), forKey: Self.pendingRemindedAtKey)
  }

  public func clearPendingRemindedAt() {
    defaults.removeObject(forKey: Self.pendingRemindedAtKey)
  }

  public func outdatedAt() -> Int64? { value(Self.backupOutdatedAtKey) }

  public func setOutdatedAt(_ at: Int64?) {
    defaults.set(at.map { NSNumber(value: $0) }, forKey: Self.backupOutdatedAtKey)
  }

  public func dismissedBuild() -> Int {
    defaults.integer(forKey: Self.dismissedUpdateBuildKey)
  }

  public func dismiss(build: Int) {
    defaults.set(build, forKey: Self.dismissedUpdateBuildKey)
  }

  /// Forgets every setting, for the wipe of a phone: the next account on it starts with auto-delete
  /// off and a reminder that has not started counting, as the shared-preferences file Android's
  /// wipe deletes does. The daily task that was pending is taken back by
  /// `BackgroundStorageWorkScheduler.refresh()`, which finds the period off, and the reminder that
  /// was set by the plan it asks for, which finds no count.
  public func clear() {
    for key in Self.allKeys {
      defaults.removeObject(forKey: key)
    }
  }

  /// The number stored under `key`, nil when none is.
  private func value(_ key: String) -> Int64? {
    (defaults.object(forKey: key) as? NSNumber)?.int64Value
  }
}
