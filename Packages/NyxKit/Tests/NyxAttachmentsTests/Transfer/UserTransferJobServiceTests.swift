import Foundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `UserTransferJobService` and its `JobRuns` (`docs/protocols/attachments.md`, "On the device"):
/// the upload task and the download task can run at once on one service, and the system ends one of
/// them by its identifier, so only that task's run is cancelled; the other goes on and completes
/// its task itself. The port of nyx-android's `UserTransferJobServiceTest`, case for case; the
/// platform's stop of a job is a continued task's expiration (`FakeBackgroundTask.expire()`). iOS
/// adds each task's title, progress and completion, and the reschedule at the next connection or
/// foregrounding that a task the system ended, or a run that asked for a retry, arms.
@Suite(.timeLimit(.minutes(1)))
final class UserTransferJobServiceTests: Sendable {
  static let upload = PlatformTransferScheduler.uploadTaskIdentifier
  static let download = PlatformTransferScheduler.downloadTaskIdentifier

  /// The phase of each run that asked for a retry, and of each that ended otherwise.
  let retries = OSAllocatedUnfairLock(initialState: [TransferPhase]())
  let endings = OSAllocatedUnfairLock(initialState: [TransferPhase]())

  private func service(_ transferJob: FakeTransferJob) -> UserTransferJobService {
    let retries = retries
    let endings = endings
    return UserTransferJobService(
      transferJob: { transferJob }, notifications: TransferNotifications(),
      retryLater: { phase in retries.withLock { $0.append(phase) } },
      ended: { phase in endings.withLock { $0.append(phase) } })
  }

  // MARK: - the runs

  @Test("should cancel only the run of the job id that is stopped")
  func cancelsOnlyStoppedRun() async throws {
    // Given - both directions running
    let runs = JobRuns()
    let started = Timeline()
    let cancelled = Timeline()
    let downloadDone = TestGate()
    let upload = runs.start(Self.upload) {
      started.record(Self.upload)
      do { try await awaitCancellation() } catch { cancelled.record(Self.upload) }
    }
    let download = runs.start(Self.download) {
      started.record(Self.download)
      do { try await downloadDone.wait() } catch { cancelled.record(Self.download) }
    }
    #expect(await waitUntil { started.events.count == 2 })

    // When - the system ends the upload
    runs.stop(Self.upload)
    await upload.value

    // Then
    #expect(cancelled.events == [Self.upload])
    #expect(!runs.isRunning(Self.upload))
    #expect(runs.isRunning(Self.download), "the download goes on")

    // When - the download ends on its own
    downloadDone.open()
    await download.value

    // Then - it leaves the runs by itself
    #expect(cancelled.events == [Self.upload])
    #expect(!runs.isRunning(Self.download))
  }

  @Test("should cancel both runs when both jobs are stopped, whichever started last")
  func cancelsBothRuns() async throws {
    // Given
    let runs = JobRuns()
    let started = Timeline()
    let cancelled = Timeline()
    let tasks = [Self.upload, Self.download].map { id in
      runs.start(id) {
        started.record(id)
        do { try await awaitCancellation() } catch { cancelled.record(id) }
      }
    }
    #expect(await waitUntil { started.events.count == 2 })

    // When - the network goes: the system ends each
    runs.stop(Self.upload)
    runs.stop(Self.download)
    for task in tasks { await task.value }

    // Then
    #expect(Set(cancelled.events) == [Self.upload, Self.download])
  }

  @Test("should leave a run alone when another id with no run is stopped")
  func leavesOtherRunAlone() async throws {
    // Given
    let runs = JobRuns()
    let started = TestGate()
    let download = runs.start(Self.download) {
      started.open()
      _ = try? await awaitCancellation()
    }
    try await started.wait()

    // When
    runs.stop(Self.upload)

    // Then
    #expect(runs.isRunning(Self.download))
    runs.stop(Self.download)
    await download.value
  }

  @Test("should cancel a run its id still had when that id starts again")
  func replacesRunOfSameId() async throws {
    // Given
    let runs = JobRuns()
    let started = TestGate()
    let firstCancelled = OSAllocatedUnfairLock(initialState: false)
    let first = runs.start(Self.upload) {
      started.open()
      do { try await awaitCancellation() } catch { firstCancelled.withLock { $0 = true } }
    }
    try await started.wait()

    // When
    let second = runs.start(Self.upload) { _ = try? await awaitCancellation() }
    await first.value

    // Then - the new run is the id's run, and the old one's end does not take it out
    #expect(firstCancelled.withLock { $0 })
    #expect(runs.isRunning(Self.upload))
    runs.stop(Self.upload)
    await second.value
  }

