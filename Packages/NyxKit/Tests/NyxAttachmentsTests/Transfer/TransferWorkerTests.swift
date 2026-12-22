import Foundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `TransferWorker`, the transfer job of iOS 17 to 25 (`docs/protocols/attachments.md`, "On the
/// device"): every phase in this process in background task time, and the queued work (a
/// `BGProcessingTask`) for what that run leaves; a transient failure waits out a back-off of 30 s,
/// doubled for each retry in a row, as WorkManager's, and is asked for again at the next connection
/// or foregrounding, since the queued work runs only on an idle device; a run that ends otherwise
/// takes the queued work back; a run the system ends is run again by the queued work and asked for
/// again at the next connection or foregrounding. On iOS 26 and later, the retry of a continued
/// task runs its own direction only, under a back-off of its own that any run of it ending
/// otherwise starts again, and no processing task prepares.
///
/// nyx-android tests its worker through WorkManager's own test driver in no test of
/// `data/attachments/transfer`; these cases are iOS's own, over fakes of the task scheduler and of
/// the background time.
@Suite(.timeLimit(.minutes(1)))
final class TransferWorkerTests: Sendable {
  static let queued = PlatformTransferScheduler.queuedTaskIdentifier
  static let uploadRetry = PlatformTransferScheduler.uploadRetryTaskIdentifier
  static let downloadRetry = PlatformTransferScheduler.downloadRetryTaskIdentifier
  static let now = Date(timeIntervalSince1970: 1_800_000_000)

  let tasks = FakeTransferTasks()
  let time = FakeBackgroundTime()
  let manager = FakeJobHandOff()

  private func worker(_ transferJob: any TransferJobRunning, continuedProcessing: Bool = false)
    -> TransferWorker
  {
    let manager = manager
    return TransferWorker(
      transferJob: { transferJob }, manager: { manager }, tasks: tasks, time: time,
      now: { Self.now }, continuedProcessing: continuedProcessing)
  }

  /// A job that asks for its background time for its first phase, then answers `outcome`.
  private static func job(_ outcome: TransferJobOutcome) -> FakeTransferJob {
    FakeTransferJob { _, startForeground in
      try await startForeground(.prepare)
      return outcome
    }
  }

  private func queuedAt(_ seconds: TimeInterval, _ identifier: String = queued)
    -> TransferTaskRequest
  {
    .queued(identifier: identifier, earliestBegin: Self.now.addingTimeInterval(seconds))
  }

  @Test("should run every phase in this process in background task time, ended with the run")
  func runsInProcess() async throws {
    // Given
    let transferJob = Self.job(.done)

    // When - a send
    worker(transferJob).startInProcess()

    // Then - every phase, under one grant ended with the run; nothing left queued
    #expect(await waitUntil { time.ended == 1 })
    #expect(transferJob.runs == [Set(TransferPhase.allCases)])
    #expect(time.begins == 1)
    #expect(tasks.cancelled == [Self.queued])
  }

  @Test("should checkpoint and wait for the next foregrounding when the system gives no time")
  func checkpointsWithoutTime() async throws {
    // Given - no background task time left to the app, and the job over its real body
    time.granting = false
    let manager = manager
    let transferJob = TransferJob(
      session: FakeSessionUsable(), runner: { FakePassRunner(.done) }, manager: { manager },
      store: { FakeWorkReading() })

    // When
    worker(transferJob).startInProcess()

    // Then - the manager reschedules at the next foregrounding; no back-off is asked for
    #expect(await waitUntil { manager.rescheduled == 1 })
    #expect(await waitUntil { tasks.cancelled == [Self.queued] })
    #expect(tasks.pending == [])
  }

  @Test("should wait out a back-off of 30 s, doubled for each retry in a row, as the queued work")
  func backsOffExponentially() async throws {
    // Given
    let worker = worker(Self.job(.retry))

    // When - the queued work fails for now, twice
    let first = FakeBackgroundTask(Self.queued)
    worker.handle(first)
    #expect(await waitUntil { first.completions == [false] })
    #expect(tasks.pending == [queuedAt(30)])
    let second = FakeBackgroundTask(Self.queued)
    worker.handle(second)
    #expect(await waitUntil { second.completions == [false] })

    // Then
    #expect(tasks.pending == [queuedAt(60)])
  }

  @Test(
    "should ask again at the next connection or foregrounding after a transient failure, as the queued work waits for an idle device"
  )
  func reschedulesSoonerAfterRetry() async throws {
    // Given
    let worker = worker(Self.job(.retry))

    // When - the run in this process fails for now
    worker.startInProcess()

    // Then - the back-off as the queued work, and the manager asks again at the next trigger
    #expect(await waitUntil { time.ended == 1 })
    #expect(tasks.pending == [queuedAt(30)])
    #expect(manager.rescheduledOnEvent == 1)

    // When - a continued upload task's run fails for now
    worker.scheduleRetry(of: .upload)

    // Then - its own retry, from 30 s, and the manager asks again
    #expect(tasks.pending == [queuedAt(30), queuedAt(30, Self.uploadRetry)])
    #expect(manager.rescheduledOnEvent == 2)
    #expect(manager.rescheduled == 0, "the watchdog would cut the back-off short")
  }

  @Test("should take the queued work back once a run is done, and start the back-off again")
  func takesQueuedWorkBack() async throws {
    // Given - a retry pending
    let outcome = OSAllocatedUnfairLock(initialState: TransferJobOutcome.retry)
    let worker = worker(FakeTransferJob { _, _ in outcome.withLock { $0 } })
    let retried = FakeBackgroundTask(Self.queued)
    worker.handle(retried)
    #expect(await waitUntil { retried.completions == [false] })
    #expect(tasks.pending == [queuedAt(30)])

    // When - the queued work runs, and nothing is left
    outcome.withLock { $0 = .done }
    let done = FakeBackgroundTask(Self.queued)
    worker.handle(done)

    // Then - completed, and nothing pending
    #expect(await waitUntil { done.completions == [true] })
    #expect(tasks.pending == [])

    // When - a later run fails for now
    outcome.withLock { $0 = .retry }
    let later = FakeBackgroundTask(Self.queued)
    worker.handle(later)

    // Then - from 30 s again
    #expect(await waitUntil { later.completions == [false] })
    #expect(tasks.pending == [queuedAt(30)])
  }

  @Test("should run the queued work again and ask sooner when the system ends a run")
  func runsAgainWhenEnded() async throws {
    // Given - the queued work running
    let running = TestGate()
    let transferJob = FakeTransferJob { _, _ in
      running.open()
      try await awaitCancellation()
    }
    let task = FakeBackgroundTask(Self.queued)
    worker(transferJob).handle(task)
    try await running.wait()

    // When - the system is about to end it
    task.expire()

    // Then - stopped, the queued work submitted to run as soon as it can, and the next
    // connection or foregrounding asks again
    #expect(await waitUntil { task.completions == [false] })
    #expect(tasks.pending == [.queued(identifier: Self.queued, earliestBegin: nil)])
    #expect(manager.rescheduled == 1)
  }

  @Test("should run again when the background time of the run in this process runs out")
  func runsAgainWhenTimeRunsOut() async throws {
    // Given - the run in this process holding its time
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let transferJob = FakeTransferJob { _, startForeground in
      try await startForeground(.prepare)
      do {
        try await awaitCancellation()
      } catch {
        cancelled.withLock { $0 = true }
        throw error
      }
    }
    worker(transferJob).startInProcess()
    #expect(await waitUntil { time.holding == 1 })

    // When
    time.expire()

    // Then
    #expect(await waitUntil { cancelled.withLock { $0 } })
    #expect(tasks.pending == [.queued(identifier: Self.queued, earliestBegin: nil)])
    #expect(manager.rescheduled == 1)
  }

  @Test("should stop the run in this process at the lock, ending its time")
  func stopsAtLock() async throws {
    // Given
    let transferJob = FakeTransferJob { _, startForeground in
      try await startForeground(.prepare)
      try await awaitCancellation()
    }
    let worker = worker(transferJob)
    worker.startInProcess()
    #expect(await waitUntil { time.holding == 1 })

    // When
    worker.stopInProcess()

    // Then - what is stored resumes it after the PIN
    #expect(await waitUntil { time.ended == 1 })
    #expect(tasks.pending == [])
    #expect(manager.rescheduled == 0)
  }

  // MARK: - the retries of iOS 26 and later

  @Test(
    "should re-run only the direction whose continued task asked for the retry, and never prepare there"
  )
  func retriesOneDirection() async throws {
    // Given - iOS 26: each continued task's retry waiting out its back-off
    let transferJob = Self.job(.done)
    let worker = worker(transferJob, continuedProcessing: true)
    worker.scheduleRetry(of: .upload)
    worker.scheduleRetry(of: .download)
    #expect(tasks.pending == [queuedAt(30, Self.downloadRetry), queuedAt(30, Self.uploadRetry)])

    // When - the system runs each, and a queued work left from iOS 25
    let upload = FakeBackgroundTask(Self.uploadRetry)
    worker.handle(upload)
    #expect(await waitUntil { upload.completions == [true] })
    let download = FakeBackgroundTask(Self.downloadRetry)
    worker.handle(download)
    #expect(await waitUntil { download.completions == [true] })
    let leftover = FakeBackgroundTask(Self.queued)
    worker.handle(leftover)
    #expect(await waitUntil { leftover.completions == [true] })

    // Then - one direction each, as the same single-direction job; no transcode in any of them
    #expect(transferJob.runs == [[.upload], [.download], [.upload, .download]])
    #expect(transferJob.runs.allSatisfy { !$0.contains(.prepare) })
    #expect(tasks.pending == [])
  }

  @Test("should run every phase as the queued work below iOS 26")
  func queuedWorkRunsEveryPhase() async throws {
    // Given
    let transferJob = Self.job(.done)
    let task = FakeBackgroundTask(Self.queued)

    // When
    worker(transferJob).handle(task)

    // Then
    #expect(await waitUntil { task.completions == [true] })
    #expect(transferJob.runs == [Set(TransferPhase.allCases)])
  }

  @Test("should keep the back-off of each direction apart from the other's and the worker's")
  func backsOffPerDirection() async throws {
    // Given - the upload's retry failing for now twice, as its own processing task
    let worker = worker(Self.job(.retry), continuedProcessing: true)
    worker.scheduleRetry(of: .upload)
    let retried = FakeBackgroundTask(Self.uploadRetry)
    worker.handle(retried)
    #expect(await waitUntil { retried.completions == [false] })
    #expect(tasks.pending == [queuedAt(60, Self.uploadRetry)])

    // When - the download's continued task fails for now
    worker.scheduleRetry(of: .download)

    // Then - from 30 s, the upload's left as it was
    #expect(tasks.pending == [queuedAt(30, Self.downloadRetry), queuedAt(60, Self.uploadRetry)])
  }

  @Test(
    "should start a direction's back-off again once a run of it ends other than with a retry, hours apart or not"
  )
  func resetsBackOffAfterAnyRun() async throws {
    // Given - two retries in a row of the upload
    let outcome = OSAllocatedUnfairLock(initialState: TransferJobOutcome.retry)
    let worker = worker(
      FakeTransferJob { _, _ in outcome.withLock { $0 } }, continuedProcessing: true)
    worker.scheduleRetry(of: .upload)
    worker.scheduleRetry(of: .upload)
    #expect(tasks.pending == [queuedAt(60, Self.uploadRetry)])

    // When - its continued task then ends without a retry
    worker.retriesEnded(of: .upload)

    // Then - its retry is taken back, and the next failure backs off from 30 s
    #expect(tasks.pending == [])
    worker.scheduleRetry(of: .upload)
    #expect(tasks.pending == [queuedAt(30, Self.uploadRetry)])

    // When - the retry's own run ends without one
    outcome.withLock { $0 = .waiting }
    let waiting = FakeBackgroundTask(Self.uploadRetry)
    worker.handle(waiting)
    #expect(await waitUntil { waiting.completions == [true] })

    // Then - from 30 s again too
    #expect(tasks.pending == [])
    worker.scheduleRetry(of: .upload)
    #expect(tasks.pending == [queuedAt(30, Self.uploadRetry)])
  }

  @Test("should run a direction's retry again under its own identifier when the system ends it")
  func runsRetryAgainWhenEnded() async throws {
    // Given - the download's retry running
    let running = TestGate()
    let transferJob = FakeTransferJob { _, _ in
      running.open()
      try await awaitCancellation()
    }
    let task = FakeBackgroundTask(Self.downloadRetry)
    worker(transferJob, continuedProcessing: true).handle(task)
    try await running.wait()

    // When
    task.expire()

    // Then - the same direction, as soon as it can
    #expect(await waitUntil { task.completions == [false] })
    #expect(tasks.pending == [.queued(identifier: Self.downloadRetry, earliestBegin: nil)])
    #expect(transferJob.runs == [[.download]])
  }
}
