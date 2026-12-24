import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// The backup reminder: the port of nyx-android's `BackupReminderTest`, with the cases of what iOS
/// adds. Android's daily check shows the reminder; iOS sets the system's notification for the
/// first instant the policy asks for one, so the check's cases (`the check posts once...`) are
/// the plan's, over the same settings and the same notifier fake.
@Suite(.timeLimit(.minutes(1)))
struct BackupReminderTests {
  private static let day: Int64 = 24 * 60 * 60 * 1_000
  private static let start = 100 * day
  private let day = BackupReminderTests.day
  private let start = BackupReminderTests.start

  private func decide(
    now: Int64, interval: BackupReminderInterval = .monthly, lastBackupAt: Int64? = nil,
    startedAt: Int64? = BackupReminderTests.start, lastRemindedAt: Int64? = nil
  ) -> ReminderDecision {
    BackupReminderPolicy.decide(
      now: now, interval: interval, lastBackupAt: lastBackupAt, startedAt: startedAt,
      lastRemindedAt: lastRemindedAt)
  }

  private func nextDue(
    interval: BackupReminderInterval = .monthly, lastBackupAt: Int64? = nil,
    startedAt: Int64? = BackupReminderTests.start, lastRemindedAt: Int64? = nil
  ) -> Int64? {
    BackupReminderPolicy.nextDue(
      interval: interval, lastBackupAt: lastBackupAt, startedAt: startedAt,
      lastRemindedAt: lastRemindedAt)
  }

  // MARK: - The policy

  @Test("off never reminds")
  func offNeverReminds() {
    #expect(decide(now: start + 500 * day, interval: .off) == .nothing)
  }

  @Test("a monthly reminder waits 30 days from the start for a user who never backed up")
  func monthlyWaitsThirtyDays() {
    #expect(decide(now: start + 30 * day - 1) == .nothing)
    #expect(decide(now: start + 30 * day) == .neverBackedUp)
  }

  @Test("a weekly reminder waits 7 days")
  func weeklyWaitsSevenDays() {
    #expect(decide(now: start + 6 * day, interval: .weekly) == .nothing)
    #expect(decide(now: start + 7 * day, interval: .weekly) == .neverBackedUp)
  }

  @Test("after a backup the interval counts from the backup and the message says how many days")
  func afterABackup() {
    let backup = start + 10 * day
    #expect(decide(now: backup + 29 * day, lastBackupAt: backup) == .nothing)
    #expect(decide(now: backup + 33 * day, lastBackupAt: backup) == .daysSinceBackup(33))
  }

  @Test("nothing is due before the count has started")
  func nothingBeforeTheCountStarts() {
    #expect(decide(now: start + 900 * day, startedAt: nil) == .nothing)
  }

  @Test("a reminder is not repeated within one interval")
  func notRepeated() {
    let now = start + 40 * day
    #expect(decide(now: now, lastRemindedAt: now - 2 * day) == .nothing)
    #expect(decide(now: start + 70 * day, lastRemindedAt: now) == .neverBackedUp)
  }

  @Test("a clock that wraps the way a Kotlin Long does still decides")
  func wrappingClock() {
    // Kotlin's `now - reference` wraps; so does ours, where Swift's `-` would trap
    #expect(decide(now: Int64.max, lastBackupAt: Int64.min) == .nothing)
    #expect(decide(now: Int64.min, lastBackupAt: Int64.max) == .nothing)
  }

  // MARK: - The instant the system shows it

  @Test("the reminder is due one interval after the start, or after the last backup")
  func dueAfterOneInterval() {
    #expect(nextDue() == start + 30 * day)
    #expect(nextDue(interval: .weekly) == start + 7 * day)
    let backup = start + 10 * day
    #expect(nextDue(lastBackupAt: backup) == backup + 30 * day)
  }

  @Test("the reminder is due one interval after the last one when that is later")
  func dueAfterTheLastReminder() {
    let reminded = start + 40 * day
    #expect(nextDue(lastRemindedAt: reminded) == reminded + 30 * day)
    #expect(nextDue(lastRemindedAt: start - 90 * day) == start + 30 * day)
  }

