import BackgroundTasks
import Foundation
import NyxDomain
import NyxFoundation
import os

/// Whether the platform took a transfer job (`docs/protocols/attachments.md`, "On the device"). The
/// raw value is the Kotlin name.
public enum ScheduleResult: String, Sendable, Hashable, CaseIterable {
  case scheduled = "SCHEDULED"

  /// Refused because the app is not visible: the next foregrounding schedules it.
  case notAllowed = "NOT_ALLOWED"
}

/// Starts the transfer jobs (`docs/protocols/attachments.md`, "On the device"): on iOS 26 and later
/// the preparation under `PrepareService`, and the upload and the tapped downloads as continued
/// processing tasks (`UserTransferJobService`); on iOS 17 to 25 one run of `TransferWorker` that
/// does all three. The port of nyx-android's `TransferScheduler` interface.
public protocol TransferScheduler: Sendable {
  /// Starts the work left: the preparation when `prepare`, and the upload of about
  /// `estimatedUploadBytes` when `upload`. The manager asks for each only when no pass of it runs
  /// in this process.
  func schedule(prepare: Bool, upload: Bool, estimatedUploadBytes: Int64) -> ScheduleResult

  /// Starts the pass that prepares and keeps the note to self, which needs no network and never
  /// uploads. The manager asks only when no preparation pass runs in this process.
  func scheduleLocal() -> ScheduleResult

  /// Starts the download of what the user tapped, about `estimatedDownloadBytes`. The manager
  /// asks only when no download pass runs in this process.
  func scheduleDownload(estimatedDownloadBytes: Int64) -> ScheduleResult

  /// Cancels every transfer job and stops the preparation.
  func cancelAll()
}

/// `TransferScheduler` on the platform's task APIs: the port of nyx-android's
/// `PlatformTransferScheduler`. Tasks carry no identifiers of the queue: the system keeps
/// its requests in storage of its own, so there is one fixed task identifier per direction
/// (`uploadTaskIdentifier`, `downloadTaskIdentifier`), one for the queued work
/// (`queuedTaskIdentifier`), one for the retry of each direction's continued task
/// (`uploadRetryTaskIdentifier`, `downloadRetryTaskIdentifier`), and nothing else in a request;
/// each pass reads its queue from SQLCipher.
///
/// - **iOS 26 and later** (Android's API 34 and later). The preparation is `PrepareService`,
///   started while the app is visible, in background task time. The upload, and the download of
///   what the user tapped, are each a continued processing task (`BGContinuedProcessingTask`),
///   shown by the system under its fixed title (`TransferNotifications`). One of at most
///   `quietBytes` goes as on iOS 17 to 25 instead, with nothing shown. Submitting
///   one fails outside the foreground; that is `ScheduleResult.notAllowed`, and the next
///   foregrounding schedules it. A request pending under the identifier is replaced, so it is
///   submitted only when the manager asks for the upload, which it does only when no upload pass
///   runs. A run that asks for a retry waits out its direction's back-off as a processing task
///   that runs that direction only, and the next connection or foregrounding asks again sooner
///   (`TransferWorker.scheduleRetry(of:)`), since iOS takes a continued task only from the
///   foreground.
/// - **iOS 17 to 25** (Android's API 26 to 33). One run of `TransferWorker` that prepares, uploads
///   and downloads, in this process at once under background task time (WorkManager's expedited
///   work), and the queued work (a `BGProcessingTask` that needs a network) for what that run
///   leaves: a request replaces the one pending under the identifier, as WorkManager's
///   `ExistingWorkPolicy.REPLACE` does. The manager asks only when no pass runs in this process,
///   so what it replaces is in no pass, most often waiting out a back-off after a transient
///   failure, and a send the user just made runs now rather than behind that back-off. Nothing is
///   lost, since every pass reads its queue from SQLCipher.
public final class PlatformTransferScheduler: TransferScheduler, Sendable {
  /// The queued transfer work: a processing task that needs a network, registered under this
  /// identifier.
  public static let queuedTaskIdentifier = "com.nyx.nyxchat.transfer.queued"

  /// The retry of the upload's continued task, on iOS 26 and later: a processing task that needs
  /// a network and runs the upload phase only (`TransferWorker.scheduleRetry(of:)`). It is under
  /// neither continued task's wildcard.
  public static let uploadRetryTaskIdentifier = "com.nyx.nyxchat.transfer.retry.upload"

