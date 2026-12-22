import NyxDomain
import Observation

/// Held by the signed-in shell: the first time it opens it schedules the daily storage work and
/// runs the auto-delete pass that is due, and runs the message lifetimes
/// (`RunMessageExpiryUseCase`), the scheduled sends (`RunScheduledSendUseCase`) and the reminders
/// of notes (`RunNoteRemindersUseCase`): nyx-android's `ui/storage/StorageWorkViewModel.kt`.
/// Scheduling is idempotent, so every later shell just confirms it.
///
/// Android starts it in `init`; here the shell starts it once the PIN is in (`start()`), which does
/// nothing on later calls. The pass waits for Navia to open (`StartStorageWorkUseCase`), so the
/// single start of a shell is not spent on a session that is not usable yet.
@MainActor
@Observable
public final class StorageWorkViewModel: BaseViewModel {
  private let startStorageWork: StartStorageWorkUseCase
  private let runMessageExpiry: RunMessageExpiryUseCase
  private let runScheduledSend: RunScheduledSendUseCase
  private let runNoteReminders: RunNoteRemindersUseCase

  @ObservationIgnored private var hasStarted = false

  public init(
    startStorageWork: StartStorageWorkUseCase, runMessageExpiry: RunMessageExpiryUseCase,
    runScheduledSend: RunScheduledSendUseCase, runNoteReminders: RunNoteRemindersUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.startStorageWork = startStorageWork
    self.runMessageExpiry = runMessageExpiry
    self.runScheduledSend = runScheduledSend
    self.runNoteReminders = runNoteReminders
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  public func start() {
    guard !hasStarted else { return }
    hasStarted = true
    launchWithErrorHandling { [self] in
      try await startStorageWork()
    }
    // Disappearing messages and view-once items, for as long as the session is unlocked
    launchWithErrorHandling { [self] in
      try await runMessageExpiry()
    }
    // Each scheduled message at its time, for as long as the session is unlocked
    launchWithErrorHandling { [self] in
      try await runScheduledSend()
    }
    // The notifications of the reminders on notes, for as long as the session is unlocked
    launchWithErrorHandling { [self] in
      try await runNoteReminders()
    }
  }
}
