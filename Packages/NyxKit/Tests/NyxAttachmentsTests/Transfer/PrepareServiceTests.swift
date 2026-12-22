import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `PrepareService` on iOS 26 and later (`docs/protocols/attachments.md`, "On the device"): each
/// start, while the app is visible, runs one prepare pass in background task time, which every pass
/// shares and the last one ends; a start the system gives no time releases the preparation it
/// announced; the time running out stops its passes, and no other pass of the runner, and arms the
/// reschedule at the next connection or foregrounding; and the lock stops its passes.
///
/// nyx-android's `PrepareServiceTest` checks the foreground service type a transcode runs under,
/// which iOS has no counterpart of: background task time has no type (`docs/parity.md`). These
/// cases are iOS's own, over fakes of the background time and of the job.
@Suite(.timeLimit(.minutes(1)))
final class PrepareServiceTests: Sendable {
  let time = FakeBackgroundTime()
  let runner = FakePreparationControl()
  let manager = FakeJobHandOff()
  let visible = OSAllocatedUnfairLock(initialState: true)
  let clock = TestClock()

  private func service(_ transferJob: FakeTransferJob) -> PrepareService {
    let runner = runner
    let manager = manager
    let visible = visible
    return PrepareService(
      transferJob: { transferJob }, transferRunner: { runner }, manager: { manager }, time: time,
      visible: { visible.withLock { $0 } }, clock: clock)
  }

  @Test("should refuse a start while the app is not visible")
  func refusesInBackground() async throws {
    // Given
    visible.withLock { $0 = false }
    let transferJob = FakeTransferJob()

    // When / Then - the scheduler reports it, and the next foregrounding starts it
    #expect(!service(transferJob).start())
    #expect(time.begins == 0)
    #expect(transferJob.runs == [])
    #expect(runner.notStarted == 0)
  }

  @Test("should run each start's prepare pass in one span of background time, ended with the last")
  func sharesBackgroundTime() async throws {
    // Given - passes held until the test lets them end
    let gate = TestGate()
    let transferJob = FakeTransferJob { _, _ in
      try await gate.wait()
      return .done
    }
    let service = service(transferJob)

    // When - a send, then another while the first pass runs
    #expect(service.start())
    #expect(await waitUntil { transferJob.runs.count == 1 })
    #expect(service.start())
    #expect(await waitUntil { transferJob.runs.count == 2 })

    // Then - prepare passes only, under one grant
    #expect(transferJob.runs == [[.prepare], [.prepare]])
    #expect(time.begins == 1)
    #expect(time.holding == 1)

    // When - both end
    gate.open()

    // Then - the time ends with the last of them
    #expect(await waitUntil { time.ended == 1 })
    #expect(time.holding == 0)
  }

  @Test("should release the announced preparation when the system gives no background time")
  func releasesPreparationWithoutTime() async throws {
    // Given - no background task time left to the app
    time.granting = false
    let transferJob = FakeTransferJob()

    // When
    #expect(service(transferJob).start())

    // Then - no pass ran, an upload pass no longer waits for one, and nothing else asks again:
    // the next connection or foregrounding must
    #expect(await waitUntil { runner.notStarted == 1 })
    #expect(await waitUntil { manager.rescheduled == 1 })
    #expect(transferJob.runs == [])
  }

  @Test("should run a pass that ended backing off again itself, until the runner gives the item up")
  func rerunsARetryItself() async throws {
    // Given - a pass over a pick the provider cannot read: it ends wanting another try, twice,
    // and the third finds the item failed for good
    let answers = OSAllocatedUnfairLock(initialState: [TransferJobOutcome.retry, .retry, .done])
    let transferJob = FakeTransferJob { _, _ in answers.withLock { $0.removeFirst() } }

    // When
    #expect(service(transferJob).start())
    for pass in 1...2 {
      #expect(await waitUntil { transferJob.runs.count == pass })
      #expect(await clock.waitForSleepers(1))
      clock.advance(by: PrepareService.rerunDelay)
    }

    // Then - no connection or foregrounding was needed, and nothing is left to ask for
    #expect(await waitUntil { time.ended == 1 })
    #expect(transferJob.runs.count == 3)
    #expect(manager.rescheduled == 0)
  }

  @Test("should ask the next connection or foregrounding to run a pass that stays backing off")
  func reschedulesAfterRetries() async throws {
    // Given - a pass that always ends wanting another try
    let transferJob = FakeTransferJob { _, _ in .retry }

    // When - every rerun the runner counts as a stall has run
    #expect(service(transferJob).start())
    for pass in 1..<TransferRunner.maxStalledPasses {
      #expect(await waitUntil { transferJob.runs.count == pass })
      #expect(await clock.waitForSleepers(1))
      clock.advance(by: PrepareService.rerunDelay)
    }

    // Then - there is no platform back-off beyond them: the next connection or foregrounding
    #expect(await waitUntil { time.ended == 1 })
    #expect(transferJob.runs.count == TransferRunner.maxStalledPasses)
    #expect(manager.rescheduled == 1)
  }

  @Test("should stop the reruns of a pass when the lock stops the service")
  func lockStopsTheReruns() async throws {
    let transferJob = FakeTransferJob { _, _ in .retry }
    let service = service(transferJob)
    #expect(service.start())
    #expect(await clock.waitForSleepers(1))

    service.stop()

    #expect(await waitUntil { time.ended == 1 })
    #expect(transferJob.runs.count == 1)
    #expect(manager.rescheduled == 0)
  }

  @Test("should reschedule nothing after a pass that ended done, stopped or without a session")
  func reschedulesNothingAfterOtherOutcomes() async throws {
    // Given
    let outcomes: [TransferJobOutcome] = [.done, .stopped, .noSession]
    for outcome in outcomes {
      let transferJob = FakeTransferJob { _, _ in outcome }

      // When
      #expect(service(transferJob).start())
    }

    // Then
    #expect(await waitUntil { time.ended == outcomes.count })
    #expect(manager.rescheduled == 0)
  }

  @Test(
    "should stop its passes when the background time runs out, and reschedule at the next connection or foregrounding"
  )
  func stopsWhenTimeRunsOut() async throws {
    // Given - a pass in flight
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let transferJob = FakeTransferJob { _, _ in
      do {
        try await awaitCancellation()
      } catch {
        cancelled.withLock { $0 = true }
        throw error
      }
    }
    let service = service(transferJob)
    #expect(service.start())
    #expect(await waitUntil { transferJob.runs.count == 1 })

    // When - the system is about to end the time
    time.expire()

    // Then - its passes in flight stop, and the next connection or foregrounding reschedules
    // what they left, since the upload pass may have ended waiting for them
    #expect(await waitUntil { cancelled.withLock { $0 } })
    #expect(manager.rescheduled == 1)
    #expect(time.expired == 1)
    #expect(time.ended == 0)
    #expect(runner.notStarted == 0)
  }

  @Test("should stop every pass at the lock and end the background time")
  func stopsAtLock() async throws {
    // Given - a pass in flight
    let transferJob = FakeTransferJob { _, _ in try await awaitCancellation() }
    let service = service(transferJob)
    #expect(service.start())
    #expect(await waitUntil { transferJob.runs.count == 1 })

    // When
    service.stop()

    // Then - the PIN reschedules what is stored, not the next connection or foregrounding
    #expect(await waitUntil { time.ended == 1 })
    #expect(time.holding == 0)
    #expect(manager.rescheduled == 0)
  }
}
