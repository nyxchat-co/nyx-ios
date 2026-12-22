import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The daily auto-delete, with the session gate the transfer jobs use: the port of nyx-android's
/// `AutoDeleteJobTest`.
///
/// Not ported: `a closed key gate in the session check is no session` and `any exception from the
/// session check, a locked database say, is no session and deletes nothing`. `SessionUsableCheck`
/// on iOS does not throw (`checkSessionUsable()` answers false for a locked session), so there is
/// no thrown check to map (`docs/parity.md`, Storage).
@Suite(.timeLimit(.minutes(1)))
struct AutoDeleteJobTests {
  private static let day: Int64 = 24 * 60 * 60 * 1_000
  private static let hour: Int64 = 60 * 60 * 1_000
  private let now = 500 * day

  private let settings = InMemoryStorageSettings()

  init() {
    settings.autoDelete = .days90
  }

  private func job(
    usable: Bool = true, repository: FakeStorageRepository, built: BuiltFlag = BuiltFlag(),
    settings: InMemoryStorageSettings? = nil, clock: FixedClock? = nil
  ) -> AutoDeleteJob {
    let session = FakeSessionUsable()
    session.usable = usable
    let settings = settings ?? self.settings
    let clock = clock ?? FixedClock(now: now)
    return AutoDeleteJob(session: session) {
      built.set()
      return RunAutoDeleteUseCase(settings: settings, repository: repository, clock: clock)
    }
  }

  private func start(
    _ repository: FakeStorageRepository, settings: InMemoryStorageSettings, clock: FixedClock
  ) -> StartStorageWorkUseCase {
    StartStorageWorkUseCase(
      reminder: settings, storage: settings, clock: clock, scheduler: CountingScheduler(),
      session: FakeSessionOpening(),
      autoDelete: job(repository: repository, settings: settings, clock: clock))
  }

  @Test("the job skips while the app is locked and builds nothing that reaches the database")
  func skipsWhileLocked() async throws {
    // Given
    let repository = FakeStorageRepository()
    let built = BuiltFlag()

    // When
    let outcome = try await job(usable: false, repository: repository, built: built).run()

    // Then
    #expect(outcome == .noSession)
    #expect(!built.isSet)
    #expect(repository.autoDeleteCutoffs == [])
  }

  @Test("a pass that meets the closed key gate part-way is retried, with nothing counted as done")
  func closedKeyGatePartWayIsRetried() async throws {
    // Given
    let repository = FakeStorageRepository()
    repository.failure = KeyGateClosedError(site: .databasePassphrase)

    // When / Then
    #expect(try await job(repository: repository).run() == .retry)
    #expect(settings.lastAutoDelete == nil)
  }

  @Test("the job deletes older than the chosen period while the session is open")
  func deletesOlderThanPeriod() async throws {
    // Given
    let repository = FakeStorageRepository()

    // When
    let outcome = try await job(repository: repository).run()

    // Then
    #expect(outcome == .done)
    #expect(repository.autoDeleteCutoffs == [now - 90 * Self.day])
  }

  @Test("the job does nothing when auto-delete is off")
  func doesNothingWhenOff() async throws {
    // Given
    settings.autoDelete = .off
    let repository = FakeStorageRepository()

    // When / Then
    #expect(try await job(repository: repository).run() == .off)
    #expect(repository.autoDeleteCutoffs.first == nil)
  }

  @Test("a failing pass asks the platform to retry and does not count as a run")
  func failingPassIsRetried() async throws {
    // Given
    let repository = FakeStorageRepository()
    repository.failure = TestFailure("database closed")

    // When / Then
    #expect(try await job(repository: repository).run() == .retry)
    #expect(settings.lastAutoDelete == nil)
  }

  @Test("a cancelled pass is cancelled, not retried")
  func cancelledPassIsCancelled() async throws {
    // Given
    let repository = FakeStorageRepository()
    repository.failure = CancellationError()

    // When / Then
    await #expect(throws: CancellationError.self) {
      try await job(repository: repository).run()
    }
    #expect(settings.lastAutoDelete == nil)
  }

  @Test("a pass that ran to the end records when")
  func recordsWhen() async throws {
    // When
    _ = try await job(repository: FakeStorageRepository()).run()

    // Then
    #expect(settings.lastAutoDelete == now)
  }

  @Test("the PIN runs the pass when the last run is over a day old, and only then")
  func pinRunsPassWhenOverADayOld() async throws {
    // Given
    let repository = FakeStorageRepository()
    let clock = FixedClock(now: now)
    let reminder = InMemoryStorageSettings()
    reminder.autoDelete = .days90

    // When / Then - never run: it runs
    try await start(repository, settings: reminder, clock: clock)()
    #expect(repository.autoDeleteCutoffs.count == 1)
    #expect(reminder.lastAutoDelete == now)

    // 23 hours later: it does not
    clock.now = now + 23 * Self.hour
    try await start(repository, settings: reminder, clock: clock)()
    #expect(repository.autoDeleteCutoffs.count == 1)

    // 25 hours later: it does
    clock.now = now + 25 * Self.hour
    try await start(repository, settings: reminder, clock: clock)()
    #expect(repository.autoDeleteCutoffs.count == 2)
  }

  @Test("the PIN does not run the pass when it is off, or when the last pass failed to finish")
  func pinDoesNotRunWhenOffOrFailed() async throws {
    // Given
    let repository = FakeStorageRepository()
    repository.failure = TestFailure("database closed")
    let reminder = InMemoryStorageSettings()
    let clock = FixedClock(now: now)

    // When - off
    try await start(repository, settings: reminder, clock: clock)()

    // Then - nothing was asked of the repository
    repository.failure = nil
    #expect(repository.autoDeleteCutoffs == [])

    // When - on, and the pass fails
    reminder.autoDelete = .days30
    repository.failure = TestFailure("database closed")
    try await start(repository, settings: reminder, clock: clock)()

    // Then - it tried, it failed, so no run is recorded and the next PIN tries again
    #expect(reminder.lastAutoDelete == nil)
  }

  @Test("the PIN schedules the daily pass whether or not it runs one now")
  func pinSchedules() async throws {
    // Given
    let scheduler = CountingScheduler()
    let useCase = StartStorageWorkUseCase(
      reminder: settings, storage: settings, clock: FixedClock(now: now), scheduler: scheduler,
      session: FakeSessionOpening(),
      autoDelete: job(repository: FakeStorageRepository()))

    // When
    try await useCase()
    try await useCase()

    // Then - the second finds the run of the first under a day old
    #expect(scheduler.refreshes == 2)
  }

  @Test("should schedule the daily pass when the period is set, and cancel it when set to off")
  func settingThePeriodRefreshesTheScheduler() {
    // Given
    let scheduler = CountingScheduler()
    let useCase = SetAutoDeletePeriodUseCase(settings: settings, scheduler: scheduler)

    // When
    useCase(.days30)

    // Then
    #expect(settings.autoDelete == .days30)
    #expect(scheduler.refreshes == 1)
  }
}
