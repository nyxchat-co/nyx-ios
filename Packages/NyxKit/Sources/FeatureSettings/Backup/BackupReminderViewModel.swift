import NyxDomain
import Observation

/// What the "Remind me to back up" row shows: the interval, and whether its sheet is up.
public struct BackupReminderUiState: Sendable, Hashable {
  /// The interval, or nil until the row's first read.
  public var interval: BackupReminderInterval?
  /// The sheet that picks the interval is on screen. Android keeps it in the row; here the
  /// Settings screen draws it over the tab, so it is part of the state.
  public var isChoosing: Bool

  public init(interval: BackupReminderInterval? = nil, isChoosing: Bool = false) {
    self.interval = interval
    self.isChoosing = isChoosing
  }
}

/// The "Remind me to back up" row of Settings, Backup and transfer.
///
/// Android reads the interval and starts the reminder's count in `init`. Here the screen does both
/// in `onAppear()`, each time the tab is on screen, which does nothing twice: SwiftUI runs a
/// screen's initializer on every evaluation of its parent and keeps only the first `@State`, so a
/// discarded view model would otherwise start the count too. The first look at the section starts
/// the count for a user who never backed up.
@MainActor
@Observable
public final class BackupReminderViewModel: BaseViewModel {
  public private(set) var state = BackupReminderUiState()

  @ObservationIgnored private let getInterval: GetBackupReminderIntervalUseCase
  @ObservationIgnored private let startReminder: StartBackupReminderUseCase
  @ObservationIgnored private let setInterval: SetBackupReminderIntervalUseCase

  public init(
    getInterval: GetBackupReminderIntervalUseCase, startReminder: StartBackupReminderUseCase,
    setInterval: SetBackupReminderIntervalUseCase, globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getInterval = getInterval
    self.startReminder = startReminder
    self.setInterval = setInterval
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  public func onAppear() {
    startReminder()
    state.interval = getInterval()
  }

  /// A tap on the row. Nothing opens before the interval is read, so the sheet never shows no
  /// choice selected.
  public func onRowClicked() {
    guard state.interval != nil else { return }
    state.isChoosing = true
  }

  public func onSheetDismissed() {
    state.isChoosing = false
  }

  /// Saves `interval` and closes the sheet; the plan is set again (`SetBackupReminderIntervalUseCase`).
  /// Ignored when no sheet is up, so a second tap on a choice as the sheet closes saves nothing.
  public func onIntervalChosen(_ interval: BackupReminderInterval) {
    guard state.isChoosing else { return }
    state.isChoosing = false
    setInterval(interval)
    state.interval = interval
  }
}
