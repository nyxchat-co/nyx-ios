import NyxFoundation

/// Keeps the scheduled sends following the session while the app is unlocked: the iOS counterpart
/// of nyx-android's `ScheduledSendCoordinator`, with no alarm behind it.
///
/// There is no background job: without the PIN there is no database key, and iOS gives an app no
/// exact wake-up. The work starts when the signed-in shell opens (the session open is awaited),
/// and
/// - sends at once what came due while the app was locked or closed, in order
///   (`SendDueScheduledMessagesUseCase`),
/// - then waits for the earliest scheduled time and sends at it, again whenever that moves (a
///   message is scheduled, moved, sent or deleted),
/// - sends what came due each time the app comes to the foreground, since a suspended process runs
///   no timer.
///
/// The wait is made of slices of at most 30 s against the wall clock, so a phone that
/// slept through a time sends within a slice of waking. Each step checks that the session is still
/// usable and ends the work if not, since a locked app has no key: the next unlock builds the shell,
/// and this, again. Building the use case reaches no database: the repository is resolved when the
/// work starts.
public struct RunScheduledSendUseCase: Sendable {
  private let session: any SessionOpenWaiting
  private let usable: any SessionUsableCheck
  private let scheduled: @Sendable () throws -> any ScheduledMessageRepository
  private let sendDue: SendDueScheduledMessagesUseCase
  private let visibility: any AppVisibility
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>
  private let log: NyxLog

  public init(
    session: any SessionOpenWaiting, usable: any SessionUsableCheck,
    scheduled: @escaping @Sendable () throws -> any ScheduledMessageRepository,
    sendDue: SendDueScheduledMessagesUseCase, visibility: any AppVisibility,
    clock: any NyxClock = SystemClock()
  ) {
    self.init(
      session: session, usable: usable, scheduled: scheduled, sendDue: sendDue,
      visibility: visibility, clock: clock, sleeper: ContinuousClock(),
      log: NyxLog(.chat))
  }

  init(
    session: any SessionOpenWaiting, usable: any SessionUsableCheck,
    scheduled: @escaping @Sendable () throws -> any ScheduledMessageRepository,
    sendDue: SendDueScheduledMessagesUseCase, visibility: any AppVisibility,
    clock: any NyxClock, sleeper: any Clock<Duration>, log: NyxLog
  ) {
    self.session = session
    self.usable = usable
    self.scheduled = scheduled
    self.sendDue = sendDue
    self.visibility = visibility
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
    await pass()
    await withTaskGroup(of: Void.self) { work in
      work.addTask { await watchNextTime() }
      work.addTask { await watchForeground() }
    }
  }

  private func watchNextTime() async {
    do {
      // The repository emits again on every message change: only a move of the time counts
      try await collectLatest(distinctUntilChanged(scheduled().observeNextScheduledAt())) { next in
        guard let next else { return }
        await sendAt(next)
      }
    } catch is CancellationError {
      return
    } catch {
      // The type only. The next unlock builds the shell, and this, again.
      log.error("Scheduled sends not followed: \(errorTypeName(error))")
    }
  }

  /// Waits for `time`, then sends what is due. A newer next time restarts the wait.
  private func sendAt(_ time: Int64) async {
    do {
      try await clock.wait(until: time, sleeper: sleeper)
    } catch {
      return
    }
    // A pass of its own: the claim of its first row moves the next time, and that restart must
    // not cancel the send it follows
    await Task { await pass() }.value
  }

  /// A pass each time the app becomes visible: what came due while the process was suspended goes
  /// at once.
  private func watchForeground() async {
    for await _ in visibility.starts {
      if Task.isCancelled { return }
      await pass()
    }
  }

  /// One failed pass does not end the following of the rows: the next change, or the next
  /// foregrounding, tries again.
  private func pass() async {
    do {
      try await sendDue()
    } catch is CancellationError {
      return
    } catch {
      log.warning("Scheduled send pass failed: \(errorTypeName(error))")
    }
  }
}
