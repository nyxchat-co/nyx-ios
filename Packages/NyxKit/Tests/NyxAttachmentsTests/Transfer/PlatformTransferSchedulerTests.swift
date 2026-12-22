import Foundation
import NyxL10n
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `PlatformTransferScheduler` (`docs/protocols/attachments.md`, "On the device"): one fixed
/// continued processing task identifier per direction on iOS 26 and later, one fixed queued task
/// identifier below, and nothing a message, an attachment or a blob could be found by: a request
/// is its identifier and, for a continued task, its fixed title, and nothing else.
///
/// iOS 17 to 25 and iOS 26 are modelled through the scheduler's `continuedProcessing` seam, the
/// port of Android's `sdkInt`; the task scheduler is a fake that keeps the pending requests by
/// identifier, as `BGTaskScheduler` does. The port of nyx-android's
/// `PlatformTransferSchedulerTest`, case for case: a continued task takes no estimate of its bytes
/// and always has a network, so those two checks have nothing to read on iOS (`docs/parity.md`).
@Suite
final class PlatformTransferSchedulerTests: Sendable {
  private struct Counts {
    var preparationsStarted = 0
    var preparationsStopped = 0
    var preparationAllowed = true
    var workStarted: [Set<TransferPhase>] = []
    var workStopped = 0
  }

  let tasks = FakeTransferTasks()
  /// More than goes with nothing shown.
  private let long = PlatformTransferScheduler.quietBytes + 1
  private let counts = OSAllocatedUnfairLock(initialState: Counts())
  let notifications = TransferNotifications()

  static let upload = PlatformTransferScheduler.uploadTaskIdentifier
  static let download = PlatformTransferScheduler.downloadTaskIdentifier
  static let queued = PlatformTransferScheduler.queuedTaskIdentifier

  private var preparationsStarted: Int { counts.withLock { $0.preparationsStarted } }
  private var preparationsStopped: Int { counts.withLock { $0.preparationsStopped } }
  private var workStarted: Int { counts.withLock { $0.workStarted.count } }
  private var workStopped: Int { counts.withLock { $0.workStopped } }

  private func scheduler(continuedProcessing: Bool) -> PlatformTransferScheduler {
    let counts = counts
    return PlatformTransferScheduler(
      continuedProcessing: continuedProcessing, tasks: tasks,
      startWork: { phases in counts.withLock { $0.workStarted.append(phases) } },
      stopWork: { counts.withLock { $0.workStopped += 1 } },
      startPreparation: {
        counts.withLock { counts in
          counts.preparationsStarted += 1
          return counts.preparationAllowed
        }
      },
      stopPreparation: { counts.withLock { $0.preparationsStopped += 1 } },
      notifications: notifications)
  }

  private var continuedSubmitted: [TransferTaskRequest] {
    tasks.submitted.filter {
      if case .continued = $0 { return true }
      return false
    }
  }

