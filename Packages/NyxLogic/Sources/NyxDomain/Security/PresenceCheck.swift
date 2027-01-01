import Foundation
import NyxFoundation
import os

/// Where the presence state lives: a file readable after the first unlock, so a launch in the
/// background of a locked phone still reads it.
public protocol PresenceStateStore: Sendable {
  /// The stored state, or nil when there is none or it cannot be read.
  func current() -> PresenceState?

  /// Whether the state reached the disk; when it did not, the state on disk stays as it was.
  func save(_ state: PresenceState) -> Bool

  /// Removes the state; false when something is left.
  func delete() -> Bool
}

/// The three clocks, read now.
public protocol PresenceClock: Sendable {
  func now() -> PresenceNow
}

/// What the system is asked to do for the check: the reminders and the next wake-up. The text of a
/// reminder is fixed and says nothing but to unlock the app.
public struct PresencePlan: Sendable, Hashable {
  /// A reminder of one stage: `delayMs` from now, or at once when it is 0 or less.
  public struct Reminder: Sendable, Hashable {
    public let stage: Int
    public let delayMs: Int64

    public init(stage: Int, delayMs: Int64) {
      self.stage = stage
      self.delayMs = delayMs
    }
  }

  public var reminders: [Reminder]
  /// When the system is asked to wake the app for the next look at the clocks.
  public var wakeAfterMs: Int64
  /// The stages whose reminder stays when it is in Notification Centre: every stage once the first
  /// reminder is true, none before it, so an unlock takes them all away.
  public var shownStages: Set<Int>

  public init(reminders: [Reminder], wakeAfterMs: Int64, shownStages: Set<Int> = []) {
    self.reminders = reminders
    self.wakeAfterMs = wakeAfterMs
    self.shownStages = shownStages
  }
}

/// The notifications and the background wake-up of the check. Applying a plan replaces everything
/// an earlier plan asked for, and `apply` and `cancel` take effect in the order they are called.
/// Nothing here logs.
public protocol PresenceScheduler: Sendable {
  func apply(_ plan: PresencePlan)

  /// Removes every reminder, pending and shown, and the wake-up.
  func cancel()
}

/// The crypto-erase of the key vault: needs no PIN and no unlock.
public protocol VaultDestroyer: Sendable {
  func destroy() async
}

/// What a new vault tells the presence check: the account it was counting for is gone.
public protocol PresenceResetting: Sendable {
  /// Turns the check off, durably, and forgets an erase that could not finish. False when the
  /// state on disk could not be set to off.
  @discardableResult
  func reset() -> Bool
}

/// What the resume of a parked session asks the presence check: a return with no PIN is no
/// unlock, so it restarts no count, as Android's return inside the timeout restarts none.
public protocol PresenceLooking: Sendable {
  /// A look at the clocks (`PresenceCheck.check()`), with the erase when it is due.
  ///
  /// - Returns: true when the erase ran or is running, or the first reminder is out, which asks
  ///   for the PIN: the caller must then hold no key.
  func refusesResume() async -> Bool
}

/// What the unlock paths tell the presence check.
public protocol PresenceConfirming: Sendable {
  /// An unlock with the real PIN or biometrics. Before the deadline it restarts the count; after
  /// it the erase wins and nothing is reset.
  ///
  /// - Returns: true when the erase ran or is running: the unlock must then count as failed, and
  ///   the caller must hold no key.
  func confirm() async -> Bool
}

/// What the settings screen shows of a running check.
public struct PresenceStatus: Sendable, Hashable {
  public let interval: PresenceInterval
  /// The wall time of the deadline, as it stands now.
  public let deadlineWallMs: Int64

  public init(interval: PresenceInterval, deadlineWallMs: Int64) {
    self.interval = interval
    self.deadlineWallMs = deadlineWallMs
  }
}

