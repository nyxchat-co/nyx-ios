import BackgroundTasks
import NyxDomain
import NyxFoundation
import os

/// The upload and the tapped downloads on iOS 26 and later (`docs/protocols/attachments.md`, "On
/// the device"): continued processing tasks, submitted while the app is visible
/// (`PlatformTransferScheduler`), with nothing in them but their identifier. The port of
/// nyx-android's `UserTransferJobService`, a user-initiated data transfer job. The fixed identifier
/// says the direction: `PlatformTransferScheduler.uploadTaskIdentifier` runs the upload phase
/// (grants, uploads and descriptors) under "Sending attachment", and
/// `PlatformTransferScheduler.downloadTaskIdentifier` the download phase (the items the user
/// tapped) under "Downloading attachment". Both can run at once, each in a run of its own
/// (`JobRuns`): the system ends one task by its identifier, and only that task's work stops.
///
/// It never dials: a grant or a descriptor that finds no socket waits for the next connection or
/// foregrounding, and the task ends. A transient failure, or the system ending the task, ends it
/// unsuccessfully; what is left waits out its direction's back-off as a processing task that runs
/// that direction only, and the next connection or foregrounding asks again sooner
/// (`TransferWorker.scheduleRetry(of:)`): iOS takes a continued task only from the foreground, so
/// the system cannot run it again by itself. A run that ends otherwise starts that back-off again
/// (`TransferWorker.retriesEnded(of:)`), as the platform does for a job that ends without asking
/// to be rescheduled. The app lock stops it.
///
/// Each task shows the share of the bytes its run moved (`TransferProgress`), advanced as each
/// chunk is stored, since the system expires a continued task whose progress stalls.
///
/// What it runs is built on first use, so a start in a process with no session builds nothing that
/// holds a key: the job checks the session first and ends.
///
/// S13 registers `handle(_:)` for both continued tasks, by their wildcards
/// (`PlatformTransferScheduler.uploadTaskPattern`, `downloadTaskPattern`).
public final class UserTransferJobService: Sendable {
  private let transferJob: @Sendable () throws -> any TransferJobRunning
  private let notifications: TransferNotifications
  private let retryLater: @Sendable (TransferPhase) -> Void
  private let ended: @Sendable (TransferPhase) -> Void
  private let log: NyxLog

  /// The run of each task this service holds, by its identifier.
  private let runs = JobRuns()

  /// The service over the transfer job, built on first use; a retry waits out its direction's
  /// back-off on `worker`, which also asks the next connection or foregrounding again.
  public convenience init(
    transferJob: @escaping @Sendable () throws -> TransferJob,
    worker: TransferWorker,
    notifications: TransferNotifications = TransferNotifications()
  ) {
    self.init(
      transferJob: { try transferJob() }, notifications: notifications,
      retryLater: { worker.scheduleRetry(of: $0) }, ended: { worker.retriesEnded(of: $0) })
  }

  /// The service over `transferJob` as a protocol, for tests: `retryLater` takes the phase of a
  /// run that asked for a retry or that the system ended, and `ended` the phase of one that ended
  /// otherwise.
  init(
    transferJob: @escaping @Sendable () throws -> any TransferJobRunning,
    notifications: TransferNotifications,
    retryLater: @escaping @Sendable (TransferPhase) -> Void,
    ended: @escaping @Sendable (TransferPhase) -> Void = { _ in },
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.transferJob = transferJob
    self.notifications = notifications
    self.retryLater = retryLater
    self.ended = ended
    self.log = log
  }

  /// The launch handler of the upload and the download tasks.
  @available(iOS 26, *)
  public func handle(_ task: BGContinuedProcessingTask) {
    start(ContinuedTransferTask(task))
  }

