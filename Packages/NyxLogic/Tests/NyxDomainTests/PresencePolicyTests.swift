import Testing

@testable import NyxDomain

/// The presence check's clock rule, one case per row. The rows are the shared vector of
/// nyx-android's `PresencePolicyTest`: the same inputs give the same count, stage and delay.
@Suite struct PresencePolicyTests {
  private static let hour: Int64 = 3_600_000
  private static let day = 24 * hour
  private static let interval = 7 * day

  private static func state(
    used: Int64 = 0, elapsed: Int64 = 1_000, boot: String? = "5", wall: Int64 = 1_000_000,
    interval: Int64 = interval, reminded: Int = 0
  ) -> PresenceState {
    PresenceState(
      enabled: true, intervalMs: interval, usedMs: used, anchorElapsedMs: elapsed,
      anchorBoot: boot, anchorWallMs: wall, remindedStage: reminded)
  }

  struct AdvanceCase: CustomTestStringConvertible, Sendable {
    let name: String
    let start: PresenceState
    let now: PresenceNow
    let usedAfter: Int64
    var testDescription: String { name }
  }

  private static let sameBoot = state(used: 2 * hour)

  static let advanceCases: [AdvanceCase] = [
    AdvanceCase(
      name: "same boot counts elapsed only", start: sameBoot,
      now: PresenceNow(elapsedMs: 1_000 + 3 * hour, boot: "5", wallMs: 1_000_000 + 3 * hour),
      usedAfter: 5 * hour),
    AdvanceCase(
      name: "wall moved forward in the same boot is ignored", start: sameBoot,
      now: PresenceNow(elapsedMs: 1_000 + hour, boot: "5", wallMs: 1_000_000 + 40 * day),
      usedAfter: 3 * hour),
    AdvanceCase(
      name: "wall moved back in the same boot is ignored", start: sameBoot,
      now: PresenceNow(elapsedMs: 1_000 + hour, boot: "5", wallMs: 1_000_000 - 40 * day),
      usedAfter: 3 * hour),
    AdvanceCase(
      name: "a new boot counts the wall gap", start: sameBoot,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 + 2 * day),
      usedAfter: 2 * hour + 2 * day),
    AdvanceCase(
      name: "a new boot with the wall behind jumps to the reminder window", start: sameBoot,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 - hour),
      usedAfter: interval - day),
    AdvanceCase(
      name: "the jump never goes below what was used", start: state(used: interval - hour),
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 - hour),
      usedAfter: interval - hour),
    AdvanceCase(
      name: "an unknown boot id with elapsed below the anchor is a new boot",
      start: state(elapsed: 50_000_000, boot: nil),
      now: PresenceNow(elapsedMs: 60_000, boot: nil, wallMs: 1_000_000 + day), usedAfter: day),
    AdvanceCase(
      name: "an unknown boot id with elapsed past the anchor is the same boot",
      start: state(boot: nil),
      now: PresenceNow(elapsedMs: 1_000 + hour, boot: nil, wallMs: 1_000_000 + 40 * day),
      usedAfter: hour),
    AdvanceCase(
      name: "the same boot id with elapsed below the anchor is a new boot",
      start: state(elapsed: 50_000_000),
      now: PresenceNow(elapsedMs: 60_000, boot: "5", wallMs: 1_000_000 + day), usedAfter: day),
    AdvanceCase(
      name: "the count saturates", start: state(used: Int64.max - 10),
      now: PresenceNow(elapsedMs: 1_000 + hour, boot: "5", wallMs: 0), usedAfter: Int64.max),
  ]

  @Test(arguments: advanceCases)
  func advanceCountsTheRightClock(_ testCase: AdvanceCase) {
    let advanced = PresencePolicy.advance(testCase.start, now: testCase.now)

    #expect(advanced.usedMs == testCase.usedAfter)
    #expect(advanced.anchorElapsedMs == testCase.now.elapsedMs)
    #expect(advanced.anchorWallMs == testCase.now.wallMs)
    #expect(advanced.anchorBoot == testCase.now.boot)
  }

  @Test func reminderLeadsDependOnTheInterval() {
    #expect(PresencePolicy.reminderLeads(intervalMs: Self.day) == [6 * Self.hour, Self.hour])
    #expect(
      PresencePolicy.reminderLeads(intervalMs: 3 * Self.day)
        == [Self.day, 6 * Self.hour, Self.hour])
    #expect(
      PresencePolicy.reminderLeads(intervalMs: 30 * Self.day)
        == [Self.day, 6 * Self.hour, Self.hour])
  }

  static let stageCases: [UsedCase<Int>] = [
    UsedCase(used: 0, expected: 0),
    UsedCase(used: interval - day - 1, expected: 0),
    UsedCase(used: interval - day, expected: 1),
    UsedCase(used: interval - 6 * hour, expected: 2),
    UsedCase(used: interval - hour, expected: 3),
    UsedCase(used: interval - 1, expected: 3),
  ]

  struct UsedCase<Expected: Sendable>: Sendable {
    let used: Int64
    let expected: Expected
  }

  @Test(arguments: stageCases)
  func theStageCountsTheRemindersThatAreOut(_ testCase: UsedCase<Int>) {
    #expect(PresencePolicy.stage(Self.state(used: testCase.used)) == testCase.expected)
    #expect(!PresencePolicy.isDue(Self.state(used: testCase.used)))
  }

  @Test func theDeadlineIsDueAtTheIntervalAndNeverWhenOff() {
    #expect(PresencePolicy.isDue(Self.state(used: Self.interval)))
    #expect(PresencePolicy.isDue(Self.state(used: Self.interval - 1)) == false)
    var off = Self.state(used: Self.interval)
    off.enabled = false
    #expect(!PresencePolicy.isDue(off))
  }

  static let delayCases: [UsedCase<Int64>] = [
    UsedCase(used: 0, expected: 6 * hour),
    UsedCase(used: interval - day - 2 * hour, expected: 2 * hour),
    UsedCase(used: interval - day, expected: hour),
    UsedCase(used: interval - 30 * 60_000, expected: 30 * 60_000),
    UsedCase(used: interval - 5 * hour, expected: hour),
    UsedCase(used: interval, expected: 0),
  ]

  @Test(arguments: delayCases)
  func theNextLookIsCappedAtSixHoursAndAtOneHourInsideTheWindow(_ testCase: UsedCase<Int64>) {
    #expect(PresencePolicy.nextTickDelay(Self.state(used: testCase.used)) == testCase.expected)
  }

  @Test func aConfirmationStartsTheCountOverFromNow() {
    let confirmed = PresencePolicy.confirm(
      Self.state(used: Self.interval - Self.hour, reminded: 3),
      now: PresenceNow(elapsedMs: 9_000, boot: "6", wallMs: 2_000_000))

    #expect(confirmed.usedMs == 0)
    #expect(confirmed.remindedStage == 0)
    #expect(confirmed.anchorElapsedMs == 9_000)
    #expect(confirmed.anchorBoot == "6")
    #expect(confirmed.anchorWallMs == 2_000_000)
  }

  @Test func anUnknownStoredIntervalFallsToTheShortestRung() {
    #expect(PresenceInterval.fromMillisOrDefault(12_345) == .hours24)
    #expect(PresenceInterval.fromMillisOrDefault(14 * Self.day) == .days14)
  }

  @Test(arguments: [
    Int64(0), Int64(1), Int64(3_600_000), Int64(-5), Int64(7_200_000), Int64(90_000_000),
    Int64.max, Int64.min,
  ])
  func aStoredIntervalThatIsNoRungIsTheShortestRungSoStartUpCannotCrash(interval: Int64) {
    let state = Self.state(used: 10, interval: interval).sanitized()
    let advanced = PresencePolicy.advance(
      state, now: PresenceNow(elapsedMs: 2_000, boot: "5", wallMs: 1_000_000))

    #expect(state.intervalMs == Self.day)
    #expect(PresencePolicy.stage(advanced) == 0)
    #expect(PresencePolicy.nextTickDelay(advanced) > 0)
  }

  @Test func aDamagedRecordIsReadWithoutOverflow() {
    let damaged = PresenceState(
      enabled: true, intervalMs: Self.interval, usedMs: Int64.min, anchorElapsedMs: Int64.min,
      anchorBoot: "5", anchorWallMs: Int64.min, remindedStage: -9
    ).sanitized()

    let advanced = PresencePolicy.advance(
      damaged, now: PresenceNow(elapsedMs: 1_000, boot: "5", wallMs: 5_000))

    #expect(advanced.usedMs == 1_000)
    #expect(damaged.remindedStage == 0)
  }

  @Test func aClockChangeInTheSameBootMovesTheAnchorWithoutAddingTime() {
    // The wall clock jumps forward 40 days at 2 h of elapsed time; the look counts the 2 h and the
    // new wall time becomes the anchor, so a reboot afterwards counts from there
    let start = Self.state(used: Self.hour)
    let jumped = PresenceNow(
      elapsedMs: 1_000 + 2 * Self.hour, boot: "5", wallMs: 1_000_000 + 40 * Self.day)

    let anchored = PresencePolicy.advance(start, now: jumped)
    let afterReboot = PresencePolicy.advance(
      anchored,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: jumped.wallMs + Self.hour))

    #expect(anchored.usedMs == 3 * Self.hour)
    #expect(anchored.anchorWallMs == jumped.wallMs)
    #expect(afterReboot.usedMs == 4 * Self.hour)
  }

  // MARK: The shared vector: a wall gap across a boot stops at the first reminder
  // (the same rows as nyx-android's `PresencePolicyTest`)

  struct CapCase: CustomTestStringConvertible, Sendable {
    let name: String
    let usedBefore: Int64
    let now: PresenceNow
    let usedAfter: Int64
    let stage: Int
    let due: Bool
    var startElapsed: Int64 = 1_000
    var startBoot: String? = "5"
    var interval: Int64 = PresencePolicyTests.interval
    var testDescription: String { name }
  }

  private static let tenIntervals = 1_000_000 + 10 * interval

  static let capCases: [CapCase] = [
    CapCase(
      name: "new boot, gap 10 x interval", usedBefore: 2 * hour,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: tenIntervals),
      usedAfter: interval - day, stage: 1, due: false),
    CapCase(
      name: "new boot from 30 min left, big gap", usedBefore: interval - 30 * 60_000,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: tenIntervals),
      usedAfter: interval - 30 * 60_000, stage: 3, due: false),
    CapCase(
      name: "new boot, gap lands exactly on the first stage", usedBefore: 0,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 + interval - day),
      usedAfter: interval - day, stage: 1, due: false),
    CapCase(
      name: "new boot, gap ends inside the reminder window", usedBefore: 0,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 + interval - hour),
      usedAfter: interval - day, stage: 1, due: false),
    CapCase(
      name: "the 24-hour rung stops 6 hours before", usedBefore: 0,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 + 10 * day),
      usedAfter: day - 6 * hour, stage: 1, due: false, interval: day),
    CapCase(
      name: "new boot already past the deadline", usedBefore: interval + hour,
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 + day),
      usedAfter: interval + hour, stage: 3, due: true),
    CapCase(
      name: "the unknown boot id fallback is capped too", usedBefore: 2 * hour,
      now: PresenceNow(elapsedMs: 60_000, boot: nil, wallMs: tenIntervals),
      usedAfter: interval - day, stage: 1, due: false, startElapsed: 50_000_000, startBoot: nil),
  ]

  @Test(arguments: capCases)
  func aWallGapAcrossABootBringsTheCountNoFurtherThanTheFirstReminder(_ testCase: CapCase) {
    let advanced = PresencePolicy.advance(
      Self.state(
        used: testCase.usedBefore, elapsed: testCase.startElapsed, boot: testCase.startBoot,
        interval: testCase.interval),
      now: testCase.now)

    #expect(advanced.usedMs == testCase.usedAfter)
    #expect(PresencePolicy.stage(advanced) == testCase.stage)
    #expect(PresencePolicy.isDue(advanced) == testCase.due)
    #expect(advanced.usedMs >= testCase.usedBefore)
  }

  @Test func onlyMonotonicTimeOfTheNewBootMakesTheCappedCountDue() {
    let capped = PresencePolicy.advance(
      Self.state(used: 2 * Self.hour),
      now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: Self.tenIntervals))

    let later = PresencePolicy.advance(
      capped,
      now: PresenceNow(elapsedMs: 60_000 + Self.day, boot: "6", wallMs: 1))

    #expect(capped.usedMs == Self.interval - Self.day)
    #expect(later.usedMs == Self.interval)
    #expect(PresencePolicy.stage(later) == 3)
    #expect(PresencePolicy.isDue(later))
  }

  @Test(arguments: [Int64(7_200_000), Int64.max])
  func anIntervalThatIsNoRungReadsAs24HoursAndTheCapFollowsIt(stored: Int64) {
    let start = Self.state(used: Self.day - Self.hour, interval: stored)
    let capped = PresencePolicy.advance(
      start, now: PresenceNow(elapsedMs: 60_000, boot: "6", wallMs: 1_000_000 + 10 * Self.day))

    #expect(capped.intervalMs == Self.day)
    #expect(capped.usedMs == Self.day - Self.hour)
    #expect(!PresencePolicy.isDue(capped))

    let later = PresencePolicy.advance(
      capped, now: PresenceNow(elapsedMs: 60_000 + Self.hour, boot: "6", wallMs: 0))

    #expect(later.usedMs == Self.day)
    #expect(PresencePolicy.isDue(later))
  }
}