  /// The retry of the download's continued task, on iOS 26 and later: the download phase only.
  public static let downloadRetryTaskIdentifier = "com.nyx.nyxchat.transfer.retry.download"

  /// The upload the user started: a continued processing task, under `uploadTaskPattern`.
  public static let uploadTaskIdentifier = "com.nyx.nyxchat.transfer.upload.job"

  /// The download the user tapped: a continued processing task, under `downloadTaskPattern`.
  public static let downloadTaskIdentifier = "com.nyx.nyxchat.transfer.download.job"

  /// The wildcard the upload task is registered under: a continued task's identifier starts with
  /// the app's bundle identifier and is registered by a pattern that ends in `.*`.
  public static let uploadTaskPattern = "com.nyx.nyxchat.transfer.upload.*"

  /// The wildcard the download task is registered under.
  public static let downloadTaskPattern = "com.nyx.nyxchat.transfer.download.*"

  /// The first back-off of the queued work after a transient failure, doubled for each retry in
  /// a row, as WorkManager's exponential back-off.
  static let backOff: Duration = .seconds(30)

  /// The longest back-off of the queued work: WorkManager's `MAX_BACKOFF_MILLIS`.
  static let maxBackOff: Duration = .seconds(5 * 60 * 60)

  /// The queued work that retries the continued task of `phase`: the upload's or the download's
  /// own. The preparation has no continued task; its work is the queued work of iOS 17 to 25.
  static func retryTaskIdentifier(_ phase: TransferPhase) -> String {
    switch phase {
    case .upload: uploadRetryTaskIdentifier
    case .download: downloadRetryTaskIdentifier
    case .prepare: queuedTaskIdentifier
    }
  }

  /// The queued work behind a run of `phases` in this process: that of its direction, or the one
  /// of iOS 17 to 25 for a run of both.
  static func queuedIdentifier(_ phases: Set<TransferPhase>) -> String {
    switch (phases.contains(.upload), phases.contains(.download)) {
    case (true, false): uploadRetryTaskIdentifier
    case (false, true): downloadRetryTaskIdentifier
    default: queuedTaskIdentifier
    }
  }

  /// The most a transfer moves with nothing shown: photos and small files. A continued task puts a
  /// card of the system on the screen for each, which only a long transfer is worth.
  static let quietBytes: Int64 = 16 * 1024 * 1024

  private let continuedProcessing: Bool
  private let tasks: any TransferTaskSubmitting
  private let startWork: @Sendable (Set<TransferPhase>) -> Void
  private let stopWork: @Sendable () -> Void
  private let startPreparation: @Sendable () -> Bool
  private let stopPreparation: @Sendable () -> Void
  private let notifications: TransferNotifications
  private let log: NyxLog
  private let continuedUnavailable = OSAllocatedUnfairLock(initialState: false)