  @Test("nothing is due with the reminder off or before the count has started")
  func nothingDue() {
    #expect(nextDue(interval: .off) == nil)
    #expect(nextDue(startedAt: nil) == nil)
  }

  @Test("a time too far ahead to count is no time")
  func overflowIsNoTime() {
    #expect(nextDue(lastBackupAt: Int64.max) == nil)
    #expect(nextDue(lastRemindedAt: Int64.max) == nil)
  }

  @Test("the instant it names is the first the policy asks for a reminder")
  func dueIsWhereTheDecisionFlips() {
    let backup = start + 3 * day
    let reminded = start + 50 * day
    let due = nextDue(lastBackupAt: backup, lastRemindedAt: reminded)
    let at = reminded + 30 * day
    #expect(due == at)
    #expect(
      decide(now: at - 1, lastBackupAt: backup, lastRemindedAt: reminded) == .nothing)
    #expect(
      decide(now: at, lastBackupAt: backup, lastRemindedAt: reminded)
        == .daysSinceBackup(Int((at - backup) / day)))
  }

  // MARK: - The plan

  private func plan(
    _ settings: InMemoryStorageSettings, _ clock: FixedClock, _ notifier: RecordingReminderNotifier
  ) -> RunBackupReminderUseCase {
    RunBackupReminderUseCase(settings: settings, clock: clock, notifier: notifier)
  }

  @Test("the plan sets the reminder once, records its instant, and counts it shown when it passes")
  func planSetsOnceAndRecordsIt() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let clock = FixedClock(now: start + 31 * day)
    let notifier = RecordingReminderNotifier()
    let run = plan(settings, clock, notifier)

    // Due a day ago: it shows a minute from now, not at once
    let at = clock.now + BackupReminderPolicy.minimumLead
    #expect(await run())
    #expect(notifier.shown == [.init(decision: .neverBackedUp, showAt: at)])
    #expect(settings.pendingReminded == at)
    #expect(settings.lastReminded == nil, "a reminder still ahead has not shown")

    // The same plan again sets the same reminder in place of itself, and nothing more is recorded
    #expect(await run())
    #expect(notifier.shown.count == 2)
    #expect(settings.pendingReminded == at)
    #expect(settings.lastReminded == nil)

    // It has shown: the next plan, after it, counts it and names one interval on
    clock.now = at + 1_000
    #expect(await run())
    #expect(notifier.shown.last == .init(decision: .neverBackedUp, showAt: at + 30 * day))
    #expect(settings.lastReminded == at)
    #expect(settings.pendingReminded == at + 30 * day)
  }

  @Test("a chat that moved after the backup brings the reminder a day after the last move, once")
  func outdatedBackupIsRemindedOfOnce() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let clock = FixedClock(now: start + 5 * day)
    let notifier = RecordingReminderNotifier()
    let run = plan(settings, clock, notifier)
    let planner = BackupReminderPlanner(plan: run)
    let outdated = MarkBackupOutdatedUseCase(settings: settings, clock: clock, planner: planner)

    outdated()
    #expect(settings.outdatedAt() == nil, "there is no backup to redo")

    let backup = start + 10 * day
    settings.lastBackup = backup
    clock.now = backup + day
    outdated()
    clock.now = backup + 2 * day - 1_000
    outdated()
    await planner.idle()
    let shown = backup + 3 * day - 1_000
    #expect(notifier.shown.last == .init(decision: .daysSinceBackup(2), showAt: shown))

    // It has shown, and the next move brings none before the regular one
    clock.now = shown + 1
    outdated()
    await planner.idle()
    #expect(
      notifier.shown.last == .init(decision: .daysSinceBackup(32), showAt: shown + 30 * day))

    settings.reminderInterval = .off
    settings.lastReminded = nil
    #expect(await !run())
  }

  @Test("a plan before the interval has passed sets the reminder for the day it is due")
  func planSetsTheDueDay() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let notifier = RecordingReminderNotifier()

    #expect(await plan(settings, FixedClock(now: start + 5 * day), notifier)())

    #expect(notifier.shown == [.init(decision: .neverBackedUp, showAt: start + 30 * day)])
  }

  @Test("the reminder after a backup says how many days it has been")
  func planAfterABackup() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    settings.lastBackup = start + 10 * day
    let notifier = RecordingReminderNotifier()

    #expect(await plan(settings, FixedClock(now: start + 12 * day), notifier)())

    #expect(
      notifier.shown == [.init(decision: .daysSinceBackup(30), showAt: start + 40 * day)])
  }

  @Test("a reminder that could not be posted is not counted as reminded")
  func planNotSetIsNotCounted() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let notifier = RecordingReminderNotifier()
    notifier.posts = false

    #expect(await !plan(settings, FixedClock(now: start + 40 * day), notifier)())
    #expect(settings.lastReminded == nil)
    #expect(settings.pendingReminded == nil)
  }

  @Test("the check posts nothing with the reminder off")
  func planOff() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    settings.reminderInterval = .off
    let notifier = RecordingReminderNotifier()

    #expect(await !plan(settings, FixedClock(now: start + 400 * day), notifier)())
    #expect(notifier.shown.isEmpty)
    #expect(notifier.cancels == 1, "the reminder that was set is taken back")
  }

  @Test("the plan sets nothing before the count has started, and takes back what was set")
  func planBeforeTheCountStarts() async {
    let settings = InMemoryStorageSettings()
    let notifier = RecordingReminderNotifier()

    #expect(await !plan(settings, FixedClock(now: start), notifier)())
    #expect(notifier.shown.isEmpty)
    #expect(notifier.cancels == 1)
  }

  @Test("a reminder that is still ahead is replaced, not counted as shown")
  func pendingReminderIsReplaced() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let clock = FixedClock(now: start + 5 * day)
    let notifier = RecordingReminderNotifier()
    let run = plan(settings, clock, notifier)
    #expect(await run())
    #expect(settings.pendingReminded == start + 30 * day)
    #expect(settings.lastReminded == nil)

    // The user backed up: the count restarts, and the reminder that was ahead does not push it out
    settings.lastBackup = start + 6 * day
    clock.now = start + 6 * day
    #expect(await run())

    #expect(
      notifier.shown.last == .init(decision: .daysSinceBackup(30), showAt: start + 36 * day))
  }

  @Test("a reminder taken back before it showed is not counted when the user turns it on again")
  func cancelledReminderIsNotCounted() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    settings.lastBackup = start
    let clock = FixedClock(now: start + day)
    let notifier = RecordingReminderNotifier()
    let run = plan(settings, clock, notifier)
    #expect(await run())
    #expect(settings.pendingReminded == start + 30 * day)

    settings.reminderInterval = .off
    clock.now = start + 5 * day
    #expect(!(await run()))
    #expect(settings.pendingReminded == nil)

    settings.reminderInterval = .monthly
    clock.now = start + 45 * day
    #expect(await run())

    #expect(settings.lastReminded == nil)
    #expect(
      notifier.shown.last
        == .init(
          decision: .daysSinceBackup(45), showAt: clock.now + BackupReminderPolicy.minimumLead))
  }

  @Test("a reminder the system refused is not counted when notifications come back")
  func refusedReminderIsNotCounted() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    settings.lastBackup = start
    let clock = FixedClock(now: start + day)
    let notifier = RecordingReminderNotifier()
    let run = plan(settings, clock, notifier)
    #expect(await run())

    notifier.posts = false
    clock.now = start + 12 * day
    #expect(!(await run()))
    #expect(settings.pendingReminded == nil)

    notifier.posts = true
    clock.now = start + 40 * day
    #expect(await run())

    #expect(settings.lastReminded == nil)
    #expect(
      notifier.shown.last
        == .init(
          decision: .daysSinceBackup(40), showAt: clock.now + BackupReminderPolicy.minimumLead))
  }

  @Test("a reminder that showed is counted before the reminder is taken back")
  func shownReminderIsCountedWhenTurnedOff() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let clock = FixedClock(now: start + day)
    let run = plan(settings, clock, RecordingReminderNotifier())
    #expect(await run())

    settings.reminderInterval = .off
    clock.now = start + 45 * day
    #expect(!(await run()))

    #expect(settings.lastReminded == start + 30 * day)
    #expect(settings.pendingReminded == nil)
  }

  @Test("a plan leaves the reminder on screen when no backup was made since it showed")
  func planLeavesTheShownReminder() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let clock = FixedClock(now: start + day)
    let notifier = RecordingReminderNotifier()
    let run = plan(settings, clock, notifier)
    #expect(await run())

    // The reminder showed on day 30; the PIN on day 30 and a minute plans again
    clock.now = start + 30 * day + 60_000
    #expect(await run())

    #expect(notifier.cancels == 0, "nothing is taken off the screen")
    #expect(notifier.shown.last == .init(decision: .neverBackedUp, showAt: start + 60 * day))
  }

  @Test("a plan after a backup made since the reminder showed takes the reminder on screen back")
  func planClearsTheShownReminderAfterABackup() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let clock = FixedClock(now: start + day)
    let notifier = RecordingReminderNotifier()
    let run = plan(settings, clock, notifier)
    #expect(await run())

    clock.now = start + 31 * day
    settings.lastBackup = clock.now
    #expect(await run())

    #expect(notifier.cancels == 1)
    #expect(
      notifier.shown.last == .init(decision: .daysSinceBackup(30), showAt: start + 61 * day))
  }

  @Test("a backup made before the reminder showed leaves it on screen")
  func backupBeforeTheReminderLeavesIt() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    settings.lastBackup = start + 2 * day
    let clock = FixedClock(now: start + 3 * day)
    let notifier = RecordingReminderNotifier()
    let run = plan(settings, clock, notifier)
    #expect(await run())

    clock.now = start + 33 * day
    #expect(await run())

    #expect(notifier.cancels == 0)
  }

  @Test("the plan reads the clock once, so a reminder due now is a minute away")
  func planDueNowIsAMinuteAway() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let clock = FixedClock(now: start + 30 * day)
    let notifier = RecordingReminderNotifier()

    #expect(await plan(settings, clock, notifier)())

    #expect(notifier.shown.first?.showAt == clock.now + 60_000)
  }

  // MARK: - The planner

  @Test("the planner runs each plan asked for, one after the other")
  func plannerRunsEachPlan() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let notifier = RecordingReminderNotifier()
    let planner = BackupReminderPlanner(
      plan: plan(settings, FixedClock(now: start + 5 * day), notifier))

    planner.replan()
    planner.replan()
    planner.replan()
    await planner.idle()

    #expect(notifier.shown.count == 3)
  }

  @Test("the last plan asked for reflects the latest setting")
  func plannerLatestSettingWins() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let notifier = RecordingReminderNotifier()
    let planner = BackupReminderPlanner(
      plan: plan(settings, FixedClock(now: start + 5 * day), notifier))
    planner.replan()
    await planner.idle()
    #expect(notifier.cancels == 0)

    settings.reminderInterval = .off
    planner.replan()
    await planner.idle()

    #expect(notifier.cancels == 1)
  }

  @Test("a plan asked for after the planner is idle runs too")
  func plannerRunsLaterPlans() async {
    let settings = InMemoryStorageSettings()
    settings.started = start
    let notifier = RecordingReminderNotifier()
    let planner = BackupReminderPlanner(
      plan: plan(settings, FixedClock(now: start + 5 * day), notifier))
    planner.replan()
    await planner.idle()
    #expect(notifier.shown.count == 1)

    settings.reminderInterval = .weekly
    planner.replan()
    await planner.idle()

    #expect(notifier.shown.last == .init(decision: .neverBackedUp, showAt: start + 7 * day))
  }

  // MARK: - The use cases

  @Test("the default is monthly, and the count starts once")
  func defaultAndStartOnce() async throws {
    let settings = InMemoryStorageSettings()
    let clock = FixedClock(now: 5_000)
    let scheduler = CountingScheduler()
    #expect(GetBackupReminderIntervalUseCase(settings: settings)() == .monthly)

    func start() -> StartStorageWorkUseCase {
      StartStorageWorkUseCase(
        reminder: settings, storage: settings, clock: clock, scheduler: scheduler,
        session: FakeSessionOpening(),
        autoDelete: AutoDeleteJob(session: FakeSessionUsable()) { fatalError("never built") })
    }
    try await start()()
    clock.now = 9_000
    try await start()()
    StartBackupReminderUseCase(settings: settings, clock: clock)()

    #expect(settings.started == 5_000)
    #expect(scheduler.refreshes == 2)
  }

  /// Reads the start of the count as `refresh()` is called, which is when the plan reads it.
  private final class StartReadingScheduler: StorageWorkScheduler {
    private let settings: InMemoryStorageSettings
    private let seen = OSAllocatedUnfairLock<Int64?>(initialState: nil)

    init(settings: InMemoryStorageSettings) { self.settings = settings }

    var started: Int64? { seen.withLock { $0 } }

    func refresh() { seen.withLock { $0 = settings.started } }
  }

  @Test("the count starts before the scheduler plans, so the first plan has a start")
  func countStartsBeforeThePlan() async throws {
    let settings = InMemoryStorageSettings()
    let scheduler = StartReadingScheduler(settings: settings)

    try await StartStorageWorkUseCase(
      reminder: settings, storage: settings, clock: FixedClock(now: 5_000), scheduler: scheduler,
      session: FakeSessionOpening(),
      autoDelete: AutoDeleteJob(session: FakeSessionUsable()) { fatalError("never built") })()

    #expect(scheduler.started == 5_000)
  }

  @Test("choosing an interval saves it and reschedules")
  func choosingAnInterval() {
    let settings = InMemoryStorageSettings()
    let scheduler = CountingScheduler()

    SetBackupReminderIntervalUseCase(
      settings: settings, clock: FixedClock(now: 7_000), scheduler: scheduler)(.weekly)

    #expect(settings.reminderInterval == .weekly)
    #expect(scheduler.refreshes == 1)
  }

  @Test("choosing an interval starts the count when nothing did")
  func choosingStartsTheCount() {
    let settings = InMemoryStorageSettings()

    SetBackupReminderIntervalUseCase(
      settings: settings, clock: FixedClock(now: 7_000), scheduler: CountingScheduler())(.monthly)

    #expect(settings.started == 7_000)
  }

  // MARK: - The backup that is recorded

  private func create(
    _ archive: TestBackupArchive, _ settings: InMemoryStorageSettings,
    scheduler: CountingScheduler = CountingScheduler(),
    delivered: @escaping @Sendable () async -> Bool = { true }
  ) async -> BackupResult<BackupSummary> {
    await CreateBackupUseCase(
      archive: archive, reminder: settings, clock: FixedClock(now: 123_000), scheduler: scheduler)(
        output: FakeArchiveSink(), passphrase: "correct horse battery", includeMedia: true,
        delivered: delivered)
  }

  @Test("last_backup_at is set when the backup succeeds")
  func lastBackupSet() async {
    let settings = InMemoryStorageSettings()
    let scheduler = CountingScheduler()

    let result = await create(TestBackupArchive(), settings, scheduler: scheduler)

    #expect(result == .success(TestBackupArchive.summary))
    #expect(settings.lastBackup == 123_000)
    #expect(scheduler.refreshes == 1, "the reminder is planned again from the new backup")
  }

  @Test("last_backup_at is left alone when the backup fails")
  func lastBackupLeftAlone() async {
    let settings = InMemoryStorageSettings()
    let scheduler = CountingScheduler()
    let archive = TestBackupArchive(result: .failed(.io()))

    let result = await create(archive, settings, scheduler: scheduler)

    #expect(result == .failed(.io()))
    #expect(settings.lastBackup == nil)
    #expect(scheduler.refreshes == 0)
  }

  @Test("last_backup_at is left alone when the file did not go where the user chose")
  func lastBackupLeftAloneUndelivered() async {
    let settings = InMemoryStorageSettings()
    let scheduler = CountingScheduler()

    let result = await create(TestBackupArchive(), settings, scheduler: scheduler) { false }

    #expect(result == .success(TestBackupArchive.summary), "the archive is still the result")
    #expect(settings.lastBackup == nil)
    #expect(scheduler.refreshes == 0)
  }

  @Test("the file is offered only once the archive is complete")
  func offeredAfterTheArchive() async {
    let archive = TestBackupArchive(result: .failed(.io()))
    let offered = BuiltFlag()

    _ = await create(archive, InMemoryStorageSettings()) {
      offered.set()
      return true
    }

    #expect(!offered.isSet)
  }
}
