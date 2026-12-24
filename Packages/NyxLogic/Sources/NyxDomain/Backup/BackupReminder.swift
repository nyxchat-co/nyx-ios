import NyxFoundation

/// How often Nyx nudges the user to back up: nyx-android's `BackupReminderInterval`. The raw value
/// is the Kotlin name.
public enum BackupReminderInterval: String, Sendable, Hashable, CaseIterable {
  case off = "OFF"
  case weekly = "WEEKLY"
  case monthly = "MONTHLY"

  /// The days between two reminders; nil when the reminder is off.
  public var days: Int? {
    switch self {
    case .off: nil
    case .weekly: 7
    case .monthly: 30
    }
  }
}

/// The reminder's state: its interval, the last successful backup, and the two instants the
/// decision needs, all in milliseconds since 1970: nyx-android's `BackupReminderSettings`. Plain
/// preferences, readable while the app is locked, because the reminder is planned without a
/// session and holds nothing but times.
public protocol BackupReminderSettings: Sendable {
  /// Monthly until the user chooses otherwise.
  func interval() -> BackupReminderInterval

  func setInterval(_ interval: BackupReminderInterval)

  /// When a backup file last finished (`last_backup_at`), or nil if none ever did.
  func lastBackupAt() -> Int64?

  func setLastBackupAt(_ at: Int64)

  /// When the reminder started counting for a user who never backed up: the first main-screen
  /// visit after setup, or the first look at the Backup section.
  func startedAt() -> Int64?

  func setStartedAt(_ at: Int64)

  /// When the last reminder showed: the instant a planned reminder was set for, once that instant
  /// has passed (`RunBackupReminderUseCase`).
  func lastRemindedAt() -> Int64?

  func setLastRemindedAt(_ at: Int64)

  /// The instant the reminder now set shows at, or nil when none is set. It becomes
  /// `lastRemindedAt` once it has passed, and is dropped, never counted, when the reminder is
  /// taken back or the system refuses it.
  func pendingRemindedAt() -> Int64?

  func setPendingRemindedAt(_ at: Int64)

  func clearPendingRemindedAt()

  /// When a chat last moved to another DID after the last backup (`MarkBackupOutdatedUseCase`), or
  /// nil.
  func outdatedAt() -> Int64?

  func setOutdatedAt(_ at: Int64?)
}

/// What the reminder says when it shows.
public enum ReminderDecision: Sendable, Hashable {
  case nothing

  /// The user never backed up and the interval has passed since the reminder started.
  case neverBackedUp

  case daysSinceBackup(Int)
}

/// When the reminder is due.
public enum BackupReminderPolicy {
  /// The least time between the plan and a reminder that is already due: a reminder due now is
  /// shown this much later, not at once, so one planned while the app is open does not show over
  /// the screen the user is on.
  public static let minimumLead: Int64 = 60_000

  /// Remind once the interval has passed since the last backup, or since the reminder started when
  /// there is none, and at most once per interval.
  ///
  /// A backup that a chat has moved past (`outdatedAt`) is reminded of sooner, once per backup and
  /// a day after the last move, so a run of moves asks once and not after each chat.
  public static func decide(
    now: Int64, interval: BackupReminderInterval, lastBackupAt: Int64?, startedAt: Int64?,
    lastRemindedAt: Int64?, outdatedAt: Int64? = nil
  ) -> ReminderDecision {
    guard let period = period(of: interval) else { return .nothing }
    guard let reference = lastBackupAt ?? startedAt else { return .nothing }
    if let lastBackupAt,
      let due = outdatedDue(
        lastBackupAt: lastBackupAt, lastRemindedAt: lastRemindedAt, outdatedAt: outdatedAt),
      now >= due
    {
      return daysSince(lastBackupAt, now: now)
    }
    // Kotlin's `Long` arithmetic wraps
    if now &- reference < period { return .nothing }
    if let lastRemindedAt, now &- lastRemindedAt < period { return .nothing }
    guard let lastBackupAt else { return .neverBackedUp }
    return daysSince(lastBackupAt, now: now)
  }

  private static func daysSince(_ lastBackupAt: Int64, now: Int64) -> ReminderDecision {
    .daysSinceBackup(Int((now &- lastBackupAt) / StorageDay.milliseconds))
  }

  /// When a backup that a chat has moved past is reminded of; nil when it was already, or none was.
  private static func outdatedDue(
    lastBackupAt: Int64?, lastRemindedAt: Int64?, outdatedAt: Int64?
  ) -> Int64? {
    guard let lastBackupAt, let outdatedAt, (lastRemindedAt ?? .min) < lastBackupAt else {
      return nil
    }
    return outdatedAt &+ StorageDay.milliseconds
  }

