import BackgroundTasks
import Foundation
import NyxDomain
import NyxFoundation
import os

/// The transfer job of iOS 17 to 25 (`docs/protocols/attachments.md`, "On the device"), which
/// prepares, uploads and then downloads what the user tapped: the port of nyx-android's
/// `TransferWorker`, the expedited WorkManager work of API 26 to 33. It runs in two ways, each with
/// nothing in it but its fixed identifier:
///
/// - **In this process, now** (`startInProcess()`), as the user sends or taps, in background task
///   time so it goes on for a while once the user leaves the app: WorkManager's expedited run. A
///   new start replaces the run still going.
/// - **As the queued work** (`handle(_:)`), a `BGProcessingTask` that needs a network, which the
///   system launches when it chooses: WorkManager's own queue. The scheduler submits it with each
///   start, for what the run in this process leaves.
///
/// Nothing is shown: iOS shows no notification for either. The system refusing the background
/// time (`TransferForegroundRefused`) checkpoints the job, and the next foregrounding schedules it
/// again (`TransferJob`). A transient failure submits the queued work again after a back-off of
/// 30 s, doubled for each retry in a row, and the next connection or foregrounding asks again
/// sooner (`scheduleRetry(_:)`, which leaves the transfer watchdog asleep); a run that ends
/// otherwise takes the queued work back and starts the back-off again, as WorkManager ends a work
/// that succeeded. When the system ends a run before it finished, the queued work runs it again,
/// and the next connection or foregrounding asks again sooner
/// (`TransferManager.rescheduleLater()`). Both ask sooner because the system runs the queued work
/// only while the device is idle, and so never while the user is in the app.
///
/// **The retries of iOS 26 and later.** A continued task (`UserTransferJobService`) that asks for
/// a retry, or that the system ended, waits out its back-off here too, as a processing task of its
/// direction (`PlatformTransferScheduler.uploadRetryTaskIdentifier`,
/// `downloadRetryTaskIdentifier`), which runs that direction's phase only, as Android's API 34 and
/// later re-run the same single-direction user-initiated job (`scheduleRetry(of:)`). Each
/// identifier has a back-off of its own, as each Android job has, started again whenever a run of
/// it, here or as its continued task, ends other than with a retry (`retriesEnded(of:)`). No
/// processing task prepares on iOS 26 and later: a transcode runs only under `PrepareService`, and
/// a queued work left from iOS 25 runs the upload and the download only.
///
/// What it runs is built on first use, so a run in a process with no session builds nothing that
/// holds a key: the job checks the session first and ends.
///
/// S13 registers `handle(_:)` for `PlatformTransferScheduler.queuedTaskIdentifier`,
/// `uploadRetryTaskIdentifier` and `downloadRetryTaskIdentifier`.
public final class TransferWorker: Sendable {
  /// The key, among the runs, of the run in this process that the queued work `identifier` stands
  /// behind.
  private static func inProcessRun(_ identifier: String) -> String { "in-process " + identifier }

  private let transferJob: @Sendable () throws -> any TransferJobRunning
  private let manager: @Sendable () throws -> any TransferJobHandOff
  private let tasks: any TransferTaskSubmitting
  private let time: any BackgroundTimeGranting
  private let now: @Sendable () -> Date
  private let continuedProcessing: Bool
  private let log: NyxLog

  private let runs = JobRuns()

  /// The retries in a row of each queued identifier, for its back-off.
  private let retries = OSAllocatedUnfairLock(initialState: [String: Int]())

