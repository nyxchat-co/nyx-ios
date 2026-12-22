import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

@Suite(.timeLimit(.minutes(1)))
struct NoteReminderUseCaseTests {
  private let reminders = FakeNoteReminderRepository()
  private let scheduler = RecordingNoteReminderScheduler()
  private let session = FakeSessionOpening()
  private let usable = FakeSessionUsable()
  private let visibility = FakeAppVisibility()
  private let wall = FixedClock(now: 1_000_000)
  private let sleeper = TestClock()
  private let prompter = RecordingNotificationPermissionPrompter()
  private let sink = RecordingLogSink()

  private func set() -> SetNoteReminderUseCase {
    SetNoteReminderUseCase(
      reminders: reminders,
      requestNotificationPermission: RequestNotificationPermissionUseCase(
        accessRepository: FakeNotificationAccessRepository(),
        pushAllowed: { true },
        prompter: prompter),
      clock: wall)
  }

  private func start() -> Task<Void, any Error> {
    let reminders = reminders
    let work = RunNoteRemindersUseCase(
      session: session, usable: usable, reminders: { reminders }, scheduler: scheduler,
      visibility: visibility, prompter: prompter, clock: wall, sleeper: sleeper,
      log: sink.log(.chat))
    return Task { try await work() }
  }

  private func entry(_ id: String, at: Int64, _ repeats: ReminderRepeat = .none)
    -> NoteReminderEntry
  {
    NoteReminderEntry(
      messageId: id, conversationId: "note", reminder: NoteReminder(at: at, repeats: repeats))
  }

  @Test("a reminder in the past is refused and stores nothing")
  func refusesPastTime() async throws {
    let outcome = try await set()(
      SetNoteReminderParams(
        messageId: "n", reminder: NoteReminder(at: 1_000_000, repeats: .none)))

    #expect(outcome == .pastTime)
    #expect(reminders.setCalls.isEmpty)
  }

  @Test("a reminder on a note that is gone says so")
  func goneNote() async throws {
    reminders.refusing = ["n"]

    let outcome = try await set()(
      SetNoteReminderParams(
        messageId: "n", reminder: NoteReminder(at: 2_000_000, repeats: .daily)))

    #expect(outcome == .gone)
  }

  @Test(
    "a reminder is stored and asks for the notification permission, and removing it asks for nothing"
  )
  func setsAndRemoves() async throws {
    let reminder = NoteReminder(at: 2_000_000, repeats: .weekly)

    let setOutcome = try await set()(SetNoteReminderParams(messageId: "n", reminder: reminder))
    #expect(setOutcome == .done)
    #expect(reminders.value.entries.map(\.reminder) == [reminder])
    #expect(prompter.requests == 1)

    let removeOutcome = try await set()(SetNoteReminderParams(messageId: "n", reminder: nil))
    #expect(removeOutcome == .done)
    #expect(reminders.value.entries.isEmpty)
    #expect(prompter.requests == 1)
  }

  @Test("the nearest reminders are scheduled, silent when the chat is muted past their time")
  func schedulesFromTheState() async {
    reminders.value = NoteReminderState(
      entries: [entry("late", at: 9_000_000), entry("soon", at: 2_000_000)],
      mutedUntil: 5_000_000)
    let work = start()

    #expect(await waitUntil { scheduler.scheduled.count == 2 })
    #expect(scheduler.scheduled.map(\.messageId) == ["soon", "late"])
    #expect(scheduler.scheduled.map(\.silent) == [true, false])
    work.cancel()
  }

  @Test("no more than the cap is scheduled")
  func capsTheSchedule() async {
    reminders.value = NoteReminderState(
      entries: (0..<(ReminderRules.maxScheduled + 5)).map {
        entry("n\($0)", at: 2_000_000 + Int64($0))
      },
      mutedUntil: nil)
    let work = start()

    #expect(await waitUntil { scheduler.scheduled.count == ReminderRules.maxScheduled })
    #expect(scheduler.scheduled.first?.messageId == "n0")
    work.cancel()
  }

  @Test("a deleted note is taken out of the schedule")
  func followsDeletes() async {
    reminders.value = NoteReminderState(entries: [entry("a", at: 2_000_000)], mutedUntil: nil)
    let work = start()
    #expect(await waitUntil { scheduler.scheduled.count == 1 })

    reminders.value = NoteReminderState(entries: [], mutedUntil: nil)

    #expect(await waitUntil { scheduler.scheduled.isEmpty })
    work.cancel()
  }

  @Test("a muted chat that is unmuted sets the reminders with sound again")
  func followsTheMute() async {
    reminders.value = NoteReminderState(
      entries: [entry("a", at: 2_000_000)], mutedUntil: .max)
    let work = start()
    #expect(await waitUntil { scheduler.scheduled.map(\.silent) == [true] })

    reminders.value = NoteReminderState(entries: reminders.value.entries, mutedUntil: nil)

    #expect(await waitUntil { scheduler.scheduled.map(\.silent) == [false] })
    work.cancel()
  }

