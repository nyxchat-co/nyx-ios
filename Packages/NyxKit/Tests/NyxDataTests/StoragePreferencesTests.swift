import Foundation
import NyxDomain
import Testing

@testable import NyxData

/// `StoragePreferences` over a suite of its own: the plain settings the background auto-delete
/// reads before there is a session, and the backup reminder's. nyx-android's `StoragePreferences`
/// has no test; these cases are iOS's own.
@Suite
struct StoragePreferencesTests {
  private let suite = "StoragePreferencesTests-\(UUID().uuidString)"

  private func preferences() throws -> StoragePreferences {
    StoragePreferences(defaults: try #require(UserDefaults(suiteName: suite)))
  }

  @Test("should read the defaults before anything was saved")
  func defaults() throws {
    let preferences = try preferences()

    #expect(preferences.autoDeletePeriod() == .off)
    #expect(preferences.lowSpaceDismissedAt() == nil)
    #expect(preferences.lastAutoDeleteAt() == nil)
  }

  @Test(
    "should read the reminder as monthly, with no backup and no start, before anything was saved")
  func reminderDefaults() throws {
    let preferences = try preferences()

    #expect(preferences.interval() == .monthly)
    #expect(preferences.lastBackupAt() == nil)
    #expect(preferences.startedAt() == nil)
    #expect(preferences.lastRemindedAt() == nil)
    #expect(preferences.pendingRemindedAt() == nil)
  }

  @Test("should keep each reminder setting across instances over the same suite")
  func reminderPersists() throws {
    try preferences().setInterval(.weekly)
    try preferences().setLastBackupAt(1_700_000_000_123)
    try preferences().setStartedAt(1_700_000_000_456)
    try preferences().setLastRemindedAt(9_000_000_000_000)
    try preferences().setPendingRemindedAt(9_000_000_000_001)

    let read = try preferences()
    #expect(read.interval() == .weekly)
    #expect(read.lastBackupAt() == 1_700_000_000_123)
    #expect(read.startedAt() == 1_700_000_000_456)
    #expect(read.lastRemindedAt() == 9_000_000_000_000)
    #expect(read.pendingRemindedAt() == 9_000_000_000_001)
  }

  @Test("should forget the pending reminder alone when it is cleared")
  func clearsThePendingReminder() throws {
    let preferences = try preferences()
    preferences.setLastRemindedAt(5)
    preferences.setPendingRemindedAt(6)

    preferences.clearPendingRemindedAt()

    #expect(preferences.pendingRemindedAt() == nil)
    #expect(preferences.lastRemindedAt() == 5)
  }

  @Test("should keep a reminder that is off, which is not the default")
  func reminderOffPersists() throws {
    try preferences().setInterval(.off)

    #expect(try preferences().interval() == .off)
  }

  @Test("should store the reminder under the keys and names Android's file does")
  func reminderKeysAndNames() throws {
    let preferences = try preferences()
    preferences.setInterval(.weekly)
    preferences.setLastBackupAt(1)
    preferences.setStartedAt(2)
    preferences.setLastRemindedAt(3)
    preferences.setPendingRemindedAt(4)

    let defaults = try #require(UserDefaults(suiteName: suite))
    #expect(defaults.string(forKey: "backup_reminder_interval") == "WEEKLY")
    #expect(defaults.object(forKey: "last_backup_at") as? Int64 == 1)
    #expect(defaults.object(forKey: "backup_reminder_started_at") as? Int64 == 2)
    #expect(defaults.object(forKey: "backup_last_reminded_at") as? Int64 == 3)
    #expect(defaults.object(forKey: "backup_reminder_pending_at") as? Int64 == 4)
  }

  @Test("should read a reminder interval this build does not know as monthly")
  func unknownIntervalIsMonthly() throws {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set("DAILY", forKey: "backup_reminder_interval")

    #expect(try preferences().interval() == .monthly)
  }

  @Test("should keep a time past 32 bits whole")
  func keepsALongTime() throws {
    try preferences().setLastBackupAt(Int64.max)

    #expect(try preferences().lastBackupAt() == Int64.max)
  }

  @Test("should keep each setting across instances over the same suite")
  func persists() throws {
    try preferences().setAutoDeletePeriod(.days90)
    try preferences().setLowSpaceDismissedAt(1_700_000_000_123)
    try preferences().setLastAutoDeleteAt(9_000_000_000_000)
    try preferences().dismiss(build: 42)

    let read = try preferences()
    #expect(read.autoDeletePeriod() == .days90)
    #expect(read.lowSpaceDismissedAt() == 1_700_000_000_123)
    #expect(read.lastAutoDeleteAt() == 9_000_000_000_000)
    #expect(read.dismissedBuild() == 42)
  }

  @Test("should store the period under its Kotlin name, as Android's file does")
  func storesTheName() throws {
    try preferences().setAutoDeletePeriod(.year1)

    let defaults = try #require(UserDefaults(suiteName: suite))
    #expect(defaults.string(forKey: "auto_delete_period") == "YEAR_1")
  }

  @Test("should read a period this build does not know as off")
  func unknownPeriodIsOff() throws {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set("DAYS_7", forKey: "auto_delete_period")

    #expect(try preferences().autoDeletePeriod() == .off)
  }

  @Test("should forget every setting when cleared, as the wipe of a phone asks")
  func clearsEverything() throws {
    let preferences = try preferences()
    preferences.setAutoDeletePeriod(.days30)
    preferences.setLowSpaceDismissedAt(1_700_000_000_123)
    preferences.setLastAutoDeleteAt(9_000_000_000_000)
    preferences.setInterval(.off)
    preferences.setLastBackupAt(1_700_000_000_123)
    preferences.setStartedAt(1_700_000_000_456)
    preferences.setLastRemindedAt(9_000_000_000_000)
    preferences.setPendingRemindedAt(9_000_000_000_001)
    preferences.dismiss(build: 42)

    preferences.clear()

    #expect(preferences.autoDeletePeriod() == .off)
    #expect(preferences.lowSpaceDismissedAt() == nil)
    #expect(preferences.lastAutoDeleteAt() == nil)
    #expect(preferences.interval() == .monthly)
    #expect(preferences.lastBackupAt() == nil)
    #expect(preferences.startedAt() == nil)
    #expect(preferences.lastRemindedAt() == nil)
    #expect(preferences.pendingRemindedAt() == nil)
    #expect(preferences.dismissedBuild() == 0)
    #expect(try self.preferences().autoDeletePeriod() == .off)
    #expect(try self.preferences().startedAt() == nil)
  }
}
