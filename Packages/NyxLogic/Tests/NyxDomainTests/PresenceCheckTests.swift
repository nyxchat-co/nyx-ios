import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `PresenceCheck`: when it erases, when it only counts, and what it hands the system. Ported from
/// nyx-android's `PresenceCheckTest`, plus the cases the review of that port added: one erase
/// only, a clock change, a failed write at an unlock, and the verdict under the unlock's lock.
@Suite(.timeLimit(.minutes(1)))
struct PresenceCheckTests {
  private static let hour: Int64 = 3_600_000
  private static let day = 24 * hour
  private static let interval = 7 * day

  private final class Store: PresenceStateStore {
    private let box: OSAllocatedUnfairLock<PresenceState?>
    let failingSaves: OSAllocatedUnfairLock<Int>
    let saves = OSAllocatedUnfairLock(initialState: 0)
    let timeline: Timeline

    init(_ state: PresenceState?, timeline: Timeline, failingSaves: Int = 0) {
      box = OSAllocatedUnfairLock(initialState: state)
      self.failingSaves = OSAllocatedUnfairLock(initialState: failingSaves)
      self.timeline = timeline
    }

    var state: PresenceState? { box.withLock { $0 } }
    func current() -> PresenceState? { state }

    func save(_ state: PresenceState) -> Bool {
      saves.withLock { $0 += 1 }
      let fails = failingSaves.withLock { left -> Bool in
        defer { left = max(left - 1, 0) }
        return left > 0
      }
      if fails { return false }
      box.withLock { $0 = state }
      return true
    }

    func delete() -> Bool {
      timeline.record("state deleted")
      box.withLock { $0 = nil }
      return true
    }
  }

  private final class Clock: PresenceClock {
    private let moment: OSAllocatedUnfairLock<PresenceNow>
    init(_ now: PresenceNow) { moment = OSAllocatedUnfairLock(initialState: now) }
    func now() -> PresenceNow { moment.withLock { $0 } }
    func set(_ now: PresenceNow) { moment.withLock { $0 = now } }
  }

  private final class Scheduler: PresenceScheduler {
    let plans = OSAllocatedUnfairLock<[PresencePlan]>(initialState: [])
    /// Runs inside the first `apply`, as something that races the look does.
    let duringFirstApply = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    let timeline: Timeline
    init(_ timeline: Timeline) { self.timeline = timeline }
    func apply(_ plan: PresencePlan) {
      let first = plans.withLock { plans -> Bool in
        plans.append(plan)
        return plans.count == 1
      }
      timeline.record("plan")
      if first { duringFirstApply.withLock { $0 }?() }
    }
    func cancel() { timeline.record("cancel") }
    var last: PresencePlan? { plans.withLock { $0.last } }
  }

  private struct Vault: VaultDestroyer {
    let timeline: Timeline
    func destroy() async { timeline.record("vault destroyed") }
  }

  private final class Duress: DuressResponse {
    let timeline: Timeline
    let completes: OSAllocatedUnfairLock<Bool>
    init(_ timeline: Timeline, completes: Bool = true) {
      self.timeline = timeline
      self.completes = OSAllocatedUnfairLock(initialState: completes)
    }
    func run() async -> Bool {
      timeline.record("duress run")
      return completes.withLock { $0 }
    }
  }

  private final class Session: SessionLocking {
    let timeline: Timeline
    init(_ timeline: Timeline) { self.timeline = timeline }
    func onLocked() -> Bool {
      timeline.record("locked")
      return true
    }
    func awaitLockClose() async {}
  }

  private let timeline = Timeline()

  private static func counting(used: Int64 = 0, reminded: Int = 0) -> PresenceState {
    PresenceState(
      enabled: true, intervalMs: interval, usedMs: used, anchorElapsedMs: 1_000, anchorBoot: "5",
      anchorWallMs: 1_000_000, remindedStage: reminded)
  }

  /// A moment `elapsed` later in the same boot as `counting`.
  private static func later(_ elapsed: Int64) -> PresenceNow {
    PresenceNow(elapsedMs: 1_000 + elapsed, boot: "5", wallMs: 1_000_000 + elapsed)
  }

