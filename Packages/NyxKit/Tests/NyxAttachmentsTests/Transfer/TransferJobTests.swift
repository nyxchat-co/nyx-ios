import FeatureLock
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `TransferJob`, the body the worker, the upload and download tasks and the preparation share
/// (`docs/protocols/attachments.md`, "On the device"): the session check before anything else, the
/// start of the background time through its seam, and what each pass result tells the platform. A
/// refused start is iOS giving no background task time (`TransferForegroundRefused`), Android's
/// `ForegroundServiceStartNotAllowedException` from the background on API 31 to 33; the seam throws
/// it. The port of nyx-android's `TransferJobTest`, case for case.
@Suite(.timeLimit(.minutes(1)))
final class TransferJobTests: Sendable {
  let resolved = Timeline()
  let manager = FakeJobHandOff()
  let foregroundStarts = OSAllocatedUnfairLock(initialState: [TransferPhase]())
  /// The runner every job of a test runs its passes on.
  let runner = FakePassRunner(.done)
  /// What the store says is left; nothing unless a test sets it.
  let reading = FakeWorkReading()

  private func job(
    usable: Bool, result: TransferPassResult = .done, runner: FakePassRunner? = nil
  ) -> TransferJob {
    let session = FakeSessionUsable()
    session.usable = usable
    let runner = runner ?? FakePassRunner(result)
    return job(session: session, runner: runner)
  }

  private func job(session: FakeSessionUsable, runner: FakePassRunner) -> TransferJob {
    let resolved = resolved
    let manager = manager
    let reading = reading
    return TransferJob(
      session: session,
      runner: {
        resolved.record("TransferRunner")
        return runner
      },
      manager: {
        resolved.record("TransferManager")
        return manager
      },
      store: {
        resolved.record("TransferStore")
        return reading
      })
  }

  /// A job whose pass throws a storage failure.
  private func throwingJob() -> TransferJob {
    TransferJob(
      session: FakeSessionUsable(),
      runner: { ThrowingPass() },
      manager: { [manager] in manager },
      store: { [reading] in reading })
  }

  private func recordStart() -> @Sendable (TransferPhase) async throws -> Void {
    let foregroundStarts = foregroundStarts
    return { phase in foregroundStarts.withLock { $0.append(phase) } }
  }

  @Test("should end at once, building nothing and showing nothing, without a usable session")
  func endsWithoutSession() async throws {
    // When
    let outcome = try await job(usable: false).run([.upload], startForeground: recordStart())

    // Then
    #expect(outcome == .noSession)
    #expect(resolved.events == [])
    #expect(foregroundStarts.withLock { $0 } == [])
  }

  @Test("should end in a process nobody unlocked, by the app lock's own check")
  func endsInLockedProcess() async throws {
    // Given - a cold process the system started for a job: no PIN, so no session
    let appLock = AppLockObserver(
      authenticationStateManager: SocketSessionFakes().authStateManager,
      navigateToLogin: {}, parkScreens: {}, resumeParked: {},
      getAppLockTimeoutUseCase: GetAppLockTimeoutUseCase(
        securityRepository: FakeSecurityRepository()),
      receipts: RecordingDeliveredReceiptQueue(), workHold: BackupWorkHold(),
      answeredCallHold: BackupWorkHold())
    let job = TransferJob(
      session: appLock,
      runner: { [runner] in runner },
      manager: { () throws -> any TransferJobHandOff in throw TestFailure("built the manager") },
      store: { () throws -> any TransferWorkReading in throw TestFailure("built the store") })

    // When / Then - the runner is built only to withdraw the announced preparation
    #expect(try await job.run([.prepare, .upload], startForeground: recordStart()) == .noSession)
    #expect(foregroundStarts.withLock { $0 } == [])
    #expect(runner.withdrawn == 1)
  }

  @Test(
    "should checkpoint and wait for the next foregrounding when the foreground start is refused")
  func checkpointsWhenRefused() async throws {
    // Given
    let job = job(usable: true)

    // When - no background task time left to the app
    let outcome = try await job.run([.prepare, .upload]) { _ in
      throw TransferForegroundRefused()
    }

    // Then - no pass ran; the manager reschedules at the next foregrounding
    #expect(outcome == .foregroundRefused)
    #expect(resolved.events == ["TransferManager"])
    #expect(manager.rescheduled == 1)
  }

