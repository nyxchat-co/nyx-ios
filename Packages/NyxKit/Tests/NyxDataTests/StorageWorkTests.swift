import Foundation
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxDomain

/// The auto-delete on `BGTaskScheduler`: what `BackgroundStorageWorkScheduler` submits and
/// cancels as the setting changes, and what the launch handler `AutoDeleteWorker` does when the
/// system runs the task. nyx-android's `WorkManagerStorageScheduler` and `AutoDeleteWorker` have no
/// test of their own; these cases are iOS's, and `docs/parity.md` (Storage) names them.
@Suite(.timeLimit(.minutes(1)))
final class StorageWorkTests: Sendable {
  private static let identifier = BackgroundStorageWorkScheduler.autoDeleteTaskIdentifier
  private static let day: TimeInterval = 24 * 60 * 60
  private static let hour: TimeInterval = 60 * 60
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private let settings = InMemoryStorageSettings()
  private let tasks = FakeStorageTasks()
  private let clock = FixedClock(now: 1_800_000_000_000)
  private let planner = CountingReminderPlanner()

  private func scheduler() -> BackgroundStorageWorkScheduler {
    let start = start
    return BackgroundStorageWorkScheduler(
      settings: settings, reminder: planner, tasks: tasks, now: { start })
  }

  private func worker(
    _ repository: FakeStorageRepository, usable: Bool = true, built: BuiltFlag = BuiltFlag()
  ) -> AutoDeleteWorker {
    let session = FakeSessionUsable()
    session.usable = usable
    let settings = settings
    let clock = clock
    let job = AutoDeleteJob(session: session) {
      built.set()
      return RunAutoDeleteUseCase(settings: settings, repository: repository, clock: clock)
    }
    return AutoDeleteWorker(job: { job }, scheduler: scheduler(), log: NyxLog(.settings))
  }

  // MARK: - The schedule

  @Test(
    "should submit the daily task for a day from now when auto-delete is turned on, keeping one pending"
  )
  func submitsWhenOn() {
    // Given
    settings.autoDelete = .days90

    // When
    scheduler().refresh()

    // Then
    #expect(
      tasks.calls == [
        .submitUnlessPending(Self.identifier, start.addingTimeInterval(Self.day))
      ])
  }

  @Test("should cancel the daily task when auto-delete is turned off")
  func cancelsWhenOff() {
    // When
    scheduler().refresh()

    // Then
    #expect(tasks.calls == [.cancel(Self.identifier)])
  }

  @Test("should take the pending daily task back once the wipe cleared the settings")
  func cancelsAfterTheSettingsAreCleared() throws {
    // Given - auto-delete on, in the preferences file the wipe clears
    let suite = "StorageWorkTests-\(UUID().uuidString)"
    let preferences = StoragePreferences(defaults: try #require(UserDefaults(suiteName: suite)))
    preferences.setAutoDeletePeriod(.days30)
    let start = start
    let scheduler = BackgroundStorageWorkScheduler(
      settings: preferences, reminder: planner, tasks: tasks, now: { start })
    scheduler.refresh()

    // When
    preferences.clear()
    scheduler.refresh()

    // Then
    #expect(
      tasks.calls == [
        .submitUnlessPending(Self.identifier, start.addingTimeInterval(Self.day)),
        .cancel(Self.identifier),
      ])
  }

  @Test("should plan the backup reminder again on every refresh, with auto-delete on or off")
  func plansTheReminder() {
    // When - off
    scheduler().refresh()

    // Then
    #expect(planner.replans == 1)

    // When - on
    settings.autoDelete = .days30
    scheduler().refresh()

    // Then
    #expect(planner.replans == 2)
  }

  @Test("should plan the reminder from the settings the wipe cleared, which have no count")
  func plansTheReminderAfterTheWipe() async throws {
    // Given - a reminder counting, in the preferences file the wipe clears
    let suite = "StorageWorkTests-\(UUID().uuidString)"
    let preferences = StoragePreferences(defaults: try #require(UserDefaults(suiteName: suite)))
    preferences.setStartedAt(clock.now)
    let notifier = RecordingReminderNotifier()
    let planner = BackupReminderPlanner(
      plan: RunBackupReminderUseCase(settings: preferences, clock: clock, notifier: notifier))
    let start = start
    let scheduler = BackgroundStorageWorkScheduler(
      settings: preferences, reminder: planner, tasks: tasks, now: { start })
    scheduler.refresh()
    await planner.idle()
    #expect(notifier.shown.count == 1)

    // When
    preferences.clear()
    scheduler.refresh()
    await planner.idle()

    // Then - the reminder that was set is taken back
    #expect(notifier.cancels == 1)
    #expect(notifier.shown.count == 1)
  }

  @Test("should name the task as the app's Info.plist and the delegate do")
  func taskIdentifier() {
    #expect(Self.identifier == "com.nyx.nyxchat.storage.autodelete")
  }

  // MARK: - The run

  @Test("should delete, submit the next day's task and report done when the pass ends")
  func runsToTheEnd() async {
    // Given
    settings.autoDelete = .days90
    let repository = FakeStorageRepository()
    let task = FakeStorageTask()

    // When
    worker(repository).handle(task)

    // Then
    #expect(await waitUntil { task.completions == [true] })
    #expect(repository.autoDeleteCutoffs.count == 1)
    #expect(tasks.submitted == [Submission(Self.identifier, start.addingTimeInterval(Self.day))])
  }

  @Test("should touch nothing and still submit the next task when there is no session")
  func noSession() async {
    // Given
    settings.autoDelete = .days90
    let repository = FakeStorageRepository()
    let built = BuiltFlag()
    let task = FakeStorageTask()

    // When
    worker(repository, usable: false, built: built).handle(task)

    // Then - the task found the phone locked: nothing built, nothing deleted, tried again tomorrow
    #expect(await waitUntil { task.completions == [true] })
    #expect(!built.isSet)
    #expect(repository.autoDeleteCutoffs == [])
    #expect(tasks.submitted == [Submission(Self.identifier, start.addingTimeInterval(Self.day))])
  }

  @Test("should submit no further task and report done when the setting is off")
  func off() async {
    // Given
    let task = FakeStorageTask()

    // When
    worker(FakeStorageRepository()).handle(task)

    // Then
    #expect(await waitUntil { task.completions == [true] })
    #expect(tasks.submitted == [])
    #expect(tasks.cancelled == [Self.identifier])
  }

  @Test("should submit the task again in an hour and report not done when the pass fails")
  func failingPass() async {
    // Given
    settings.autoDelete = .days90
    let repository = FakeStorageRepository()
    repository.failure = TestFailure("database closed")
    let task = FakeStorageTask()

    // When
    worker(repository).handle(task)

    // Then
    #expect(await waitUntil { task.completions == [false] })
    #expect(tasks.submitted == [Submission(Self.identifier, start.addingTimeInterval(Self.hour))])
    #expect(settings.lastAutoDelete == nil)
  }

  @Test("should stop the pass when the system ends the task, and submit it again in an hour")
  func expiry() async {
    // Given - a pass held until it is cancelled
    settings.autoDelete = .days90
    let repository = FakeStorageRepository()
    repository.holdAutoDelete()
    let task = FakeStorageTask()
    worker(repository).handle(task)
    #expect(await waitUntil { repository.autoDeleteStarted })

    // When - the system is about to end the task
    task.expire()

    // Then - the pass was cancelled, so it counts as no run
    #expect(await waitUntil { task.completions == [false] })
    #expect(tasks.submitted == [Submission(Self.identifier, start.addingTimeInterval(Self.hour))])
    #expect(settings.lastAutoDelete == nil)
  }

  @Test("should end a second launch at once while a run holds the work")
  func secondLaunch() async {
    // Given
    settings.autoDelete = .days90
    let repository = FakeStorageRepository()
    repository.holdAutoDelete()
    let worker = worker(repository)
    let first = FakeStorageTask()
    worker.handle(first)
    #expect(await waitUntil { repository.autoDeleteStarted })

    // When
    let second = FakeStorageTask()
    worker.handle(second)

    // Then
    #expect(second.completions == [false])
    #expect(first.completions == [])

    // When - the first ends
    first.expire()
    #expect(await waitUntil { first.completions == [false] })
  }

  @Test("should run from a queue of the system's, off the main actor")
  func runsOffTheMainActor() async {
    // Given
    settings.autoDelete = .days90
    let repository = FakeStorageRepository()
    let worker = worker(repository)
    let task = FakeStorageTask()

    // When - the system launches the task on a queue of its own
    await Task.detached { worker.handle(task) }.value

    // Then
    #expect(await waitUntil { task.completions == [true] })
  }
}

