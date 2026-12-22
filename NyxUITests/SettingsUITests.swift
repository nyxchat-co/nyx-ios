import XCTest

/// Settings that outlive a relaunch: the app's language, kept in the app group's defaults and the
/// encrypted preferences.
final class SettingsUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// "Create backup file" in Settings' Backup and transfer section opens its screen, which asks for
  /// the PIN before it shows the recovery phrase.
  @MainActor
  func testCreateBackupOpensFromSettings() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()
    nyx.openTab(UIText.tabSettings)

    let row = nyx.button(UIText.backupSettingsCreate)
    nyx.scrollAboveTabBar(row)
    nyx.tap(row)

    nyx.expect(nyx.button(UIText.backupCreateStart))
  }

  /// "Remind me to back up" starts monthly; weekly, picked in its sheet, is still weekly after a
  /// relaunch.
  @MainActor
  func testBackupReminderStaysAfterARelaunch() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()
    nyx.openTab(UIText.tabSettings)

    let row = nyx.button(UIText.backupReminderLabel)
    nyx.scrollAboveTabBar(row)
    nyx.expect(row, labelContaining: UIText.backupReminderMonthly)
    nyx.tap(row)
    nyx.tap(nyx.button(UIText.backupReminderWeekly))
    nyx.expect(row, labelContaining: UIText.backupReminderWeekly)

    nyx.relaunch()
    nyx.logIn()
    nyx.openTab(UIText.tabSettings)

    let reopened = nyx.button(UIText.backupReminderLabel)
    nyx.scrollAboveTabBar(reopened)
    nyx.expect(reopened, labelContaining: UIText.backupReminderWeekly)
  }

  /// Settings opens Storage, which reads the usage and offers what frees space, and the back
  /// arrow comes back to Settings.
  @MainActor
  func testStorageOpensFromSettingsAndGoesBack() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()
    nyx.openTab(UIText.tabSettings)

    let storage = nyx.button(UIText.storageRow)
    nyx.scrollAboveTabBar(storage)
    nyx.tap(storage)
    nyx.expect(text: UIText.storageSubtitle)
    // Only once the usage is read
    nyx.expect(text: UIText.storageActionsTitle)

    nyx.tap(nyx.button(UIText.goBack))

    nyx.expectGone(nyx.element(containing: UIText.storageSubtitle))
    nyx.expect(text: UIText.appLanguage)
  }

  /// The language picked in Settings changes the app at once and stays picked after a relaunch,
  /// over the system's English.
  @MainActor
  func testPickedLanguageStaysAfterARelaunch() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()
    nyx.openTab(UIText.tabSettings)

    nyx.tap(nyx.button(UIText.appLanguage))
    nyx.tap(nyx.button(UIText.serbian))
    nyx.expect(nyx.button(UIText.tabSettingsSerbian))
    nyx.expect(text: UIText.appLanguageSerbian)

    nyx.relaunch()
    nyx.expect(text: UIText.loginInstructionSerbian)
    nyx.enterPin(AppUnderTest.pin)
    nyx.expect(nyx.button(UIText.tabChatsSerbian))
    nyx.openTab(UIText.tabSettingsSerbian)

    nyx.expect(text: UIText.appLanguageSerbian)
  }
}