  private struct Rig {
    let check: PresenceCheck
    let store: Store
    let clock: Clock
    let scheduler: Scheduler
    let duress: Duress
    let timeline: Timeline
  }

  private func rig(
    _ state: PresenceState?, at now: PresenceNow, failingSaves: Int = 0,
    eraseCompletes: Bool = true, builds: OSAllocatedUnfairLock<Int> = .init(initialState: 0)
  ) -> Rig {
    let store = Store(state, timeline: timeline, failingSaves: failingSaves)
    let clock = Clock(now)
    let scheduler = Scheduler(timeline)
    let timeline = timeline
    let duress = Duress(timeline, completes: eraseCompletes)
    let check = PresenceCheck(
      store: store, clock: clock, scheduler: scheduler,
      vault: {
        builds.withLock { $0 += 1 }
        return Vault(timeline: timeline)
      },
      duress: {
        builds.withLock { $0 += 1 }
        return duress
      },
      sessionLock: {
        builds.withLock { $0 += 1 }
        return Session(timeline)
      },
      holdBackground: {
        timeline.record("background begins")
        return { timeline.record("background ends") }
      })
    return Rig(
      check: check, store: store, clock: clock, scheduler: scheduler, duress: duress,
      timeline: timeline)
  }

  @Test func offBuildsNothingAndWritesNothing() async {
    let builds = OSAllocatedUnfairLock(initialState: 0)
    let rig = rig(nil, at: Self.later(0), builds: builds)

    #expect(rig.check.check() == .clear)
    #expect(await rig.check.confirm() == false)

    #expect(builds.withLock { $0 } == 0)
    #expect(rig.timeline.events.isEmpty)
  }

  @Test func countingBuildsNoVaultAndNoErase() {
    let builds = OSAllocatedUnfairLock(initialState: 0)
    let rig = rig(Self.counting(), at: Self.later(Self.day), builds: builds)

    #expect(rig.check.check() == .clear)

    #expect(builds.withLock { $0 } == 0)
    #expect(rig.store.state?.usedMs == Self.day)
  }