  /// The scheduler of this device: continued processing tasks where iOS has them.
  public convenience init(
    worker: TransferWorker, preparation: PrepareService,
    notifications: TransferNotifications = TransferNotifications()
  ) {
    let continuedProcessing: Bool
    if #available(iOS 26, *) {
      continuedProcessing = true
    } else {
      continuedProcessing = false
    }
    self.init(
      continuedProcessing: continuedProcessing, tasks: SystemTransferTasks(),
      startWork: { worker.startInProcess($0) }, stopWork: { worker.stopInProcess() },
      startPreparation: { preparation.start() }, stopPreparation: { preparation.stop() },
      notifications: notifications)
  }

  /// The scheduler with `continuedProcessing`, whether this device runs continued processing
  /// tasks (Android's `sdkInt` seam), and the system's APIs as seams.
  init(
    continuedProcessing: Bool,
    tasks: any TransferTaskSubmitting,
    startWork: @escaping @Sendable (Set<TransferPhase>) -> Void,
    stopWork: @escaping @Sendable () -> Void,
    startPreparation: @escaping @Sendable () -> Bool,
    stopPreparation: @escaping @Sendable () -> Void,
    notifications: TransferNotifications,
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.continuedProcessing = continuedProcessing
    self.tasks = tasks
    self.startWork = startWork
    self.stopWork = stopWork
    self.startPreparation = startPreparation
    self.stopPreparation = stopPreparation
    self.notifications = notifications
    self.log = log
  }

  public func schedule(prepare: Bool, upload: Bool, estimatedUploadBytes: Int64)
    -> ScheduleResult
  {
    if !continued(Self.uploadTaskIdentifier) || (upload && estimatedUploadBytes <= Self.quietBytes)
    {
      // One run does both
      enqueueWork(prepare ? [.prepare, .upload] : [.upload])
      return .scheduled
    }
    guard upload else {
      return prepare && !startPreparation() ? .notAllowed : .scheduled
    }
    if !scheduleUpload() {
      // The one run in this process prepares too, so no separate preparation starts
      enqueueWork(prepare ? [.prepare, .upload] : [.upload])
      return .scheduled
    }
    if prepare && !startPreparation() {
      tasks.cancel(Self.uploadTaskIdentifier)
      return .notAllowed
    }
    return .scheduled
  }

  public func scheduleLocal() -> ScheduleResult {
    if !continuedProcessing {
      // The run in this process, with no queued work behind it: that one needs a network
      startWork(Set(TransferPhase.allCases))
      return .scheduled
    }
    return startPreparation() ? .scheduled : .notAllowed
  }

  public func scheduleDownload(estimatedDownloadBytes: Int64) -> ScheduleResult {
    if !continued(Self.downloadTaskIdentifier) || estimatedDownloadBytes <= Self.quietBytes {
      enqueueWork([.download])
      return .scheduled
    }
    if scheduleContinued(downloadJob()) { return .scheduled }
    enqueueWork([.download])
    return .scheduled
  }

  public func cancelAll() {
    stopWork()
    if !continuedProcessing {
      tasks.cancel(Self.queuedTaskIdentifier)
      return
    }
    tasks.cancel(Self.uploadTaskIdentifier)
    tasks.cancel(Self.downloadTaskIdentifier)
    // The back-off each continued task's retry waits out, and a queued work left from iOS 25
    tasks.cancel(Self.uploadRetryTaskIdentifier)
    tasks.cancel(Self.downloadRetryTaskIdentifier)
    tasks.cancel(Self.queuedTaskIdentifier)
    stopPreparation()
  }

  /// Whether the continued task under `identifier` can be submitted: iOS 26 or later, with its
  /// launch handler registered.
  private func continued(_ identifier: String) -> Bool {
    continuedProcessing && !continuedUnavailable.withLock { $0 } && tasks.isRegistered(identifier)
  }

  private func scheduleUpload() -> Bool { scheduleContinued(uploadJob()) }

  /// Submits `request`, a continued task, in place of the one pending under its identifier.
  ///
  /// - Returns: false when the system refused it; the caller runs the work in this process.
  private func scheduleContinued(_ request: TransferTaskRequest) -> Bool {
    guard case .continued(let identifier, _) = request else { return false }
    tasks.cancel(identifier)
    do {
      try tasks.submit(request)
      return true
    } catch {
      let failure = error as NSError
      log.warning(
        "Transfer job not scheduled: \(failure.domain) \(failure.code); running in this process")
      if failure.domain == BGTaskScheduler.Error.errorDomain
        && failure.code == BGTaskScheduler.Error.Code.unavailable.rawValue
      {
        continuedUnavailable.withLock { $0 = true }
      }
      return false
    }
  }

  /// The queued work in place of the one pending, and the run in this process now: of `phases`, so
  /// that a short upload never waits behind a long download, or of every phase on iOS 17 to 25,
  /// where one run does all.
  private func enqueueWork(_ phases: Set<TransferPhase>) {
    let phases = continuedProcessing ? phases : Set(TransferPhase.allCases)
    let identifier = Self.queuedIdentifier(phases)
    tasks.cancel(identifier)
    do {
      try tasks.submit(.queued(identifier: identifier, earliestBegin: nil))
    } catch {
      // The run in this process goes on; the next schedule asks again. The type only
      log.warning("Queued transfer work not submitted: \(errorTypeName(error))")
    }
    startWork(phases)
  }

  /// The upload task of iOS 26 and later: the fixed identifier and title, nothing else.
  func uploadJob() -> TransferTaskRequest {
    .continued(identifier: Self.uploadTaskIdentifier, title: notifications.sending())
  }

  /// The download task of iOS 26 and later: the fixed identifier and title, nothing else.
  func downloadJob() -> TransferTaskRequest {
    .continued(identifier: Self.downloadTaskIdentifier, title: notifications.downloading())
  }
}