  /// The worker over the transfer job and the manager, each built on first use.
  public convenience init(
    transferJob: @escaping @Sendable () throws -> TransferJob,
    manager: @escaping @Sendable () throws -> TransferManager
  ) {
    let continuedProcessing: Bool
    if #available(iOS 26, *) {
      continuedProcessing = true
    } else {
      continuedProcessing = false
    }
    self.init(
      transferJob: { try transferJob() }, manager: { try manager() },
      tasks: SystemTransferTasks(),
      time: ApplicationBackgroundTime(name: "Attachment transfer"), now: { Date() },
      continuedProcessing: continuedProcessing)
  }

  /// The worker over the system's APIs as seams, for tests, with `continuedProcessing`, whether
  /// this device runs continued processing tasks (iOS 26 and later).
  init(
    transferJob: @escaping @Sendable () throws -> any TransferJobRunning,
    manager: @escaping @Sendable () throws -> any TransferJobHandOff,
    tasks: any TransferTaskSubmitting,
    time: any BackgroundTimeGranting,
    now: @escaping @Sendable () -> Date,
    continuedProcessing: Bool = false,
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.transferJob = transferJob
    self.manager = manager
    self.tasks = tasks
    self.time = time
    self.now = now
    self.continuedProcessing = continuedProcessing
    self.log = log
  }

  /// Runs `phases` in this process now, in background task time, in place of the run of that
  /// direction still going.
  public func startInProcess(_ phases: Set<TransferPhase> = Set(TransferPhase.allCases)) {
    let identifier = PlatformTransferScheduler.queuedIdentifier(phases)
    runs.start(Self.inProcessRun(identifier)) { await self.runInProcess(phases, identifier) }
  }

  /// Stops the runs in this process, and the queued work's run: the app lock.
  public func stopInProcess() {
    runs.stopAll()
  }

  /// The launch handler of the queued work.
  public func handle(_ task: BGProcessingTask) {
    handle(ProcessingTransferTask(task))
  }

  /// Runs the phases of `task`'s identifier (`phases(of:)`), the queued work the system launched.
  func handle(_ task: any TransferBackgroundTask) {
    let identifier = task.identifier
    let phases = phases(of: identifier)
    let runs = runs
    task.onExpiry {
      runs.stop(identifier)
      self.expired(identifier)
    }
    runs.start(
      identifier, skipped: { task.complete(success: false) },
      {
        // Nothing to show, and the task holds the time
        let outcome = await self.work(phases, identifier) { _ in }
        task.complete(success: outcome.map { $0 != .retry } ?? false)
      })
  }

  /// What a run of the queued work `identifier` runs: one direction for the retry of a continued
  /// task; every phase for the queued work of iOS 17 to 25, but the preparation on iOS 26 and
  /// later, where a transcode runs only under `PrepareService`.
  func phases(of identifier: String) -> Set<TransferPhase> {
    switch identifier {
    case PlatformTransferScheduler.uploadRetryTaskIdentifier: [.upload]
    case PlatformTransferScheduler.downloadRetryTaskIdentifier: [.download]
    default: continuedProcessing ? [.upload, .download] : Set(TransferPhase.allCases)
    }
  }

  /// The continued task of `phase` (iOS 26 and later) asked for a retry, or the system ended it:
  /// its direction's processing task is submitted after that direction's own back-off
  /// (`scheduleRetry(_:)`). iOS takes a continued task only from the foreground, so the system
  /// cannot run it again by itself.
  public func scheduleRetry(of phase: TransferPhase) {
    scheduleRetry(PlatformTransferScheduler.retryTaskIdentifier(phase))
  }

  /// The continued task of `phase` ended other than with a retry: its direction's back-off starts
  /// again from 30 s, and the retry pending for it is taken back, as a job that succeeded ends.
  public func retriesEnded(of phase: TransferPhase) {
    let identifier = PlatformTransferScheduler.retryTaskIdentifier(phase)
    resetRetries(identifier)
    tasks.cancel(identifier)
  }

  /// Submits the queued work `identifier` to run once its back-off has passed: 30 s, doubled for
  /// each retry in a row of that identifier, at most 5 hours; and the next connection or
  /// foregrounding asks again sooner (`TransferManager.rescheduleOnNextEvent()`), since the system
  /// runs the queued work only while the device is idle. The watchdog stays asleep, so it does not
  /// cut the back-off short. A transient failure, which iOS does not run again by itself.
  private func scheduleRetry(_ identifier: String) {
    let retry = retries.withLock { retries in
      defer { retries[identifier, default: 0] += 1 }
      return retries[identifier, default: 0]
    }
    let first = PlatformTransferScheduler.backOff.components.seconds
    let longest = PlatformTransferScheduler.maxBackOff.components.seconds
    let backOff = min(first << Int64(min(retry, 20)), longest)
    submitQueued(identifier, earliestBegin: now().addingTimeInterval(TimeInterval(backOff)))
    reschedule { $0.rescheduleOnNextEvent() }
  }

  private func resetRetries(_ identifier: String) {
    _ = retries.withLock { $0.removeValue(forKey: identifier) }
  }

  /// The run of `phases` in this process, in background task time it asks for as the job shows
  /// its first phase, and ends with the run.
  private func runInProcess(_ phases: Set<TransferPhase>, _ identifier: String) async {
    let grant = OSAllocatedUnfairLock<BackgroundTimeGrant?>(initialState: nil)
    let time = time
    let runs = runs
    _ = await work(phases, identifier) { _ in
      // Later phases show nothing more
      if grant.withLock({ $0 }) != nil { return }
      let granted = await time.begin {
        runs.stop(Self.inProcessRun(identifier))
        self.expired(identifier)
      }
      guard let granted else { throw TransferForegroundRefused() }
      grant.withLock { $0 = granted }
    }
    if let granted = grant.withLock({ $0 }) { await time.end(granted) }
  }

  /// Runs `phases`, then tells the system what is left of the queued work `identifier`.
  ///
  /// - Returns: what the job came to, or nil when the run was stopped.
  private func work(
    _ phases: Set<TransferPhase>, _ identifier: String,
    startForeground: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async -> TransferJobOutcome? {
    let outcome: TransferJobOutcome
    do {
      outcome = try await transferJob().run(phases, startForeground: startForeground)
    } catch is CancellationError {
      return nil
    } catch {
      // The type only
      log.error("Transfer work failed: \(errorTypeName(error))")
      outcome = .retry
    }
    switch outcome {
    case .retry:
      scheduleRetry(identifier)
    case .stopped:
      // The lock takes back the queued work itself; a cancel schedules what is left
      resetRetries(identifier)
    case .noSession, .done, .waiting, .foregroundRefused:
      resetRetries(identifier)
      tasks.cancel(identifier)
    }
    return outcome
  }

  /// The system ended a run of `identifier` before it finished: the queued work runs it again,
  /// and the next connection or foregrounding asks again sooner.
  private func expired(_ identifier: String) {
    log.warning("Transfer work ran out of background time")
    submitQueued(identifier, earliestBegin: nil)
    reschedule { $0.rescheduleLater() }
  }

  /// The next connection or foregrounding asks the platform again for what is left.
  private func reschedule(_ arm: (any TransferJobHandOff) -> Void) {
    do {
      arm(try manager())
    } catch {
      log.error("Transfer work not rescheduled: \(errorTypeName(error))")
    }
  }

  /// Submits the queued work `identifier` in place of the one pending.
  private func submitQueued(_ identifier: String, earliestBegin: Date?) {
    tasks.cancel(identifier)
    do {
      try tasks.submit(.queued(identifier: identifier, earliestBegin: earliestBegin))
    } catch {
      // The next schedule asks again; the type only
      log.warning("Queued transfer work not submitted: \(errorTypeName(error))")
    }
  }
}