  @Test func dueErasesTheVaultBeforeTheRestAndTheStateGoesLast() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval))

    #expect(await rig.check.checkAndErase())

    #expect(
      rig.timeline.events == [
        "background begins", "vault destroyed", "duress run", "state deleted", "cancel",
        "background ends",
      ])
    #expect(rig.store.state == nil)
  }

  @Test func aDeadlineOneMillisecondAwayErasesNothing() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval - 1))

    #expect(await rig.check.checkAndErase() == false)
    #expect(rig.store.state != nil)
    #expect(!rig.timeline.events.contains("vault destroyed"))
  }

  @Test func anEraseThatCouldNotFinishKeepsTheStateAndTheNextLookRetriesIt() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval), eraseCompletes: false)

    #expect(rig.check.check() == .erase)
    #expect(await rig.check.erase() == false)

    // The claim is gone and the state is kept: the next look is due again, owns the erase, and
    // runs the vault's erase and the rest once more
    #expect(rig.store.state != nil)
    #expect(rig.check.check() == .erase)
    rig.duress.completes.withLock { $0 = true }
    #expect(await rig.check.erase() == true)

    #expect(rig.store.state == nil)
    #expect(rig.timeline.events.filter { $0 == "vault destroyed" }.count == 2)
    #expect(rig.timeline.events.filter { $0 == "duress run" }.count == 2)
    #expect(rig.check.check() == .clear)
  }

  @Test func anUnlockAfterAFailedEraseIsRefusedAndTheEraseRetried() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval), eraseCompletes: false)
    _ = await rig.check.checkAndErase()
    rig.duress.completes.withLock { $0 = true }

    #expect(await rig.check.confirm() == true)

    #expect(rig.store.state == nil)
    #expect(rig.timeline.events.filter { $0 == "duress run" }.count == 2)
  }

  @Test func aNewVaultTurnsTheCheckOffOnDiskAndClearsAClaimThatNeverRan() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval), eraseCompletes: false)
    #expect(rig.check.check() == .erase)
    #expect(rig.check.check() == .erasing)

    #expect(rig.check.reset())

    // The state on disk is off, not only gone, and the new account's unlock is not refused
    #expect(rig.store.state == PresenceState.off)
    #expect(rig.check.check() == .clear)
    #expect(await rig.check.confirm() == false)
    #expect(rig.check.status() == nil)
    #expect(!rig.timeline.events.contains("vault destroyed"))
  }

  @Test func anOverdueStateOfTheAccountBeforeNeverErasesTheNextOne() async {
    let rig = rig(Self.counting(used: Self.interval * 2), at: Self.later(0))

    #expect(rig.check.reset())

    #expect(await rig.check.checkAndErase() == false)
    #expect(rig.timeline.events.contains("vault destroyed") == false)
  }

  @Test func theEraseHoldsBackgroundTimeFromItsStartToItsEnd() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval), eraseCompletes: false)

    _ = await rig.check.checkAndErase()

    #expect(rig.timeline.events.first == "background begins")
    #expect(rig.timeline.events.last == "background ends")
  }

  @Test func aLookThatFindsTheEraseRunningWaitsForItAndStartsNoSecond() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval))
    #expect(rig.check.check() == .erase)
    async let erased = rig.check.erase()

    let waited = await rig.check.checkAndErase()

    #expect(waited == false)
    #expect(await erased)
    #expect(rig.timeline.events.filter { $0 == "vault destroyed" }.count == 1)
  }

  @Test func aStatusOfADamagedRecordDoesNotTrapAndShowsTheShortestRung() {
    var damaged = Self.counting(used: Int64.max)
    damaged.intervalMs = Int64.max
    let rig = rig(damaged, at: Self.later(Self.hour))

    let status = rig.check.status()

    #expect(status?.interval == .hours24)
    #expect(status != nil)
  }

  @Test func anUnlockWhoseCountCouldNotBeWrittenIsToldToTheUser() async {
    let rig = rig(Self.counting(used: Self.day), at: Self.later(Self.hour), failingSaves: 2)
    var notices = rig.check.uncountedUnlocks.read().makeAsyncIterator()

    #expect(await rig.check.confirm() == false)

    #expect(await notices.next() != nil)
    #expect(rig.store.state?.usedMs == Self.day)
  }

  @Test func aLookThatAnUnlockRacedHandsTheSystemTheUnlocksRemindersAndLocksNothing() {
    let rig = rig(Self.counting(), at: Self.later(Self.interval - Self.day))
    let store = rig.store
    let clock = rig.clock
    // The unlock lands while the look's plan is being handed over
    rig.scheduler.duringFirstApply.withLock {
      $0 = {
        let now = clock.now()
        _ = store.save(PresencePolicy.confirm(Self.counting(), now: now))
      }
    }

    #expect(rig.check.check() == .clear)

    #expect(rig.scheduler.plans.withLock { $0.count } == 2)
    #expect(rig.scheduler.last?.reminders.map(\.stage) == [1, 2, 3])
    #expect(rig.scheduler.last?.reminders.allSatisfy { $0.delayMs > 0 } == true)
    #expect(!rig.timeline.events.contains("locked"))
  }

  @Test func aLookThatTurningOffRacedCancelsTheReminders() {
    let rig = rig(Self.counting(), at: Self.later(Self.interval - Self.day))
    let store = rig.store
    rig.scheduler.duringFirstApply.withLock { $0 = { _ = store.delete() } }

    #expect(rig.check.check() == .clear)

    #expect(rig.timeline.events.contains("cancel"))
    #expect(!rig.timeline.events.contains("locked"))
  }

  @Test func theReminderPlanKeepsTheStagesAlreadyOutInNotificationCentre() {
    let rig = rig(
      Self.counting(used: Self.interval - 7 * Self.hour, reminded: 1), at: Self.later(0))

    #expect(rig.check.check() == .clear)

    #expect(rig.scheduler.last?.shownStages == [1, 2, 3])
  }

  @Test func theFirstDueOwnsTheEraseAndASecondLookDoesNotStartAnother() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval))

    #expect(rig.check.check() == .erase)
    #expect(rig.check.check() == .erasing)
    #expect(await rig.check.confirm() == true)
    #expect(await rig.check.checkAndErase() == false)

    #expect(rig.timeline.events.isEmpty)
  }

  @Test func confirmBeforeTheDeadlineResetsAndReArms() async {
    let rig = rig(Self.counting(used: Self.day, reminded: 1), at: Self.later(Self.hour))

    #expect(await rig.check.confirm() == false)

    #expect(rig.store.state?.usedMs == 0)
    #expect(rig.store.state?.remindedStage == 0)
    #expect(rig.scheduler.last?.reminders.map(\.stage) == [1, 2, 3])
    #expect(rig.scheduler.last?.wakeAfterMs == PresencePolicy.maxTick)
    // Nothing of the earlier count is kept in Notification Centre
    #expect(rig.scheduler.last?.shownStages == [])
  }

  @Test func confirmAfterTheDeadlineErasesAndDoesNotReset() async {
    let rig = rig(Self.counting(), at: Self.later(Self.interval + Self.hour))

    #expect(await rig.check.confirm() == true)

    #expect(
      rig.timeline.events == [
        "background begins", "vault destroyed", "duress run", "state deleted", "cancel",
        "background ends",
      ])
  }

  @Test func theLookOfAResumeRestartsNoCountAndRefusesOnceAReminderIsOutOrTheEraseIsDue() async {
    let counting = rig(Self.counting(used: Self.day), at: Self.later(Self.hour))
    #expect(await counting.check.refusesResume() == false)
    #expect(counting.store.state?.usedMs == Self.day + Self.hour)

    let reminded = rig(Self.counting(), at: Self.later(Self.interval - Self.hour))
    #expect(await reminded.check.refusesResume() == true)

    let due = rig(Self.counting(), at: Self.later(Self.interval + Self.hour))
    #expect(await due.check.refusesResume() == true)
    #expect(due.timeline.events.contains("vault destroyed"))
  }

  @Test func aFailedWriteAtAnUnlockIsRetriedOnce() async {
    let rig = rig(
      Self.counting(used: Self.day), at: Self.later(Self.hour), failingSaves: 1)

    #expect(await rig.check.confirm() == false)

    #expect(rig.store.saves.withLock { $0 } == 2)
    #expect(rig.store.state?.usedMs == 0)
  }

  @Test func aWriteThatFailsTwiceLeavesTheStateAndTheRemindersTogether() async {
    let rig = rig(
      Self.counting(used: Self.interval - 5 * Self.hour, reminded: 2), at: Self.later(Self.hour),
      failingSaves: 3)

    #expect(await rig.check.confirm() == false)

    // The state on disk is the old one, so the reminders follow it: stage 2 is out, stage 3 ahead
    #expect(rig.store.state?.usedMs == Self.interval - 5 * Self.hour)
    let plan = rig.scheduler.last
    #expect(plan?.reminders.map(\.stage) == [3])
    #expect(plan?.reminders.first?.delayMs == 3 * Self.hour)
  }

  @Test func eachReminderStageIsScheduledForItsOwnTimeAndAStageReachedIsDueAtOnce() {
    let rig = rig(Self.counting(), at: Self.later(Self.interval - 7 * Self.hour))

    #expect(rig.check.check() == .clear)

    let plan = rig.scheduler.last
    #expect(plan?.reminders.map(\.stage) == [1, 2, 3])
    #expect(plan?.reminders.map(\.delayMs) == [0, Self.hour, 6 * Self.hour])
    #expect(rig.store.state?.remindedStage == 1)
  }

  @Test func aStageAlreadyOutIsNotPostedAgain() {
    let rig = rig(
      Self.counting(used: Self.interval - 7 * Self.hour, reminded: 1),
      at: Self.later(0))

    #expect(rig.check.check() == .clear)

    #expect(rig.scheduler.last?.reminders.map(\.stage) == [2, 3])
  }

  @Test func theFirstReminderLocksAnOpenSessionAndTheLockFollowsTheVerdict() {
    let rig = rig(Self.counting(), at: Self.later(Self.interval - Self.day))

    #expect(rig.check.check() == .clear)

    #expect(rig.timeline.events == ["plan", "locked"])
  }

  @Test func beforeTheFirstReminderNothingLocks() {
    let rig = rig(Self.counting(), at: Self.later(Self.hour))

    #expect(rig.check.check() == .clear)

    #expect(!rig.timeline.events.contains("locked"))
  }

  @Test func anUnlockThatWonTheRaceIsNotLockedAgainByALaterLook() async {
    let rig = rig(Self.counting(used: Self.interval - 2 * Self.hour), at: Self.later(0))

    #expect(await rig.check.confirm() == false)
    #expect(rig.check.check() == .clear)

    #expect(!rig.timeline.events.contains("locked"))
  }

  @Test func aClockChangeReAnchorsTheWallClockAndARebootCountsOnlyWhatPassed() async {
    let rig = rig(Self.counting(), at: Self.later(Self.hour))
    // The wall clock is fixed forward by 40 days while the phone runs
    rig.clock.set(
      PresenceNow(elapsedMs: 1_000 + 2 * Self.hour, boot: "5", wallMs: 1_000_000 + 40 * Self.day))
    #expect(rig.check.check() == .clear)

    rig.clock.set(
      PresenceNow(
        elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 + 40 * Self.day + 3 * Self.hour))
    #expect(rig.check.check() == .clear)

    #expect(rig.store.state?.usedMs == 5 * Self.hour)
  }

  @Test func afterARestartPastTheDeadlineOnlyTheFirstReminderIsDueAtOnce() {
    let rig = rig(
      Self.counting(),
      at: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 + 10 * Self.interval))

    #expect(rig.check.check() == .clear)

    let plan = rig.scheduler.last
    #expect(plan?.reminders.map(\.stage) == [1, 2, 3])
    #expect(plan?.reminders.map(\.delayMs) == [0, 18 * Self.hour, 23 * Self.hour])
    // What iOS delivered after the restart stays in Notification Centre
    #expect(plan?.shownStages == [1, 2, 3])
  }

  @Test func aLookThatComesLatePostsOnlyTheHighestStageThatIsDue() {
    let rig = rig(Self.counting(), at: Self.later(Self.interval - Self.hour / 2))

    #expect(rig.check.check() == .clear)

    #expect(rig.scheduler.last?.reminders == [PresencePlan.Reminder(stage: 3, delayMs: 0)])
  }

  @Test func turningOnWritesAFreshCountAndTurningOffRemovesIt() {
    let rig = rig(nil, at: Self.later(0))

    #expect(rig.check.configure(enabled: true, interval: .days3))
    #expect(rig.store.state?.intervalMs == PresenceInterval.days3.millis)
    #expect(rig.store.state?.usedMs == 0)
    #expect(rig.scheduler.last?.reminders.count == 3)

    #expect(rig.check.configure(enabled: false, interval: .days3))
    #expect(rig.store.state == nil)
    #expect(rig.timeline.events.suffix(2) == ["state deleted", "cancel"])
  }

  @Test func turningOnThatCannotBeWrittenSchedulesNothing() {
    let rig = rig(nil, at: Self.later(0), failingSaves: 1)

    #expect(rig.check.configure(enabled: true, interval: .days3) == false)

    #expect(rig.store.state == nil)
    #expect(rig.scheduler.last == nil)
  }

  @Test func theStatusShowsTheIntervalAndTheDeadlineOnTheWallClock() {
    let rig = rig(Self.counting(used: Self.day), at: Self.later(Self.hour))

    let status = rig.check.status()

    #expect(status?.interval == .days7)
    #expect(
      status?.deadlineWallMs == 1_000_000 + Self.hour + (Self.interval - Self.day - Self.hour))
  }

  @Test func aCorruptIntervalOfOneHourDoesNotCrashStartUp() {
    var corrupt = Self.counting()
    corrupt.intervalMs = Self.hour
    let rig = rig(corrupt, at: Self.later(Self.hour))

    #expect(rig.check.check() == .clear)

    #expect(rig.store.state?.intervalMs == PresenceInterval.hours24.millis)
  }
}