  @Test("a one-time reminder is taken off its note a minute after its time, not at it")
  func clearsAfterItFires() async {
    reminders.value = NoteReminderState(entries: [entry("a", at: 1_060_000)], mutedUntil: nil)
    let work = start()
    #expect(await sleeper.waitForSleepers(1))

    wall.now = 1_060_000
    sleeper.advance(by: .milliseconds(30_000))
    #expect(await sleeper.waitForSleepers(1))
    #expect(reminders.value.entries.count == 1)

    wall.now = 1_120_000
    sleeper.advance(by: .milliseconds(30_000))

    #expect(await waitUntil { reminders.value.entries.isEmpty })
    #expect(await waitUntil { scheduler.scheduled.isEmpty })
    work.cancel()
  }

  @Test("a repeating reminder stays on its note after its time")
  func keepsARepeatingOne() async {
    reminders.value = NoteReminderState(
      entries: [entry("a", at: 1_060_000, .daily)], mutedUntil: nil)
    let work = start()
    #expect(await sleeper.waitForSleepers(1))

    wall.now = 1_120_000
    sleeper.advance(by: .milliseconds(30_000))

    #expect(
      await waitUntil { scheduler.scheduled.first?.plan.fireAt == 1_060_000 + 86_400_000 })
    #expect(reminders.value.entries.count == 1)
    work.cancel()
  }

  @Test("a pass just after a reminder's time leaves it on its note and hands it over as due")
  func passInTheGrace() async {
    reminders.value = NoteReminderState(entries: [entry("a", at: 1_060_000)], mutedUntil: nil)
    let work = start()
    #expect(await waitUntil { scheduler.passes > 0 })
    let before = scheduler.passes

    wall.now = 1_060_005
    visibility.emitStart()

    #expect(await waitUntil { scheduler.passes > before })
    #expect(reminders.value.entries.count == 1)
    #expect(scheduler.scheduled.map(\.due) == [true])
    work.cancel()
  }

  @Test("no reminder is set while the chat is hidden, and one is set when it is shown again")
  func hiddenChat() async {
    reminders.value = NoteReminderState(
      entries: [entry("a", at: 2_000_000)], mutedUntil: nil, hidden: true)
    let work = start()
    #expect(await waitUntil { scheduler.passes > 0 })
    #expect(scheduler.scheduled.isEmpty)

    reminders.value = NoteReminderState(entries: [entry("a", at: 2_000_000)], mutedUntil: nil)

    #expect(await waitUntil { scheduler.scheduled.map(\.messageId) == ["a"] })
    work.cancel()
  }

  @Test("the user allowing notifications sets the reminders stored before the answer")
  func grant() async {
    reminders.value = NoteReminderState(entries: [entry("a", at: 2_000_000)], mutedUntil: nil)
    let work = start()
    #expect(await waitUntil { scheduler.passes > 0 })
    let before = scheduler.passes

    #expect(
      await waitUntil {
        prompter.onResult(true)
        return scheduler.passes > before
      })
    work.cancel()
  }

  @Test("a daily reminder that starts days away is set for the days after it as well")
  func followingOccurrences() {
    let day: Int64 = 86_400_000
    let state = NoteReminderState(
      entries: [entry("a", at: 1_000_000 + 3 * day, .daily)], mutedUntil: nil)

    let scheduled = RunNoteRemindersUseCase.scheduled(state, now: 1_000_000)

    #expect(scheduled.map(\.occurrence) == Array(0...ReminderRules.followingOccurrences))
    #expect(scheduled.allSatisfy { $0.plan.repeats == .none })
    #expect(scheduled.map(\.plan.fireAt).sorted() == scheduled.map(\.plan.fireAt))
  }

  @Test("cancelling the use case cancels the run it waits in")
  func cancelledRun() async {
    let (stream, values) = AsyncThrowingStream<Int, any Error>.makeStream()
    let started = OSAllocatedUnfairLock(initialState: false)
    let work = Task {
      try await collectLatest(stream) { _ in
        started.withLock { $0 = true }
        try? await Task.sleep(for: .seconds(3_600))
      }
    }
    values.yield(1)
    #expect(await waitUntil { started.withLock { $0 } })

    work.cancel()

    _ = try? await work.value
  }

  @Test("nothing is read while the session is locked")
  func lockedReadsNothing() async throws {
    usable.usable = false
    reminders.value = NoteReminderState(entries: [entry("a", at: 2_000_000)], mutedUntil: nil)

    try await start().value

    #expect(scheduler.passes == 0)
  }

  @Test("the reminders are set again at each foregrounding")
  func foreground() async {
    let work = start()
    #expect(await waitUntil { visibility.readerCount == 1 })
    let before = scheduler.passes

    visibility.emitStart()

    #expect(await waitUntil { scheduler.passes > before })
    work.cancel()
  }
}
