import BackgroundTasks
import Foundation
import NyxDomain
import NyxFoundation
import os

/// What the storage work asks of `BGTaskScheduler`: `BGTaskScheduler.shared`, or a test's fake.
protocol StorageTaskSubmitting: Sendable {
  /// Submits the processing task `identifier` to run no earlier than `earliestBegin`, in place of
  /// the one pending under it.
  func submit(identifier: String, earliestBegin: Date) throws

  /// Submits it as `submit(identifier:earliestBegin:)` does unless one is pending under
  /// `identifier`, which stays as it is: WorkManager's `ExistingPeriodicWorkPolicy.KEEP`.
  func submitUnlessPending(identifier: String, earliestBegin: Date)

  /// Cancels the request pending under `identifier`, if there is one.
  func cancel(identifier: String)
}

/// `StorageTaskSubmitting` over `BGTaskScheduler.shared`.
struct SystemStorageTasks: StorageTaskSubmitting {
  func submit(identifier: String, earliestBegin: Date) throws {
    // Idle only, as the daily auto-delete is not urgent; no network, it touches the phone only
    let request = BGProcessingTaskRequest(identifier: identifier)
    request.requiresNetworkConnectivity = false
    request.requiresExternalPower = false
    request.earliestBeginDate = earliestBegin
    try BGTaskScheduler.shared.submit(request)
  }

  func submitUnlessPending(identifier: String, earliestBegin: Date) {
    BGTaskScheduler.shared.getPendingTaskRequests { pending in
      guard !pending.contains(where: { $0.identifier == identifier }) else { return }
      do {
        try submit(identifier: identifier, earliestBegin: earliestBegin)
      } catch {
        // Nothing else asks again before the next launch: the daily clean-up waits until then
        NyxLog(.settings).warning("The storage task was not scheduled: \(errorTypeName(error))")
      }
    }
  }

  func cancel(identifier: String) {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
  }
}

/// The task the system launched for the storage work: a `BGProcessingTask`, or a test's fake.
protocol StorageBackgroundTask: Sendable {
  /// Sets what runs when the system is about to end the task.
  func onExpiry(_ handler: @escaping @Sendable () -> Void)

  /// Tells the system the task ended; `success` false asks it for nothing more.
  func complete(success: Bool)
}

/// `StorageBackgroundTask` over a `BGProcessingTask`.
///
/// `@unchecked Sendable`: the BackgroundTasks framework takes the task's expiration handler and
/// its completion from any thread.
final class ProcessingStorageTask: StorageBackgroundTask, @unchecked Sendable {
  private let task: BGProcessingTask

  init(_ task: BGProcessingTask) {
    self.task = task
  }

  func onExpiry(_ handler: @escaping @Sendable () -> Void) {
    task.expirationHandler = handler
  }

  func complete(success: Bool) {
    task.setTaskCompleted(success: success)
  }
}

/// The daily auto-delete on the system's background tasks: nyx-android's `WorkManagerStorageScheduler`,
/// whose WorkManager periodic work becomes one `BGProcessingTask` that is submitted again each time
/// it ends (`AutoDeleteWorker`), as `BGTaskScheduler` has no periodic work.
///
/// `refresh()` cancels the task when the setting is off and otherwise keeps the one pending, or
/// submits one for a day from now; it also asks for the backup reminder to be planned again, which
/// Android's scheduler does with its second periodic work. The reminder is not a task of this
/// scheduler: it is a notification the system shows at the time it is set for
/// (`BackupReminderNotifierImpl`). The system runs a processing task only while the device is idle,
/// so a phone that never idles does not run it: the PIN runs the pass too, when the last run is
/// over a day old (`StartStorageWorkUseCase`), as Android's unlock does.
public final class BackgroundStorageWorkScheduler: StorageWorkScheduler {
  /// The task's identifier, which the app's `Info.plist` permits and `NyxAppDelegate` registers.
  public static let autoDeleteTaskIdentifier = "com.nyx.nyxchat.storage.autodelete"

  /// The wait before the next daily run.
  static let period: TimeInterval = 24 * 60 * 60

  /// The wait before a run that failed or was cut short by the system is tried again.
  static let retryDelay: TimeInterval = 60 * 60

  private let settings: any StorageSettings
  private let reminder: any BackupReminderPlanning
  private let tasks: any StorageTaskSubmitting
  private let now: @Sendable () -> Date
  private let log: NyxLog