  // MARK: - the service

  @Test("should keep the download running when the platform stops the upload that started first")
  func keepsDownloadWhenUploadStops() async throws {
    // Given - the upload task running, then a tapped download
    let started = Timeline()
    let cancelled = OSAllocatedUnfairLock(initialState: Set<TransferPhase>())
    let transferJob = FakeTransferJob { phases, _ in
      let phase = try #require(phases.first)
      started.record(phase.rawValue)
      do {
        try await awaitCancellation()
      } catch {
        cancelled.withLock { _ = $0.insert(phase) }
        throw error
      }
    }
    let service = service(transferJob)
    let uploadTask = FakeBackgroundTask(Self.upload)
    let downloadTask = FakeBackgroundTask(Self.download)
    service.start(uploadTask)
    service.start(downloadTask)
    #expect(await waitUntil { started.events.count == 2 }, "both runs started")

    // When
    uploadTask.expire()

    // Then - the upload's run is cancelled, and the download's goes on
    #expect(await waitUntil { uploadTask.completions == [false] })
    #expect(cancelled.withLock { $0 } == [.upload])
    #expect(downloadTask.completions == [])

    // When - the download is stopped too
    downloadTask.expire()

    // Then
    #expect(await waitUntil { downloadTask.completions == [false] })
    #expect(cancelled.withLock { $0 } == [.upload, .download])
  }

  @Test("should end each job with the outcome of its own run")
  func endsEachTaskWithItsOutcome() async throws {
    // Given - the download ends asking for a retry while the upload still runs
    let uploadRunning = TestGate()
    let transferJob = FakeTransferJob { phases, _ in
      if phases == [.upload] {
        uploadRunning.open()
        try await awaitCancellation()
      }
      return .retry
    }
    let service = service(transferJob)
    let uploadTask = FakeBackgroundTask(Self.upload)
    service.start(uploadTask)
    try await uploadRunning.wait()

    // When
    let downloadTask = FakeBackgroundTask(Self.download)
    service.start(downloadTask)

    // Then - the download's task ended, with the back-off it asked for
    #expect(await waitUntil { downloadTask.completions == [false] })
    #expect(retries.withLock { $0 } == [.download])
    #expect(endings.withLock { $0 } == [])
    #expect(uploadTask.completions == [])
    service.stop(Self.upload)
  }

  // MARK: - iOS

