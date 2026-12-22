import NyxFoundation

/// Keeps the system's notifications for the reminders equal to the reminders stored on the notes,
/// while the app is unlocked. The notifications fire without the app; this is what sets them.
///
/// Without the PIN there is no database key, so nothing is read before the signed-in shell opens
/// (the session open is awaited). It then follows the stored reminders, which covers a reminder
/// set or removed, a note or chat deleted, the chat muted, and a backup restored or a transfer
/// received, and it runs again
/// - when a reminder's time comes, which takes a one-time reminder off its note and sets a
///   repeating one that the system cannot repeat itself for its next time,
/// - each time the app comes to the foreground, since a suspended process runs no timer,
/// - each time the user allows notifications, since a reminder set before the answer had nothing
///   to be set with.
///
/// The system fires a reminder at its time with no help, and a pass at that very moment must not
/// race it: the timer waits `ReminderRules.fireGrace` past the time, and a pass leaves a reminder
/// alone for that long after its time.
///
/// The system holds at most 64 pending notifications, so the nearest `ReminderRules.maxScheduled`
/// are set and the rest wait for a later pass. A reminder is silent when the chat is muted at its
/// time. Each step checks that the session is still usable and ends the work if not: the next
/// unlock builds the shell, and this, again.
public struct RunNoteRemindersUseCase: Sendable {
  private let session: any SessionOpenWaiting
  private let usable: any SessionUsableCheck
  private let reminders: @Sendable () throws -> any NoteReminderRepository
  private let scheduler: any NoteReminderScheduler
  private let visibility: any AppVisibility
  private let prompter: any NotificationPermissionPrompter
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>
  private let log: NyxLog

  public init(
    session: any SessionOpenWaiting, usable: any SessionUsableCheck,
    reminders: @escaping @Sendable () throws -> any NoteReminderRepository,
    scheduler: any NoteReminderScheduler, visibility: any AppVisibility,
    prompter: any NotificationPermissionPrompter, clock: any NyxClock = SystemClock()
  ) {
    self.init(
      session: session, usable: usable, reminders: reminders, scheduler: scheduler,
      visibility: visibility, prompter: prompter, clock: clock, sleeper: ContinuousClock(),
      log: NyxLog(.chat))
  }

  init(
    session: any SessionOpenWaiting, usable: any SessionUsableCheck,
    reminders: @escaping @Sendable () throws -> any NoteReminderRepository,
    scheduler: any NoteReminderScheduler, visibility: any AppVisibility,
    prompter: any NotificationPermissionPrompter, clock: any NyxClock,
    sleeper: any Clock<Duration>, log: NyxLog
  ) {
    self.session = session
    self.usable = usable
    self.reminders = reminders
    self.scheduler = scheduler
    self.visibility = visibility
    self.prompter = prompter
    self.clock = clock
    self.sleeper = sleeper
    self.log = log
  }

  /// Runs until the caller is cancelled or the session stops being usable.
  ///
  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws {
    try await session.waitUntilSessionOpen()
    if !usable.checkSessionUsable() { return }
    await withTaskGroup(of: Void.self) { work in
      work.addTask { await watchReminders() }
      work.addTask { await watchForeground() }
      work.addTask { await watchGrants() }
    }
  }

  private func watchReminders() async {
    do {
      try await collectLatest(distinctUntilChanged(reminders().observeState())) { state in
        await pass()
        guard let next = nextFire(in: state) else { return }
        do {
          try await clock.wait(until: next + ReminderRules.fireGrace, sleeper: sleeper)
        } catch {
          return
        }
        // A pass of its own: taking a one-time reminder off its note changes the state, and that
        // restart must not cancel the pass it follows
        await Task { await pass() }.value
      }
    } catch is CancellationError {
      return
    } catch {
      log.error("Note reminders not followed: \(errorTypeName(error))")
    }
  }

  private func watchForeground() async {
    for await _ in visibility.starts {
      if Task.isCancelled { return }
      await pass()
    }
  }

  private func watchGrants() async {
    for await _ in prompter.grants {
      if Task.isCancelled { return }
      await pass()
    }
  }

  private func pass() async {
    guard usable.checkSessionUsable() else { return }
    do {
      let now = clock.currentTimeMillis
      let repository = try reminders()
      try await repository.clearFired(before: now - ReminderRules.fireGrace)
      let state = try await repository.state()
      await scheduler.replaceAll(Self.scheduled(state, now: now))
    } catch is CancellationError {
      return
    } catch {
      log.warning("Note reminders pass failed: \(errorTypeName(error))")
    }
  }

  /// What the system is asked to show for `state` at `now`: the nearest reminders, with a
  /// reminder silent when the chat is muted past its time. A reminder whose time came within the
  /// grace is still listed, as `due`, so it is left alone. A repeating reminder the system cannot
  /// repeat is followed by its next `followingOccurrences` times, one-time each, so it goes on
  /// firing while the app stays locked. While the chat is hidden nothing is set: a pending
  /// notification sits in the system's store outside the database, and its identifier and time
  /// would show that the hidden chat has a note with a reminder. Unhiding the chat sets them again.
  static func scheduled(_ state: NoteReminderState, now: Int64) -> [ScheduledNoteReminder] {
    guard !state.hidden else { return [] }
    let from = now - ReminderRules.fireGrace
    return state.entries
      .flatMap { entry -> [ScheduledNoteReminder] in
        guard let plan = ReminderRules.plan(for: entry.reminder, now: from) else { return [] }
        var fires = [plan.fireAt]
        if plan.repeats == .none && entry.reminder.repeats != .none {
          while fires.count <= ReminderRules.followingOccurrences,
            let next = ReminderRules.nextFire(of: entry.reminder, after: fires[fires.count - 1])
          {
            fires.append(next)
          }
        }
        return fires.enumerated().map { index, fireAt in
          ScheduledNoteReminder(
            messageId: entry.messageId, conversationId: entry.conversationId,
            plan: index == 0 ? plan : ReminderPlan(fireAt: fireAt, repeats: .none),
            silent: (state.mutedUntil ?? 0) > fireAt, occurrence: index,
            due: fireAt <= now)
        }
      }
      .sorted { ($0.plan.fireAt, $0.messageId) < ($1.plan.fireAt, $1.messageId) }
      .prefix(ReminderRules.maxScheduled)
      .map { $0 }
  }

  private func nextFire(in state: NoteReminderState) -> Int64? {
    let from = clock.currentTimeMillis - ReminderRules.fireGrace
    return state.entries.compactMap { ReminderRules.nextFire(of: $0.reminder, after: from) }.min()
  }
}
