import NyxFoundation

/// What one run of the auto-delete job came to: nyx-android's `AutoDeleteOutcome`. The raw value
/// is the Kotlin name.
public enum AutoDeleteOutcome: String, Sendable, Hashable, CaseIterable {
  /// No usable session: the job touched nothing and ends; the next run tries again.
  case noSession = "NO_SESSION"

  /// The setting is off.
  case off = "OFF"

  case done = "DONE"

  /// The pass failed; the platform's own back-off tries again.
  case retry = "RETRY"
}

/// The body of the auto-delete: nyx-android's `AutoDeleteJob`. Like the transfer job it checks
/// `sessionUsable` first, before it builds anything that reaches the database: the use case is
/// built on first use, so a job the system starts in a process with no PIN builds nothing that
/// holds a key and ends with `AutoDeleteOutcome.noSession`.
public final class AutoDeleteJob: Sendable {
  private let session: any SessionUsableCheck
  private let runAutoDelete: @Sendable () throws -> RunAutoDeleteUseCase
  private let log: NyxLog

  public init(
    session: any SessionUsableCheck,
    runAutoDelete: @escaping @Sendable () throws -> RunAutoDeleteUseCase,
    log: NyxLog = NyxLog(.settings)
  ) {
    self.session = session
    self.runAutoDelete = runAutoDelete
    self.log = log
  }

  /// Runs one pass.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled; every other failure is
  ///   `AutoDeleteOutcome.retry`.
  public func run() async throws -> AutoDeleteOutcome {
    if !session.checkSessionUsable() { return .noSession }
    do {
      guard let result = try await runAutoDelete()() else { return .off }
      // Counts only: never a name, an id or a path
      log.debug(
        "Auto-delete removed \(result.messages) messages and \(result.media.items) media files")
      return .done
    } catch let error as CancellationError {
      throw error
    } catch {
      log.error("Auto-delete failed: \(errorTypeName(error))")
      return .retry
    }
  }
}

/// What the signed-in shell starts once the PIN is in.
/// It starts the backup reminder's count the first time, so a user who never backed up is reminded
/// one interval later, and schedules the daily auto-delete and plans the reminder to match the
/// settings (`StorageWorkScheduler.refresh()`; it is also what plans the default monthly
/// reminder). It runs the auto-delete pass at once when it is on and has not run to the end for
/// more than a day: the daily task needs a usable session, so on a phone that is rarely unlocked
/// at the right time it would hardly ever run. The pass waits for the session to open
/// (`SessionOpenWaiting`): the PIN has just been entered and Navia is still opening.
public struct StartStorageWorkUseCase: Sendable {
  private let reminder: any BackupReminderSettings
  private let storage: any StorageSettings
  private let clock: any NyxClock
  private let scheduler: any StorageWorkScheduler
  private let session: any SessionOpenWaiting
  private let autoDelete: AutoDeleteJob

  public init(
    reminder: any BackupReminderSettings, storage: any StorageSettings, clock: any NyxClock,
    scheduler: any StorageWorkScheduler, session: any SessionOpenWaiting,
    autoDelete: AutoDeleteJob
  ) {
    self.reminder = reminder
    self.storage = storage
    self.clock = clock
    self.scheduler = scheduler
    self.session = session
    self.autoDelete = autoDelete
  }

  public func callAsFunction() async throws {
    let now = clock.currentTimeMillis
    // Before the wait for the session: the count and the plan read plain preferences only
    if reminder.startedAt() == nil { reminder.setStartedAt(now) }
    scheduler.refresh()
    let lastRun = storage.lastAutoDeleteAt()
    if storage.autoDeletePeriod() != .off,
      lastRun.map({ now &- $0 > StorageDay.milliseconds }) ?? true
    {
      try await session.waitUntilSessionOpen()
      _ = try await autoDelete.run()
    }
  }
}