/// The presence check, "erase Nyx if it is not unlocked for the chosen time": nyx-android's
/// `PresenceCheck`. It looks at the clocks at every launch, on a return to the foreground, on the
/// background wake-up, when the clock or the zone changes, and at each unlock. The erase is the
/// vault's crypto-erase first and then the duress erase (`DuressResponse`), with no network call
/// and no trace.
///
/// Two locks, neither held across anything slow. `journal` makes each read-modify-write of the
/// state file one step, so a look that raced an unlock either sees its reset or comes before it and
/// can never write an older count over it; it covers the file and nothing else. `flags` holds the
/// erase's claim and its task, and is never held across any call. The reminders, the wake-up and
/// the lock of an open session happen outside both, after the state is written, and are then
/// checked against the state on disk: when it moved on meanwhile, the reminders are handed over
/// again from it.
///
/// The first look that finds the deadline passed claims the erase, and from then on every entry
/// point returns at once: a second look, a start flow or an unlock never starts a second erase. The
/// claim is released when the erase ends. An erase that completed also deletes the state; one that
/// could not finish keeps it, and the next look finds it overdue and retries.
///
/// The vault, the erase and the session lock are made on demand: a check that is off, or not yet
/// due, builds none of them. This class writes no log line.
public final class PresenceCheck: PresenceConfirming, PresenceResetting {
  /// What a look at the clocks found.
  public enum Check: Sendable, Hashable {
    /// Off, or counting and not due.
    case clear
    /// Due, and this call owns the erase: `erase()` must follow.
    case erase
    /// An erase started by an earlier look is running; `awaitErase()` waits for it.
    case erasing
  }

  private struct Flags {
    var erasing = false
    var task: Task<Bool, Never>?
  }

  private let store: any PresenceStateStore
  private let clock: any PresenceClock
  private let scheduler: any PresenceScheduler
  private let vault: @Sendable () -> any VaultDestroyer
  private let duress: @Sendable () -> any DuressResponse
  private let sessionLock: @Sendable () -> any SessionLocking
  private let holdBackground: @Sendable () -> @Sendable () -> Void
  private let flags = OSAllocatedUnfairLock(initialState: Flags())
  private let journal = NSLock()

  /// One element for each unlock whose count could not be written, so the deadline on disk is
  /// older than the unlock. The screen tells the user.
  public let uncountedUnlocks = EventQueue<Void>(limit: 1)

  /// `holdBackground` asks the system for background time and returns what ends it; the erase
  /// holds it, so a phone that is locked again mid-erase does not suspend it.
  public init(
    store: any PresenceStateStore,
    clock: any PresenceClock,
    scheduler: any PresenceScheduler,
    vault: @escaping @Sendable () -> any VaultDestroyer,
    duress: @escaping @Sendable () -> any DuressResponse,
    sessionLock: @escaping @Sendable () -> any SessionLocking,
    holdBackground: @escaping @Sendable () -> @Sendable () -> Void = { {} }
  ) {
    self.store = store
    self.clock = clock
    self.scheduler = scheduler
    self.vault = vault
    self.duress = duress
    self.sessionLock = sessionLock
    self.holdBackground = holdBackground
  }

  /// A look at the clocks: the launch, a return to the foreground, the background wake-up and a
  /// change of the clock or the zone. A clock change moves the wall anchor at once, so a clock set
  /// forward followed by a reboot counts only the time that passed.
  public func check() -> Check {
    if flags.withLock({ $0.erasing }) { return .erasing }
    let verdict = journal.withLock { () -> Verdict in
      guard let state = readEnabled() else { return .clear }
      let advanced = PresencePolicy.advance(state, now: clock.now())
      if PresencePolicy.isDue(advanced) { return claim() ? .erase : .erasing }
      var checkpoint = advanced
      checkpoint.remindedStage = max(advanced.remindedStage, PresencePolicy.stage(advanced))
      let saved = store.save(checkpoint)
      return .counting(
        checkpoint, remindedBefore: advanced.remindedStage, onDisk: saved ? checkpoint : state)
    }
    switch verdict {
    case .clear: return .clear
    case .erase: return .erase
    case .erasing: return .erasing
    case .counting(let checkpoint, let remindedBefore, let onDisk):
      follow(checkpoint, remindedBefore: remindedBefore, onDisk: onDisk)
      return .clear
    }
  }

  /// `check()` and, when it found the deadline passed, the erase; a look that finds an erase
  /// running waits for it. True when this call erased.
  @discardableResult
  public func checkAndErase() async -> Bool {
    switch check() {
    case .clear: return false
    case .erase: return await erase()
    case .erasing:
      _ = await awaitErase()
      return false
    }
  }