  /// Runs `task`'s direction.
  func start(_ task: any TransferBackgroundTask) {
    let identifier = task.identifier
    let download = identifier == PlatformTransferScheduler.downloadTaskIdentifier
    // A continued task shows its title from the start, and then the share its run moved
    task.show(title: download ? notifications.downloading() : notifications.sending())
    let progress = TransferProgress { task.show(completedUnits: $0) }
    // Ended by the system: the run of this identifier stops, and the other direction's goes on
    let runs = runs
    task.onExpiry { runs.stop(identifier) }
    let phase: TransferPhase = download ? .download : .upload
    let transferJob = transferJob
    let retryLater = retryLater
    let ended = ended
    let log = log
    // Ended by the system, before its run started or during it: the back-off, and the next
    // connection or foregrounding, run what is stored again, as the platform reschedules a job it
    // stopped
    let stopped: @Sendable () -> Void = {
      retryLater(phase)
      task.complete(success: false)
    }
    runs.start(identifier, skipped: stopped) {
      let outcome: TransferJobOutcome
      do {
        outcome = try await TransferProgress.$current.withValue(progress) {
          try await transferJob().run([phase]) { _ in }
        }
      } catch is CancellationError {
        stopped()
        return
      } catch {
        // The type only
        log.error("Transfer task failed: \(errorTypeName(error))")
        outcome = .retry
      }
      // Per job, as the platform's back-off: anything but a retry starts it again
      if outcome == .retry { retryLater(phase) } else { ended(phase) }
      task.complete(success: outcome != .retry)
    }
  }

  /// Stops the run of `identifier`, and no other.
  func stop(_ identifier: String) {
    runs.stop(identifier)
  }
}

/// The runs of the tasks one service holds, keyed by task identifier
/// (`docs/protocols/attachments.md`, "On the device": one fixed identifier per direction). The port
/// of nyx-android's `JobRuns`. Each run is its own task, so a stop of one identifier cancels that
/// run only, and a run that ended leaves the map by itself. Safe to use from any thread.
final class JobRuns: Sendable {
  private struct Run {
    let token: UInt64
    var task: Task<Void, Never>?
  }

  private let state = OSAllocatedUnfairLock(
    initialState: (nextToken: UInt64(0), running: [String: Run]()))

  /// Runs `work` as the work of task `jobId`, or `skipped` in its place when the run is stopped
  /// before it starts. A run that identifier still had is cancelled first: the system starts an
  /// identifier again only once it stopped the run before.
  ///
  /// - Returns: the run's task, which tests wait for.
  @discardableResult
  func start(
    _ jobId: String, skipped: @escaping @Sendable () -> Void = {},
    _ work: @escaping @Sendable () async -> Void
  ) -> Task<Void, Never> {
    let (token, previous) = state.withLock { state in
      state.nextToken += 1
      let previous = state.running[jobId]?.task
      state.running[jobId] = Run(token: state.nextToken, task: nil)
      return (state.nextToken, previous)
    }
    previous?.cancel()
    let run = Task {
      // A run stopped before it started does nothing of its work
      if Task.isCancelled {
        skipped()
      } else {
        await work()
      }
      self.ended(jobId, token)
    }
    let kept = state.withLock { state in
      guard state.running[jobId]?.token == token else { return false }
      state.running[jobId]?.task = run
      return true
    }
    // Stopped, or replaced, before it was kept
    if !kept { run.cancel() }
    return run
  }

  /// Cancels the run of task `jobId`, and no other.
  func stop(_ jobId: String) {
    let run = state.withLock { $0.running.removeValue(forKey: jobId) }
    run?.task?.cancel()
  }

  /// Cancels every run.
  func stopAll() {
    let runs = state.withLock { state in
      defer { state.running.removeAll() }
      return Array(state.running.values)
    }
    for run in runs { run.task?.cancel() }
  }

  /// Whether task `jobId` has a run that has not ended.
  func isRunning(_ jobId: String) -> Bool {
    state.withLock { $0.running[jobId] != nil }
  }

  private func ended(_ jobId: String, _ token: UInt64) {
    state.withLock { state in
      if state.running[jobId]?.token == token { state.running.removeValue(forKey: jobId) }
    }
  }
}