  @Test(
    "should start the preparation and schedule the upload as a user-initiated job with the fixed id and no extras on API 34+"
  )
  func schedulesUploadTask() {
    // When
    let result = scheduler(continuedProcessing: true).schedule(
      prepare: true, upload: true, estimatedUploadBytes: long)

    // Then - the request is the fixed identifier and the fixed title, and nothing else
    #expect(result == .scheduled)
    #expect(preparationsStarted == 1)
    #expect(
      tasks.pending == [.continued(identifier: Self.upload, title: notifications.sending())])
    #expect(workStarted == 0)
  }

  @Test("should leave the preparation alone when nothing is left to prepare")
  func leavesPreparationAlone() {
    // When
    _ = scheduler(continuedProcessing: true).schedule(
      prepare: false, upload: true, estimatedUploadBytes: long)

    // Then
    #expect(preparationsStarted == 0)
    #expect(tasks.pendingIdentifiers == [Self.upload])
  }

  @Test("should report a refused preparation, so the next foregrounding starts it")
  func reportsRefusedPreparation() {
    // Given - the app is no longer in the foreground
    counts.withLock { $0.preparationAllowed = false }

    // When / Then
    #expect(
      scheduler(continuedProcessing: true).schedule(
        prepare: true, upload: true, estimatedUploadBytes: long) == .notAllowed)
  }

  @Test("should queue the work and submit no continued task when none is registered")
  func fallsBackWhenContinuedTaskNotRegistered() {
    // Given
    tasks.unregister([Self.upload, Self.download])

    // When
    let upload = scheduler(continuedProcessing: true).schedule(
      prepare: false, upload: true, estimatedUploadBytes: long)
    let download = scheduler(continuedProcessing: true).scheduleDownload(
      estimatedDownloadBytes: long)

    // Then
    #expect(upload == .scheduled)
    #expect(download == .scheduled)
    #expect(continuedSubmitted == [])
    #expect(
      tasks.pendingIdentifiers == [
        PlatformTransferScheduler.downloadRetryTaskIdentifier,
        PlatformTransferScheduler.uploadRetryTaskIdentifier,
      ])
    #expect(workStarted == 2)
  }

  @Test("should leave the upload job alone when only the preparation is asked for on API 34+")
  func leavesUploadTaskAlone() {
    // Given - an upload task pending or running under the fixed identifier
    let scheduler = scheduler(continuedProcessing: true)
    _ = scheduler.schedule(prepare: false, upload: true, estimatedUploadBytes: long)
    let pending = tasks.pending

    // When - a send while its pass runs: the pass takes the upload
    let result = scheduler.schedule(prepare: true, upload: false, estimatedUploadBytes: long)

    // Then - submitting the identifier again would stop the pass in flight
    #expect(result == .scheduled)
    #expect(preparationsStarted == 1)
    #expect(tasks.submitted.count == 1)
    #expect(tasks.cancelled == [Self.upload])
    #expect(tasks.pending == pending)
  }

  @Test(
    "should enqueue one expedited work under the fixed name with no data and no tag of its own below API 34"
  )
  func enqueuesQueuedWork() {
    // When
    let result = scheduler(continuedProcessing: false).schedule(
      prepare: true, upload: true, estimatedUploadBytes: long)

    // Then - the run in this process now, and the queued work for what it leaves, by its
    // identifier only
    #expect(result == .scheduled)
    #expect(tasks.pending == [.queued(identifier: Self.queued, earliestBegin: nil)])
    #expect(workStarted == 1)
    #expect(preparationsStarted == 0)
    #expect(continuedSubmitted == [])
  }

  @Test(
    "should keep the note to self with the preparation alone, or the in-process run below API 34")
  func schedulesLocalPass() {
    let modern = scheduler(continuedProcessing: true)
    #expect(modern.scheduleLocal() == .scheduled)
    #expect(preparationsStarted == 1)
    #expect(tasks.pending.isEmpty)

    counts.withLock { $0.preparationAllowed = false }
    #expect(modern.scheduleLocal() == .notAllowed)

    // Below iOS 26 the run in this process takes it, and no queued work needing a network is made
    #expect(scheduler(continuedProcessing: false).scheduleLocal() == .scheduled)
    #expect(workStarted == 1)
    #expect(tasks.pending.isEmpty)
  }

  @Test("should put a new request in place of the work waiting under the name below API 34")
  func replacesWaitingWork() throws {
    // Given - the last run waits out its back-off as the queued work
    try tasks.submit(
      .queued(identifier: Self.queued, earliestBegin: Date(timeIntervalSinceNow: 30)))

    // When - a send while the last job waits out its back-off; the manager asks only when no
    // pass of this process runs
    _ = scheduler(continuedProcessing: false).schedule(
      prepare: true, upload: true, estimatedUploadBytes: long)

    // Then - replaced and run now; the queue is in SQLCipher, so the replaced request takes
    // nothing with it
    #expect(tasks.cancelled == [Self.queued])
    #expect(tasks.pending == [.queued(identifier: Self.queued, earliestBegin: nil)])
  }

  @Test(
    "should schedule a tapped download as a user-initiated job with the fixed download id and no extras on API 34+"
  )
  func schedulesDownloadTask() {
    // Given - an upload task pending under its own identifier
    let scheduler = scheduler(continuedProcessing: true)
    _ = scheduler.schedule(prepare: false, upload: true, estimatedUploadBytes: long)

    // When
    let result = scheduler.scheduleDownload(estimatedDownloadBytes: long)

    // Then - a second task beside it, the preparation untouched
    #expect(result == .scheduled)
    #expect(
      tasks.pending.contains(
        .continued(identifier: Self.download, title: notifications.downloading())))
    #expect(Set(tasks.pendingIdentifiers) == [Self.upload, Self.download])
    #expect(preparationsStarted == 0)
    #expect(workStarted == 0)
  }

  @Test(
    "should run a tapped download in the one expedited work under the fixed name below API 34")
  func runsDownloadInQueuedWork() {
    // When
    let result = scheduler(continuedProcessing: false).scheduleDownload(
      estimatedDownloadBytes: long)

    // Then - the worker downloads as well as it prepares and uploads
    #expect(result == .scheduled)
    #expect(tasks.pending == [.queued(identifier: Self.queued, earliestBegin: nil)])
    #expect(workStarted == 1)
    #expect(continuedSubmitted == [])
  }

  @Test("should keep WorkManager's job ids clear of the fixed ones")
  func keepsIdentifiersApart() {
    // Each continued task under its own wildcard, which matches neither the other one nor the
    // queued work; every identifier under the app's bundle identifier
    let uploadStem = String(PlatformTransferScheduler.uploadTaskPattern.dropLast())
    let downloadStem = String(PlatformTransferScheduler.downloadTaskPattern.dropLast())
    #expect(PlatformTransferScheduler.uploadTaskPattern.hasSuffix(".*"))
    #expect(PlatformTransferScheduler.downloadTaskPattern.hasSuffix(".*"))
    #expect(Self.upload.hasPrefix(uploadStem) && !Self.upload.hasPrefix(downloadStem))
    #expect(Self.download.hasPrefix(downloadStem) && !Self.download.hasPrefix(uploadStem))
    // Each direction's retry is a processing task, under neither wildcard
    let retries = [
      PlatformTransferScheduler.uploadRetryTaskIdentifier,
      PlatformTransferScheduler.downloadRetryTaskIdentifier,
    ]
    for identifier in [Self.queued] + retries {
      #expect(!identifier.hasPrefix(uploadStem) && !identifier.hasPrefix(downloadStem))
    }
    #expect(Set([Self.upload, Self.download, Self.queued] + retries).count == 5)
    for identifier in [Self.upload, Self.download, Self.queued] + retries {
      #expect(identifier.hasPrefix("com.nyx.nyxchat."))
    }
    #expect(PlatformTransferScheduler.retryTaskIdentifier(.upload) == retries[0])
    #expect(PlatformTransferScheduler.retryTaskIdentifier(.download) == retries[1])
  }

  @Test("should cancel both directions and stop the preparation on API 34+")
  func cancelsContinuedTasks() {
    // Given
    let scheduler = scheduler(continuedProcessing: true)
    _ = scheduler.schedule(prepare: true, upload: true, estimatedUploadBytes: long)
    // ...and each direction's retry waiting out its back-off
    for identifier in [
      PlatformTransferScheduler.uploadRetryTaskIdentifier,
      PlatformTransferScheduler.downloadRetryTaskIdentifier,
    ] {
      try? tasks.submit(.queued(identifier: identifier, earliestBegin: nil))
    }

    // When
    scheduler.cancelAll()

    // Then - with the run of a short transfer in this process
    #expect(tasks.pending == [])
    #expect(preparationsStopped == 1)
    #expect(workStopped == 1)
  }

  @Test("should cancel the unique work below API 34")
  func cancelsQueuedWork() {
    // When
    scheduler(continuedProcessing: false).cancelAll()

    // Then - the queued work, and the run in this process
    #expect(tasks.cancelled == [Self.queued])
    #expect(workStopped == 1)
  }

  // MARK: - iOS

  @Test("should move a short transfer in this process, so the system shows no card for it")
  func movesShortTransfersQuietly() {
    let scheduler = scheduler(continuedProcessing: true)

    let upload = scheduler.schedule(
      prepare: true, upload: true, estimatedUploadBytes: PlatformTransferScheduler.quietBytes)
    let download = scheduler.scheduleDownload(estimatedDownloadBytes: 1_000)

    #expect(upload == .scheduled)
    #expect(download == .scheduled)
    #expect(continuedSubmitted.isEmpty)
    // Each direction in a run of its own, so neither waits for a long one of the other
    #expect(counts.withLock { $0.workStarted } == [[.prepare, .upload], [.download]])
    #expect(preparationsStarted == 0)
  }

  @Test("should run in this process when the system refuses a continued task, and ask again")
  func fallsBackWhenContinuedTaskRefused() {
    // Given
    tasks.refuse {
      if case .continued = $0 { return true }
      return false
    }
    let scheduler = scheduler(continuedProcessing: true)

    // When
    let upload = scheduler.schedule(prepare: true, upload: true, estimatedUploadBytes: long)
    let download = scheduler.scheduleDownload(estimatedDownloadBytes: long)

    // Then - the one run prepares too, so no preparation of its own starts
    #expect(upload == .scheduled)
    #expect(download == .scheduled)
    #expect(preparationsStarted == 0)
    #expect(workStarted == 2)
    #expect(
      tasks.pendingIdentifiers == [
        PlatformTransferScheduler.downloadRetryTaskIdentifier,
        PlatformTransferScheduler.uploadRetryTaskIdentifier,
      ])

    // And - the next schedule submits the continued task again
    tasks.refuse { _ in false }
    #expect(
      scheduler.schedule(prepare: false, upload: true, estimatedUploadBytes: long) == .scheduled)
    #expect(tasks.pendingIdentifiers.contains(Self.upload))
    #expect(workStarted == 2)
  }

  @Test("should run the work in this process once continued tasks are unavailable")
  func staysInProcessWhenContinuedTasksUnavailable() {
    // Given
    tasks.refuse(with: NSError(domain: "BGTaskSchedulerErrorDomain", code: 1)) {
      if case .continued = $0 { return true }
      return false
    }
    let scheduler = scheduler(continuedProcessing: true)
    _ = scheduler.schedule(prepare: false, upload: true, estimatedUploadBytes: long)
    tasks.refuse { _ in false }

    // When
    let result = scheduler.schedule(prepare: false, upload: true, estimatedUploadBytes: long)

    // Then - no continued task is tried again
    #expect(result == .scheduled)
    #expect(workStarted == 2)
    #expect(continuedSubmitted.isEmpty)
  }

  @Test("should title each continued task with its fixed text, never what it moves")
  func titlesContinuedTasks() {
    let scheduler = scheduler(continuedProcessing: true)
    #expect(
      scheduler.uploadJob()
        == .continued(identifier: Self.upload, title: L10n.string(.notificationTransferSending)))
    #expect(
      scheduler.downloadJob()
        == .continued(
          identifier: Self.download, title: L10n.string(.notificationTransferDownloading)))
  }
}