  /// The erase of a look that returned `.erase`: the vault first, which leaves the data
  /// unreadable, then the rest of the phone. The state file goes last and only after a clean
  /// erase; a phone that refused part of it (a Keychain that is locked) keeps the state, and the
  /// next look finds it overdue and retries. Called again while it runs, it waits for the same
  /// erase.
  ///
  /// - Returns: whether the erase completed.
  public func erase() async -> Bool {
    let task = flags.withLock { flags -> Task<Bool, Never> in
      if let running = flags.task { return running }
      let created = Task { [self] in await runErase() }
      flags.task = created
      return created
    }
    return await task.value
  }

  /// Waits for the erase that is running, if one is; true when it completed.
  public func awaitErase() async -> Bool {
    guard let task = flags.withLock({ $0.task }) else { return false }
    return await task.value
  }

  private func runErase() async -> Bool {
    let end = holdBackground()
    defer { end() }
    await vault().destroy()
    let done = await duress().run()
    if done {
      journal.withLock { _ = store.delete() || store.save(.off) }
      scheduler.cancel()
    }
    flags.withLock { flags in
      flags.erasing = false
      flags.task = nil
    }
    return done
  }

  public func confirm() async -> Bool {
    if flags.withLock({ $0.erasing }) { return true }
    let outcome = journal.withLock { () -> Confirmation in
      guard let state = readEnabled() else { return .reset }
      let now = clock.now()
      let advanced = PresencePolicy.advance(state, now: now)
      if PresencePolicy.isDue(advanced) { return claim() ? .erase : .erasing }
      let confirmed = PresencePolicy.confirm(advanced, now: now)
      // The write is tried twice. When neither lands the state on disk is the old one, and the
      // reminders follow that state, so the two never disagree
      if store.save(confirmed) || store.save(confirmed) {
        return .confirmed(confirmed)
      }
      return .notWritten(advanced, onDisk: state)
    }
    switch outcome {
    case .reset:
      return false
    case .erasing:
      return true
    case .erase:
      _ = await erase()
      return true
    case .confirmed(let state):
      settle(state, remindedBefore: 0, onDisk: state)
      return false
    case .notWritten(let advanced, let onDisk):
      uncountedUnlocks.send(())
      settle(advanced, remindedBefore: advanced.remindedStage, onDisk: onDisk)
      return false
    }
  }

  /// Turns the check on, changes its interval or turns it off, after the PIN step-up. Counts as a
  /// confirmation. False when the state could not be written; nothing changes then.
  @discardableResult
  public func configure(enabled: Bool, interval: PresenceInterval) -> Bool {
    if flags.withLock({ $0.erasing }) { return false }
    guard enabled else {
      guard journal.withLock({ store.delete() }) else { return false }
      scheduler.cancel()
      return true
    }
    let state: PresenceState? = journal.withLock {
      let now = clock.now()
      let state = PresenceState(
        enabled: true, intervalMs: interval.millis, usedMs: 0, anchorElapsedMs: now.elapsedMs,
        anchorBoot: now.boot, anchorWallMs: now.wallMs, remindedStage: 0)
      return store.save(state) ? state : nil
    }
    guard let state else { return false }
    settle(state, remindedBefore: 0, onDisk: state)
    return true
  }

  /// The check as the settings screen shows it, or nil when it is off.
  public func status() -> PresenceStatus? {
    let read = journal.withLock { () -> (PresenceState, PresenceNow)? in
      guard let state = readEnabled() else { return nil }
      return (state, clock.now())
    }
    guard let (state, now) = read else { return nil }
    let advanced = PresencePolicy.advance(state, now: now)
    let left = advanced.intervalMs - advanced.usedMs
    let (deadline, overflow) = now.wallMs.addingReportingOverflow(left)
    return PresenceStatus(
      interval: PresenceInterval.fromMillisOrDefault(advanced.intervalMs),
      deadlineWallMs: overflow ? (left < 0 ? 0 : Int64.max) : deadline)
  }

  /// A new vault was made: the check of the account before it must neither erase this one nor
  /// keep a claim on it. The state is set to off on disk; deleted when that cannot be written.
  @discardableResult
  public func reset() -> Bool {
    let written = journal.withLock { store.save(.off) || store.delete() }
    flags.withLock { flags in
      if flags.task == nil { flags.erasing = false }
    }
    scheduler.cancel()
    return written
  }

