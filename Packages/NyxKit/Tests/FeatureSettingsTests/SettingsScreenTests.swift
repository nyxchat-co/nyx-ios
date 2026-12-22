import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureSettings

/// The Settings tab read through its view tree, which `SettingsUITests` and `AppLockUITests` read
/// on the simulator: the rows that open another screen, the backup
/// reminder's row, the lock timeout and the language picker. The screen is driven through the real
/// `SettingsViewModel` and `BackupReminderViewModel` over the fakes of the view model tests; no
/// test boots the app.
///
/// A row that leaves the tab sends its event through the view model, and the screen's `.task`
/// routes it, which an unhosted tree never runs: those tests read the event from the view model's
/// stream and hand it to the `SettingsEventRouter` the screen builds. What a full app run alone
/// shows is the relaunch each UI test ends with, and the tabs and texts of the whole app turning
/// Serbian when the language is picked.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsScreenTests {
  private let fixture = SettingsFixture()
  private let settings = InMemoryStorageSettings()
  private let reminder: BackupReminderViewModel
  private let opened = Recorder<String>()
  private let themeMode = ThemeModeStore(preferences: InMemoryAutoDownloadPreferences())

  init() {
    let clock = FixedClock(now: 5_000)
    reminder = BackupReminderViewModel(
      getInterval: GetBackupReminderIntervalUseCase(settings: settings),
      startReminder: StartBackupReminderUseCase(settings: settings, clock: clock),
      setInterval: SetBackupReminderIntervalUseCase(
        settings: settings, clock: clock, scheduler: CountingScheduler()))
  }

  /// The tab over a loaded view model, as it is once its screen has appeared and read.
  private func screen(_ viewModel: SettingsViewModel) -> SettingsScreen {
    reminder.onAppear()
    return SettingsScreen(
      viewModel: viewModel, backupReminder: reminder,
      appearance: AppearanceViewModel(store: themeMode),
      onChangePin: { opened.append("changePin") }, onDuressPin: { opened.append("duressPin") },
      onSecretCode: { opened.append("secretCode") }, onStorage: { opened.append("storage") },
      onTerms: { opened.append("terms") }, onCreateBackup: { opened.append("createBackup") },
      onTransfer: { opened.append("transfer") }, onPrivacyLevel: { opened.append("privacyLevel") },
      onLicences: { opened.append("licences") }, onDiagnostics: { opened.append("diagnostics") })
  }

  // MARK: Rows that open a screen

  @Test("should hand the shell Create backup, Transfer and Terms from their rows, and nothing else")
  func rowsOpenTheirScreens() async throws {
    let viewModel = await fixture.loadedViewModel()
    let view = screen(viewModel)

    try view.inspect().find(button: L10n.string(.backupSettingsCreate)).tap()
    try view.inspect().find(button: L10n.string(.backupSettingsTransfer)).tap()

    // Terms and Change PIN go through the view model's events, one at a time: the stream keeps
    // the newest only
    var events = viewModel.events.makeAsyncIterator()
    try view.inspect().find(button: L10n.string(.settingsAboutTerms)).tap()
    let first = await events.next()
    try view.inspect().find(button: L10n.string(.settingsSecurityChangePin)).tap()
    let second = await events.next()

    #expect(opened.values == ["createBackup", "transfer"])
    #expect(first == .navigateToTerms)
    #expect(second == .navigateToChangePin)
  }

  @Test("should open Storage from its row: the view model sends the event the router takes")
  func storageRowOpensStorage() async throws {
    let viewModel = await fixture.loadedViewModel()
    var events = viewModel.events.makeAsyncIterator()

    try screen(viewModel).inspect().find(button: L10n.string(.storageSettingsRow)).tap()

    let event = try #require(await events.next())
    #expect(event == .navigateToStorage)
    await SettingsEventRouter(
      device: FakeBiometricsDevice(), openURL: { _ in true },
      onChangePin: {}, onDuressPin: {}, onSecretCode: {}, onStorage: { opened.append("storage") },
      onTerms: {}
    ).handle(event, viewModel: viewModel)
    #expect(opened.values == ["storage"])
  }

  @Test("should open the Privacy level screen from the Privacy section, once per tap")
  func privacyLevelRowOpensItsScreen() async throws {
    let tree = try screen(await fixture.loadedViewModel()).inspect()

    _ = try tree.find(text: L10n.string(.privacyLevelRowDescription))
    try tree.find(button: L10n.string(.privacyLevelTitle)).tap()

    #expect(opened.values == ["privacyLevel"])
  }

  @Test("should open the licences from the About section, beside Terms")
  func licencesRowOpensLicences() async throws {
    let tree = try screen(await fixture.loadedViewModel()).inspect()

    try tree.find(button: L10n.string(.settingsAboutLicences)).tap()

    #expect(opened.values == ["licences"])
  }

  @Test("should open the diagnostics from the About section, after Licences")
  func diagnosticsRowOpensDiagnostics() async throws {
    let tree = try screen(await fixture.loadedViewModel()).inspect()

    try tree.find(button: L10n.string(.diagSendLabel)).tap()

    #expect(opened.values == ["diagnostics"])
  }

  @Test("should open the secret code from its row, which reads the same whether one is set or not")
  func secretCodeRowOpensSecretCode() async throws {
    let viewModel = await fixture.loadedViewModel()
    var events = viewModel.events.makeAsyncIterator()

    try screen(viewModel).inspect().find(button: L10n.string(.settingsSecuritySecretCode)).tap()

    let event = try #require(await events.next())
    #expect(event == .navigateToSecretCode)
    await SettingsEventRouter(
      device: FakeBiometricsDevice(), openURL: { _ in true },
      onChangePin: {}, onDuressPin: {}, onSecretCode: { opened.append("secretCode") },
      onStorage: {}, onTerms: {}
    ).handle(event, viewModel: viewModel)
    #expect(opened.values == ["secretCode"])
  }

  @Test("should show the version row as information only: no chevron promise, no tap")
  func versionRowIsDisabled() async throws {
    let tree = try screen(await fixture.loadedViewModel()).inspect()

    #expect(try tree.find(button: L10n.string(.settingsAboutVersion)).isDisabled())
    #expect(try !tree.find(button: L10n.string(.settingsAboutTerms)).isDisabled())
  }

  // MARK: Backup reminder

  @Test("should show the reminder row as Monthly, then Weekly once the sheet's choice is made")
  func reminderRowFollowsTheChoice() async throws {
    let viewModel = await fixture.loadedViewModel()
    let view = screen(viewModel)
    let label = L10n.string(.backupReminderLabel)
    _ = try view.inspect().find(button: label).find(text: L10n.string(.backupReminderMonthly))

    try view.inspect().find(button: label).tap()
    #expect(reminder.state.isChoosing)
    try view.inspect().find(button: L10n.string(.backupReminderWeekly)).tap()

    #expect(!reminder.state.isChoosing)
    #expect(settings.reminderInterval == .weekly)
    let row = try view.inspect().find(button: label)
    _ = try row.find(text: L10n.string(.backupReminderWeekly))
    #expect(throws: (any Error).self) { try row.find(text: L10n.string(.backupReminderMonthly)) }
  }

  // MARK: Lock after

  @Test("should show Lock after as 30 seconds once that rung is picked in its sheet, and save it")
  func lockAfterShowsThePickedRung() async throws {
    let viewModel = await fixture.loadedViewModel()
    let view = screen(viewModel)
    let label = L10n.string(.settingsSecurityLockAfter)
    let thirty = AppLockTimeout.thirtySeconds.label
    _ = try view.inspect().find(button: label).find(text: AppLockTimeout.oneMinute.label)

    try view.inspect().find(button: label).tap()
    try view.inspect().find(button: thirty).tap()
    await advanceUntilIdle(viewModel)

    #expect(!viewModel.state.showLockTimeoutModal)
    _ = try view.inspect().find(button: label).find(text: thirty)
    #expect(fixture.setAppLockTimeout.calls.map(\.timeout) == [.thirtySeconds])
  }

  // MARK: Media quality

  @Test("should show Media quality as Standard, then HD once that level is picked in its sheet")
  func mediaQualityShowsThePickedLevel() async throws {
    let viewModel = await fixture.loadedViewModel()
    let view = screen(viewModel)
    let label = L10n.string(.settingsMediaQuality)
    _ = try view.inspect().find(text: L10n.string(.settingsChatsSection))
    _ = try view.inspect().find(text: L10n.string(.settingsMediaQualityDescription))
    _ = try view.inspect().find(button: label).find(text: MediaQuality.standard.label)

    try view.inspect().find(button: label).tap()
    #expect(viewModel.state.showMediaQualityModal)
    // Both levels are offered in the sheet
    _ = try view.inspect().find(button: MediaQuality.standard.label)
    try view.inspect().find(button: MediaQuality.hd.label).tap()

    #expect(!viewModel.state.showMediaQualityModal)
    _ = try view.inspect().find(button: label).find(text: MediaQuality.hd.label)
    #expect(fixture.setMediaQuality.calls == [.hd])
  }

  // MARK: Language

  @Test("should offer the languages, mark the picked one on the row and set it")
  func languagePickerRelabelsTheRow() async throws {
    let viewModel = await fixture.loadedViewModel()
    let view = screen(viewModel)
    let label = L10n.string(.settingsLanguageLabel)
    _ = try view.inspect().find(button: label).find(text: SettingsFixture.english.displayName)

    try view.inspect().find(button: label).tap()
    #expect(viewModel.state.showLanguageModal)
    try view.inspect().find(button: SettingsFixture.serbian.displayName).tap()
    await advanceUntilIdle(viewModel)

    #expect(!viewModel.state.showLanguageModal)
    _ = try view.inspect().find(button: label).find(text: SettingsFixture.serbian.displayName)
    #expect(fixture.setLanguage.calls.map(\.languageCode) == ["sr"])
  }

  // MARK: Appearance

  @Test("should offer the three palettes under Appearance, Dark chosen, and apply a tap at once")
  func appearanceCardsApplyAtOnce() async throws {
    let viewModel = await fixture.loadedViewModel()
    let view = screen(viewModel)
    _ = try view.inspect().find(text: L10n.string(.appearanceSettingsSection))
    for key in [L10nKey.appearanceThemeSystem, .appearanceThemeDark, .appearanceThemeLight] {
      _ = try view.inspect().find(text: L10n.string(key))
    }
    #expect(themeMode.mode == .dark)

    try view.inspect().find(
      ViewType.Button.self,
      where: { try $0.accessibilityIdentifier() == NyxTestTags.themeCard(.light) }
    ).tap()

    #expect(themeMode.mode == .light)
  }
}