  /// The first instant `decide` is not `.nothing` for these settings, or nil when it never is: the
  /// reminder is off, or its count has not started. Android's check runs daily and asks `decide`
  /// each time; the system shows a notification at an instant it is told, so iOS asks for that
  /// instant.
  public static func nextDue(
    interval: BackupReminderInterval, lastBackupAt: Int64?, startedAt: Int64?,
    lastRemindedAt: Int64?, outdatedAt: Int64? = nil
  ) -> Int64? {
    let regular = nextRegular(
      interval: interval, lastBackupAt: lastBackupAt, startedAt: startedAt,
      lastRemindedAt: lastRemindedAt)
    guard interval != .off,
      let outdated = outdatedDue(
        lastBackupAt: lastBackupAt, lastRemindedAt: lastRemindedAt, outdatedAt: outdatedAt)
    else { return regular }
    return min(regular ?? outdated, outdated)
  }

  private static func nextRegular(
    interval: BackupReminderInterval, lastBackupAt: Int64?, startedAt: Int64?,
    lastRemindedAt: Int64?
  ) -> Int64? {
    guard let period = period(of: interval) else { return nil }
    guard let reference = lastBackupAt ?? startedAt else { return nil }
    let afterReference = reference.addingReportingOverflow(period)
    guard !afterReference.overflow else { return nil }
    guard let lastRemindedAt else { return afterReference.partialValue }
    let afterReminder = lastRemindedAt.addingReportingOverflow(period)
    guard !afterReminder.overflow else { return nil }
    return max(afterReference.partialValue, afterReminder.partialValue)
  }

  /// `TimeUnit.DAYS.toMillis(days)`.
  private static func period(of interval: BackupReminderInterval) -> Int64? {
    interval.days.map { Int64($0) * StorageDay.milliseconds }
  }
}

/// Told when a chat moves to another DID: a backup made before that restores the chat on a DID the
/// contact no longer answers. A user who never made a backup has none to redo.
public struct MarkBackupOutdatedUseCase: Sendable {
  private let settings: any BackupReminderSettings
  private let clock: any NyxClock
  private let planner: any BackupReminderPlanning

  public init(
    settings: any BackupReminderSettings, clock: any NyxClock, planner: any BackupReminderPlanning
  ) {
    self.settings = settings
    self.clock = clock
    self.planner = planner
  }

  public func callAsFunction() {
    guard settings.lastBackupAt() != nil else { return }
    settings.setOutdatedAt(clock.currentTimeMillis)
    planner.replan()
  }
}

/// Shows the reminder. It carries no message content.
///
/// Android's daily check posts the notification itself; iOS hands the system the instant to show
/// it at, since nothing of the app runs at that instant.
public protocol BackupReminderNotifier: Sendable {
  /// Sets the reminder to show at `showAt`, in place of the one planned before, and leaves the one
  /// on screen for the user to act on: the one set shows in its place. False when it is not set:
  /// the user does not allow notifications, or the system refuses. It never asks the user for the
  /// permission.
  func schedule(_ decision: ReminderDecision, at showAt: Int64) async -> Bool

  /// Takes the reminder back, the one planned and the one on screen.
  func cancel() async
}

/// The reminder's plan: decides when the next reminder shows and sets it, or takes it back: the
/// part of nyx-android's `RunBackupReminderUseCase` that decides and posts. Returns whether a
/// reminder is set.
///
/// A reminder already due is set for `BackupReminderPolicy.minimumLead` from now. The instant it is
/// set for is kept as the pending instant, and only once the notifier has set it. A plan that
/// finds that instant passed counts the reminder as shown (`lastRemindedAt`); a plan that takes
/// the reminder back, or that the notifier refuses, drops the instant, so a reminder that never
/// showed does not push the next one out, and a user who turns notifications on is reminded then.
///
/// The reminder on screen stays through a plan, since the plan runs at every PIN and the user may
/// not have seen it. It goes when the reminder is taken back, and when a backup was made since it
/// showed.
public struct RunBackupReminderUseCase: Sendable {
  private let settings: any BackupReminderSettings
  private let clock: any NyxClock
  private let notifier: any BackupReminderNotifier

  public init(
    settings: any BackupReminderSettings, clock: any NyxClock, notifier: any BackupReminderNotifier
  ) {
    self.settings = settings
    self.clock = clock
    self.notifier = notifier
  }