  // MARK: - Steps

  private enum Verdict {
    case clear, erase, erasing
    case counting(PresenceState, remindedBefore: Int, onDisk: PresenceState)
  }

  private enum Confirmation {
    case reset, erase, erasing
    case confirmed(PresenceState)
    case notWritten(PresenceState, onDisk: PresenceState)
  }

  /// Takes the erase's claim; false when another look has it. Called under `journal`.
  private func claim() -> Bool {
    flags.withLock { flags in
      if flags.erasing { return false }
      flags.erasing = true
      return true
    }
  }

  /// Under `journal`.
  private func readEnabled() -> PresenceState? {
    guard let state = store.current()?.sanitized(), state.enabled else { return nil }
    return state
  }

  /// The state on disk as read, enabled or not; nil when there is none. Under `journal`.
  private func readEnabledOrOff() -> PresenceState? { store.current()?.sanitized() }

  /// A look that found the check counting: the reminders and the wake-up handed to the system, and
  /// an open session locked once the first reminder is out, so the lock screen is the prompt.
  private func follow(_ checkpoint: PresenceState, remindedBefore: Int, onDisk: PresenceState) {
    let stage = settle(checkpoint, remindedBefore: remindedBefore, onDisk: onDisk)
    if stage >= 1 { sessionLock().onLocked() }
  }

  /// Hands the system the plan of `state` (the reminders follow the state on disk, `onDisk`, which
  /// is older than `state` when its write failed) and checks the state on disk afterwards: when an
  /// unlock, a change of the setting or another look moved it on while the plan was being handed
  /// over, the plan of the state now on disk is handed over, until the two agree. Returns the
  /// reminder stage of the state that agreed, 0 when the check is off by then.
  @discardableResult
  private func settle(_ state: PresenceState, remindedBefore: Int, onDisk: PresenceState) -> Int {
    var applied = state
    var before = remindedBefore
    var expected = onDisk
    for _ in 0..<4 {
      scheduler.apply(plan(for: applied, remindedBefore: before))
      let now = journal.withLock { readEnabledOrOff() }
      if now == expected { return PresencePolicy.stage(applied) }
      guard let now, now.enabled else {
        scheduler.cancel()
        return 0
      }
      applied = now
      before = now.remindedStage
      expected = now
    }
    return PresencePolicy.stage(applied)
  }

  /// What the system is asked to do for `state`: each reminder whose time is ahead at its time, the
  /// highest one whose time has passed and was not out before at once, and the next wake-up. From
  /// the first reminder on, what is in Notification Centre stays: after a restart iOS delivers the
  /// planned ones before any look, and taking them away would leave nothing until the next stage.
  private func plan(for state: PresenceState, remindedBefore: Int) -> PresencePlan {
    let interval = state.effectiveIntervalMs
    let current = PresencePolicy.stage(state)
    let leads = PresencePolicy.reminderLeads(intervalMs: interval)
    let reminders = leads.enumerated().compactMap { index, lead -> PresencePlan.Reminder? in
      let stage = index + 1
      let delay = interval - lead - state.usedMs
      if delay > 0 { return PresencePlan.Reminder(stage: stage, delayMs: delay) }
      // A lower stage that has passed too says nothing more: posting it would bring several at once
      if stage == current && stage > remindedBefore {
        return PresencePlan.Reminder(stage: stage, delayMs: 0)
      }
      return nil
    }
    let shown = current >= 1 ? Set(1...leads.count) : []
    return PresencePlan(
      reminders: reminders, wakeAfterMs: PresencePolicy.nextTickDelay(state), shownStages: shown)
  }
}

extension PresenceCheck: PresenceLooking {
  public func refusesResume() async -> Bool {
    switch check() {
    case .clear:
      let stage = journal.withLock {
        readEnabled().map { PresencePolicy.stage(PresencePolicy.advance($0, now: clock.now())) }
      }
      return (stage ?? 0) >= 1
    case .erase:
      _ = await erase()
    case .erasing:
      _ = await awaitErase()
    }
    return true
  }
}