/// A submission of the daily task.
private struct Submission: Equatable {
  let identifier: String
  let earliestBegin: Date

  init(_ identifier: String, _ earliestBegin: Date) {
    self.identifier = identifier
    self.earliestBegin = earliestBegin
  }
}

/// `StorageTaskSubmitting` that records what it was asked.
private final class FakeStorageTasks: StorageTaskSubmitting {
  enum Call: Equatable {
    case submit(String, Date)
    case submitUnlessPending(String, Date)
    case cancel(String)
  }

  private let recorded = OSAllocatedUnfairLock(initialState: [Call]())

  var calls: [Call] { recorded.withLock { $0 } }

  /// What was submitted in place of the pending task, in order.
  var submitted: [Submission] {
    calls.compactMap {
      if case .submit(let identifier, let date) = $0 { Submission(identifier, date) } else { nil }
    }
  }

  var cancelled: [String] {
    calls.compactMap { if case .cancel(let identifier) = $0 { identifier } else { nil } }
  }

  func submit(identifier: String, earliestBegin: Date) throws {
    recorded.withLock { $0.append(.submit(identifier, earliestBegin)) }
  }

  func submitUnlessPending(identifier: String, earliestBegin: Date) {
    recorded.withLock { $0.append(.submitUnlessPending(identifier, earliestBegin)) }
  }

  func cancel(identifier: String) {
    recorded.withLock { $0.append(.cancel(identifier)) }
  }
}

/// A task the system launched: records its completions and runs the expiry handler when told.
private final class FakeStorageTask: StorageBackgroundTask {
  private struct State {
    var completions: [Bool] = []
    var expiry: (@Sendable () -> Void)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var completions: [Bool] { state.withLock { $0.completions } }

  func onExpiry(_ handler: @escaping @Sendable () -> Void) {
    state.withLock { $0.expiry = handler }
  }

  func complete(success: Bool) {
    state.withLock { $0.completions.append(success) }
  }

  /// The system is about to end the task.
  func expire() {
    let handler = state.withLock { $0.expiry }
    handler?()
  }
}