  @Test("should show each task under its fixed title and complete it once its run is done")
  func showsTitleAndCompletes() async throws {
    // Given
    let transferJob = FakeTransferJob()
    let service = service(transferJob)
    let uploadTask = FakeBackgroundTask(Self.upload)
    let downloadTask = FakeBackgroundTask(Self.download)

    // When
    service.start(uploadTask)
    service.start(downloadTask)

    // Then - one phase each, no back-off asked for
    #expect(
      await waitUntil { uploadTask.completions == [true] && downloadTask.completions == [true] })
    let notifications = TransferNotifications()
    #expect(uploadTask.titles == [notifications.sending()])
    #expect(downloadTask.titles == [notifications.downloading()])
    #expect(Set(transferJob.runs) == [[.upload], [.download]])
    #expect(retries.withLock { $0 } == [])
    #expect(Set(endings.withLock { $0 }) == [.upload, .download], "each back-off starts again")
  }

  @Test("should show on each task the share of the bytes its own run moved, from none at its start")
  func showsProgressOfItsRun() async throws {
    // Given - each run moves part of its items, as the uploader and the downloader report them
    let transferJob = FakeTransferJob { phases, _ in
      if phases == [.upload] {
        TransferProgress.current?.moved("item-1", 250, of: 1_000)
        TransferProgress.current?.moved("item-1", 1_000, of: 1_000)
        // A second item reached: the share falls back, sizes unshown
        TransferProgress.current?.moved("item-2", 0, of: 1_000)
      } else {
        TransferProgress.current?.moved("received-1", 4_000, of: 5_000)
      }
      return .done
    }
    let service = service(transferJob)
    let uploadTask = FakeBackgroundTask(Self.upload)
    let downloadTask = FakeBackgroundTask(Self.download)

    // When
    service.start(uploadTask)
    service.start(downloadTask)

    // Then - in units of no size, each task only its own run's
    #expect(
      await waitUntil { uploadTask.completions == [true] && downloadTask.completions == [true] })
    #expect(uploadTask.progress == [2_500, 10_000, 5_000])
    #expect(downloadTask.progress == [8_000])
    #expect(TransferProgress.current == nil, "nothing outside a run reports to it")
  }

  @Test(
    "should wait out the back-off and ask again at the next connection or foregrounding when the system ends a task"
  )
  func reschedulesAfterExpiry() async throws {
    // Given - the upload running, over the worker's back-off as the app builds the service
    let started = TestGate()
    let (service, manager, tasks) = serviceOverWorker { _ in
      started.open()
      try await awaitCancellation()
    }
    let uploadTask = FakeBackgroundTask(Self.upload)
    service.start(uploadTask)
    try await started.wait()

    // When - the system ends it
    uploadTask.expire()

    // Then - the queued work waits out its back-off, which only an idle device runs, and the
    // next connection or foregrounding asks again sooner
    #expect(await waitUntil { uploadTask.completions == [false] })
    #expect(tasks.pendingIdentifiers == [PlatformTransferScheduler.uploadRetryTaskIdentifier])
    #expect(manager.rescheduledOnEvent == 1)
    #expect(manager.rescheduled == 0)
  }

  @Test(
    "should wait out the back-off and ask again at the next connection or foregrounding when a run asks for a retry"
  )
  func reschedulesAfterRetry() async throws {
    // Given - a host that answers 503 past every try of the pass
    let (service, manager, tasks) = serviceOverWorker { _ in .retry(afterMs: 0) }
    let downloadTask = FakeBackgroundTask(Self.download)

    // When
    service.start(downloadTask)

    // Then
    #expect(await waitUntil { downloadTask.completions == [false] })
    #expect(tasks.pendingIdentifiers == [PlatformTransferScheduler.downloadRetryTaskIdentifier])
    #expect(manager.rescheduledOnEvent == 1)
    #expect(manager.rescheduled == 0)
  }

  @Test(
    "should start a direction's back-off again when its continued task succeeds between two failures"
  )
  func resetsBackOffAfterSuccess() async throws {
    // Given - the upload failing for now twice in a row, the second waiting 60 s
    let answers = OSAllocatedUnfairLock(
      initialState: [TransferPassResult.retry(afterMs: 0), .retry(afterMs: 0), .done])
    let (service, _, tasks) = serviceOverWorker { _ in
      answers.withLock { answers in answers.isEmpty ? .retry(afterMs: 0) : answers.removeFirst() }
    }
    for run in 1...2 {
      let task = FakeBackgroundTask(Self.upload)
      service.start(task)
      #expect(await waitUntil { task.completions == [false] }, "run \(run)")
    }
    #expect(tasks.pending == [Self.uploadRetry(at: 60)])

    // When - a later continued upload succeeds, then one fails for now hours after
    let succeeded = FakeBackgroundTask(Self.upload)
    service.start(succeeded)
    #expect(await waitUntil { succeeded.completions == [true] })
    #expect(tasks.pending == [], "its retry is taken back")
    let failed = FakeBackgroundTask(Self.upload)
    service.start(failed)
    #expect(await waitUntil { failed.completions == [false] })

    // Then - from 30 s, not as a third failure in a row
    #expect(tasks.pending == [Self.uploadRetry(at: 30)])
  }

  /// The upload's retry, `seconds` after the worker's clock of `serviceOverWorker`.
  private static func uploadRetry(at seconds: TimeInterval) -> TransferTaskRequest {
    .queued(
      identifier: PlatformTransferScheduler.uploadRetryTaskIdentifier,
      earliestBegin: Date(timeIntervalSince1970: 1_800_000_000).addingTimeInterval(seconds))
  }

  /// The service as the app builds it, over the real job body and the worker's back-off, with
  /// each pass answered by `pass`.
  private func serviceOverWorker(
    _ pass: @escaping @Sendable (Set<TransferPhase>) async throws -> TransferPassResult
  ) -> (UserTransferJobService, FakeJobHandOff, FakeTransferTasks) {
    let manager = FakeJobHandOff()
    let tasks = FakeTransferTasks()
    let worker = TransferWorker(
      transferJob: { FakeTransferJob() }, manager: { manager }, tasks: tasks,
      time: FakeBackgroundTime(), now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let transferJob = TransferJob(
      session: FakeSessionUsable(), runner: { PhasePass(answer: pass) }, manager: { manager },
      store: { FakeWorkReading() })
    return (UserTransferJobService(transferJob: { transferJob }, worker: worker), manager, tasks)
  }
}

/// A pass whose result `answer` gives for the phases it is asked to run.
private struct PhasePass: TransferPassRunning {
  let answer: @Sendable (Set<TransferPhase>) async throws -> TransferPassResult

  func run(
    _ phases: Set<TransferPhase>,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferPassResult {
    try await answer(phases)
  }

  func preparationNotStarted() {}
}