  @Test("should put the notification of the first phase up before the pass")
  func showsFirstPhase() async throws {
    // When
    _ = try await job(usable: true).run([.prepare, .upload], startForeground: recordStart())

    // Then
    #expect(foregroundStarts.withLock { $0.first } == .prepare)
  }

  @Test("should tell the platform what each pass came to")
  func mapsEachResult() async throws {
    #expect(try await job(usable: true, result: .done).run([.upload]) { _ in } == .done)
    #expect(
      try await job(usable: true, result: .retry(afterMs: 30_000)).run([.upload]) { _ in }
        == .retry)
    #expect(try await job(usable: true, result: .stopped).run([.upload]) { _ in } == .stopped)
    #expect(try await job(usable: true, result: .noSession).run([.upload]) { _ in } == .noSession)
    #expect(manager.rescheduled == 0)

    // A wait for a socket ends the job and leaves the reschedule to the next connection
    #expect(
      try await job(usable: true, result: .waitForConnection).run([.upload]) { _ in } == .waiting)
    #expect(manager.rescheduled == 1)
  }

  @Test("should hand what a preparation prepared to the upload once its pass ends")
  func handsPreparedToUpload() async throws {
    // When - PrepareService's pass, done or backing off
    _ = try await job(usable: true, result: .done).run([.prepare]) { _ in }
    _ = try await job(usable: true, result: .retry(afterMs: 5_000)).run([.prepare]) { _ in }

    // Then
    #expect(manager.handedOff == 2)
  }

  @Test(
    "should hand nothing over after an upload pass, a stopped preparation or one with no session")
  func handsNothingOver() async throws {
    // When
    _ = try await job(usable: true, result: .done).run([.upload]) { _ in }
    _ = try await job(usable: true, result: .done).run([.prepare, .upload]) { _ in }
    _ = try await job(usable: true, result: .stopped).run([.prepare]) { _ in }
    _ = try await job(usable: true, result: .noSession).run([.prepare]) { _ in }

    // Then - the upload pass sends what it uploads itself; a lock or a logout reschedules after
    // the PIN
    #expect(manager.handedOff == 0)
  }

  @Test("should arm the next connection when an upload pass ends done with an item still to upload")
  func armsAfterDoneWithUploadable() async throws {
    // Given
    reading.leaveUploadable()

    // When
    _ = try await job(usable: true, result: .done).run([.upload]) { _ in }

    // Then - nothing else re-arms it, so it would sit until a new send
    #expect(manager.rescheduled == 1)
    #expect(manager.rescheduledOnEvent == 0)
  }

  @Test("should not arm anything when a done pass leaves only a descriptor to send")
  func armsNothingForADescriptor() async throws {
    // Given - the message waits for its recipient's session
    reading.leaveDescriptor()

    // When
    _ = try await job(usable: true, result: .done).run([.upload]) { _ in }

    // Then - each pass would find the same, and the session's arrival sends it
    #expect(manager.rescheduled == 0)
    #expect(manager.rescheduledOnEvent == 0)
  }

  @Test("should arm the manager once when a pass ends waiting for a socket, whatever is left")
  func armsOnceAfterWaiting() async throws {
    // Given - an item still uploadable, as it is while the descriptor waits
    reading.leaveUploadable()

    // When
    let outcome = try await job(usable: true, result: .waitForConnection).run([.upload]) { _ in }

    // Then - the manager's watchdog wakes on this one call
    #expect(outcome == .waiting)
    #expect(manager.rescheduled == 1)
    #expect(manager.rescheduledOnEvent == 0)
    #expect(manager.handedOff == 0)
  }

  @Test(
    "should arm the next connection only, not the watchdog, when a pass that threw leaves an item uploadable"
  )
  func armsAfterThrownPass() async throws {
    // Given
    reading.leaveUploadable()

    // When
    let outcome = try await throwingJob().run([.upload]) { _ in }

    // Then - the platform runs a retry again after its back-off
    #expect(outcome == .retry)
    #expect(manager.rescheduledOnEvent == 1)
    #expect(manager.rescheduled == 0)
  }

  @Test(
    "should arm the next connection only, not the watchdog, when an upload pass backs off with an item uploadable"
  )
  func armsAfterRetry() async throws {
    // Given
    reading.leaveUploadable()

    // When
    _ = try await job(usable: true, result: .retry(afterMs: 30_000)).run([.upload]) { _ in }

    // Then
    #expect(manager.rescheduledOnEvent == 1)
    #expect(manager.rescheduled == 0)
  }

  @Test("should not arm anything when nothing is uploadable or the pass has no upload")
  func armsNothingWhenNothingUploadable() async throws {
    // When - nothing left, then an item left to a pass that only downloads
    _ = try await job(usable: true, result: .done).run([.upload]) { _ in }
    _ = try await job(usable: true, result: .retry(afterMs: 0)).run([.upload]) { _ in }
    reading.leaveUploadable()
    _ = try await job(usable: true, result: .done).run([.download]) { _ in }

    // Then
    #expect(manager.rescheduled == 0)
    #expect(manager.rescheduledOnEvent == 0)
  }

  @Test("should not arm anything when the store cannot be read, and go on with the result")
  func armsNothingWhenStoreFails() async throws {
    // Given
    reading.fail(with: TestFailure("storage"))

    // When
    let outcome = try await job(usable: true, result: .done).run([.upload]) { _ in }

    // Then
    #expect(outcome == .done)
    #expect(manager.rescheduled == 0)
    #expect(manager.rescheduledOnEvent == 0)
    #expect(reading.reads == 1)
  }

  @Test("should withdraw the announced preparation when the session is unusable")
  func withdrawsPreparationWithoutSession() async throws {
    // Given
    let runner = FakePassRunner(.done)

    // When
    _ = try await job(usable: false, runner: runner).run([.prepare]) { _ in }

    // Then - the counter an upload pass waits on does not leak
    #expect(runner.withdrawn == 1)
    #expect(runner.passes == 0)
  }

  @Test("should leave the announcement to PrepareService when the foreground start is refused")
  func leavesAnnouncementWhenRefused() async throws {
    // Given
    let runner = FakePassRunner(.done)

    // When
    _ = try await job(usable: true, runner: runner).run([.prepare]) { _ in
      throw TransferForegroundRefused()
    }

    // Then
    #expect(runner.withdrawn == 0)
  }

  @Test("should withdraw no preparation for an upload-only job without a session")
  func withdrawsNoneForUploadOnly() async throws {
    // Given
    let runner = FakePassRunner(.done)

    // When
    _ = try await job(usable: false, runner: runner).run([.upload]) { _ in }

    // Then - the runner is not even built
    #expect(runner.withdrawn == 0)
    #expect(resolved.events == [])
  }

  @Test("should not arm anything after a stopped or session-less pass even with an item uploadable")
  func armsNothingAfterStoppedOrNoSession() async throws {
    // Given
    reading.leaveUploadable()

    // When
    _ = try await job(usable: true, result: .stopped).run([.upload]) { _ in }
    _ = try await job(usable: true, result: .noSession).run([.upload]) { _ in }

    // Then
    #expect(manager.rescheduled == 0)
    #expect(manager.rescheduledOnEvent == 0)
  }

  @Test("should not arm anything when the session ended between the pass and the check")
  func armsNothingWhenSessionEndedAfterPass() async throws {
    // Given - usable for the job's start, locked once the pass is over
    reading.leaveUploadable()
    let session = FakeSessionUsable()
    session.usableAfter(checks: 1)

    // When
    _ = try await job(session: session, runner: FakePassRunner(.done)).run([.upload]) { _ in }

    // Then - `stopForLock` already ran; a re-armed `waiting` would outlive it
    #expect(manager.rescheduled == 0)
    #expect(manager.rescheduledOnEvent == 0)
    #expect(reading.reads == 0)
  }
}

/// A pass that throws a storage failure.
private struct ThrowingPass: TransferPassRunning {
  func run(
    _ phases: Set<TransferPhase>,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferPassResult {
    throw TestFailure("storage")
  }

  func preparationNotStarted() {}
}
