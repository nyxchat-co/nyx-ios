import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureSettings

/// `BackupReminderViewModel`, the "Remind me to back up" row of Settings. nyx-android's
/// `BackupReminderViewModel` has no test of its own, so these are iOS's, and `docs/parity.md`
/// (Storage, Backup reminder) names them.
@MainActor
@Suite
struct BackupReminderViewModelTests {
  private let settings = InMemoryStorageSettings()
  private let scheduler = CountingScheduler()
  private let clock = FixedClock(now: 5_000)

  private func makeViewModel() -> BackupReminderViewModel {
    BackupReminderViewModel(
      getInterval: GetBackupReminderIntervalUseCase(settings: settings),
      startReminder: StartBackupReminderUseCase(settings: settings, clock: clock),
      setInterval: SetBackupReminderIntervalUseCase(
        settings: settings, clock: clock, scheduler: scheduler))
  }

  @Test("should read nothing and start nothing until the row is on screen")
  func startsNothingInInit() {
    let viewModel = makeViewModel()

    #expect(viewModel.state == BackupReminderUiState())
    #expect(settings.started == nil)
  }

  @Test("should show the default, monthly, and start the count when the row appears")
  func appearReadsAndStartsTheCount() {
    let viewModel = makeViewModel()

    viewModel.onAppear()

    #expect(viewModel.state.interval == .monthly)
    #expect(settings.started == 5_000)
  }

  @Test("should start the count once, however often the row appears")
  func countStartsOnce() {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    clock.now = 9_000

    viewModel.onAppear()
    makeViewModel().onAppear()

    #expect(settings.started == 5_000)
  }

  @Test("should show the interval the user chose before")
  func showsTheSavedInterval() {
    settings.reminderInterval = .weekly
    let viewModel = makeViewModel()

    viewModel.onAppear()

    #expect(viewModel.state.interval == .weekly)
  }

  @Test("should open the sheet on a tap once the interval is read, and not before")
  func rowOpensTheSheetOnceRead() {
    let viewModel = makeViewModel()
    viewModel.onRowClicked()
    #expect(!viewModel.state.isChoosing)

    viewModel.onAppear()
    viewModel.onRowClicked()

    #expect(viewModel.state.isChoosing)
  }

  @Test("should close the sheet without a change when it is dismissed")
  func dismissCloses() {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    viewModel.onRowClicked()

    viewModel.onSheetDismissed()

    #expect(!viewModel.state.isChoosing)
    #expect(viewModel.state.interval == .monthly)
    #expect(scheduler.refreshes == 0)
  }

  @Test("should save the choice, close the sheet and plan the reminder again")
  func choosingSaves() {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    viewModel.onRowClicked()

    viewModel.onIntervalChosen(.weekly)

    #expect(settings.reminderInterval == .weekly)
    #expect(viewModel.state == BackupReminderUiState(interval: .weekly, isChoosing: false))
    #expect(scheduler.refreshes == 1)
  }

  @Test("should save off as a choice, which is not the default")
  func choosingOff() {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    viewModel.onRowClicked()

    viewModel.onIntervalChosen(.off)

    #expect(settings.reminderInterval == .off)
    #expect(viewModel.state.interval == .off)
  }

  @Test("should save nothing for a second tap on a choice as the sheet closes")
  func secondChoiceIsIgnored() {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    viewModel.onRowClicked()
    viewModel.onIntervalChosen(.weekly)

    viewModel.onIntervalChosen(.off)

    #expect(settings.reminderInterval == .weekly)
    #expect(scheduler.refreshes == 1)
  }

  @Test("should keep the choice for the next time the row appears")
  func choiceSurvivesANewViewModel() {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    viewModel.onRowClicked()
    viewModel.onIntervalChosen(.off)

    let next = makeViewModel()
    next.onAppear()

    #expect(next.state.interval == .off)
  }
}