  /// The scheduler over `BGTaskScheduler.shared`, with the reminder planned by `reminder`.
  public convenience init(settings: any StorageSettings, reminder: any BackupReminderPlanning) {
    self.init(settings: settings, reminder: reminder, tasks: SystemStorageTasks(), now: { Date() })
  }

  init(
    settings: any StorageSettings, reminder: any BackupReminderPlanning,
    tasks: any StorageTaskSubmitting, now: @escaping @Sendable () -> Date,
    log: NyxLog = NyxLog(.settings)
  ) {
    self.settings = settings
    self.reminder = reminder
    self.tasks = tasks
    self.now = now
    self.log = log
  }

  public func refresh() {
    if settings.autoDeletePeriod() == .off {
      tasks.cancel(identifier: Self.autoDeleteTaskIdentifier)
    } else {
      tasks.submitUnlessPending(
        identifier: Self.autoDeleteTaskIdentifier,
        earliestBegin: now().addingTimeInterval(Self.period))
    }
    reminder.replan()
  }

  /// Takes the pending task back and submits it again for `delay` from now, when the setting is
  /// on: what a run that ended does.
  func rearm(after delay: TimeInterval) {
    guard settings.autoDeletePeriod() != .off else {
      tasks.cancel(identifier: Self.autoDeleteTaskIdentifier)
      return
    }
    do {
      try tasks.submit(
        identifier: Self.autoDeleteTaskIdentifier, earliestBegin: now().addingTimeInterval(delay))
    } catch {
      // The type only; the next PIN or foregrounding asks again
      log.warning("Auto-delete not scheduled: \(errorTypeName(error))")
    }
  }
}

/// The launch handler of the auto-delete task.
///
/// The job is built on first use and checks the session first, so a task the system launches in a
/// process nobody unlocked touches no database (`AutoDeleteJob`). A run ends with the task
/// submitted again for the next day, and reported done; one whose pass failed, or that the system
/// cut short, submits it again for an hour on and is reported not done (`BGTaskScheduler` has no
/// back-off of its own, so the hour is the back-off).
public final class AutoDeleteWorker: Sendable {
  private let job: @Sendable () throws -> AutoDeleteJob
  private let scheduler: BackgroundStorageWorkScheduler
  private let log: NyxLog

  private let run = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// The worker over `job`, built when a run first needs it.
  public convenience init(
    job: @escaping @Sendable () throws -> AutoDeleteJob, scheduler: BackgroundStorageWorkScheduler
  ) {
    self.init(job: job, scheduler: scheduler, log: NyxLog(.settings))
  }

  init(
    job: @escaping @Sendable () throws -> AutoDeleteJob, scheduler: BackgroundStorageWorkScheduler,
    log: NyxLog
  ) {
    self.job = job
    self.scheduler = scheduler
    self.log = log
  }

  /// The launch handler of `BackgroundStorageWorkScheduler.autoDeleteTaskIdentifier`.
  public func handle(_ task: BGProcessingTask) {
    handle(ProcessingStorageTask(task))
  }

  func handle(_ task: any StorageBackgroundTask) {
    let started = run.withLock { run -> Bool in
      guard run == nil else { return false }
      run = Task { await self.work(task) }
      return true
    }
    if !started {
      // Another run holds the work; this one has nothing to do
      task.complete(success: false)
      return
    }
    task.onExpiry { [self] in
      // The system is about to end the task: stop the pass, and ask for another run soon
      log.warning("Auto-delete ran out of background time")
      run.withLock { $0?.cancel() }
    }
  }

  private func work(_ task: any StorageBackgroundTask) async {
    let outcome: AutoDeleteOutcome?
    do {
      outcome = try await job().run()
    } catch is CancellationError {
      outcome = nil
    } catch {
      // The type only: building the job needs a session the process may not have
      log.error("Auto-delete not run: \(errorTypeName(error))")
      outcome = .retry
    }
    run.withLock { $0 = nil }
    switch outcome {
    case .done, .off, .noSession:
      scheduler.rearm(after: BackgroundStorageWorkScheduler.period)
      task.complete(success: true)
    case .retry, nil:
      scheduler.rearm(after: BackgroundStorageWorkScheduler.retryDelay)
      task.complete(success: false)
    }
  }
}