  public func callAsFunction() async -> Bool {
    let now = clock.currentTimeMillis
    let interval = settings.interval()
    let lastBackupAt = settings.lastBackupAt()
    let startedAt = settings.startedAt()
    if let pending = settings.pendingRemindedAt(), pending <= now {
      settings.setLastRemindedAt(max(pending, settings.lastRemindedAt() ?? pending))
      settings.clearPendingRemindedAt()
    }
    let lastRemindedAt = settings.lastRemindedAt()
    let outdatedAt = settings.outdatedAt()
    guard
      let due = BackupReminderPolicy.nextDue(
        interval: interval, lastBackupAt: lastBackupAt, startedAt: startedAt,
        lastRemindedAt: lastRemindedAt, outdatedAt: outdatedAt)
    else {
      return await withdraw()
    }
    let showAt = max(due, now &+ BackupReminderPolicy.minimumLead)
    let decision = BackupReminderPolicy.decide(
      now: showAt, interval: interval, lastBackupAt: lastBackupAt, startedAt: startedAt,
      lastRemindedAt: lastRemindedAt, outdatedAt: outdatedAt)
    guard decision != .nothing else { return await withdraw() }
    if let lastBackupAt, let lastRemindedAt, lastBackupAt > lastRemindedAt {
      // The reminder on screen asks for a backup that was made since
      await notifier.cancel()
    }
    guard await notifier.schedule(decision, at: showAt) else {
      settings.clearPendingRemindedAt()
      return false
    }
    settings.setPendingRemindedAt(showAt)
    return true
  }

  /// Takes the reminder back, and with it the instant it was set for.
  private func withdraw() async -> Bool {
    settings.clearPendingRemindedAt()
    await notifier.cancel()
    return false
  }
}

/// Asks for the reminder to be planned again from the settings as they are: what nyx-android's
/// `StorageWorkScheduler.refresh()` does for its WorkManager reminder work.
public protocol BackupReminderPlanning: Sendable {
  /// Returns at once; the plan runs after it.
  func replan()
}

/// `BackupReminderPlanning` over `RunBackupReminderUseCase`, one plan at a time in the order they
/// were asked for: the system's notification center answers asynchronously, so two plans that ran
/// side by side could leave the older one set. Each plan reads the settings as they are when it
/// runs, so the last one reflects the latest change. Safe from any thread.
public final class BackupReminderPlanner: BackupReminderPlanning, Sendable {
  private enum Job: Sendable {
    case plan
    case barrier(CheckedContinuation<Void, Never>)
  }

  private let jobs: AsyncStream<Job>.Continuation

  public init(plan: RunBackupReminderUseCase) {
    let (stream, jobs) = AsyncStream.makeStream(of: Job.self)
    self.jobs = jobs
    Task {
      for await job in stream {
        switch job {
        case .plan: _ = await plan()
        case .barrier(let continuation): continuation.resume()
        }
      }
    }
  }

  deinit {
    jobs.finish()
  }

  public func replan() {
    jobs.yield(.plan)
  }

  /// Returns once every plan asked for before it has run: for the tests, which read the notifier
  /// after.
  func idle() async {
    await withCheckedContinuation { continuation in
      jobs.yield(.barrier(continuation))
    }
  }
}

/// Starts the reminder's count when the user first looks at the Backup section, if nothing started
/// it before.
public struct StartBackupReminderUseCase: Sendable {
  private let settings: any BackupReminderSettings
  private let clock: any NyxClock

  public init(settings: any BackupReminderSettings, clock: any NyxClock) {
    self.settings = settings
    self.clock = clock
  }

  public func callAsFunction() {
    if settings.startedAt() == nil { settings.setStartedAt(clock.currentTimeMillis) }
  }
}

public struct GetBackupReminderIntervalUseCase: Sendable {
  private let settings: any BackupReminderSettings

  public init(settings: any BackupReminderSettings) {
    self.settings = settings
  }

  public func callAsFunction() -> BackupReminderInterval {
    settings.interval()
  }
}

public struct SetBackupReminderIntervalUseCase: Sendable {
  private let settings: any BackupReminderSettings
  private let clock: any NyxClock
  private let scheduler: any StorageWorkScheduler

  public init(
    settings: any BackupReminderSettings, clock: any NyxClock, scheduler: any StorageWorkScheduler
  ) {
    self.settings = settings
    self.clock = clock
    self.scheduler = scheduler
  }

  public func callAsFunction(_ interval: BackupReminderInterval) {
    settings.setInterval(interval)
    if settings.startedAt() == nil { settings.setStartedAt(clock.currentTimeMillis) }
    scheduler.refresh()
  }
}
