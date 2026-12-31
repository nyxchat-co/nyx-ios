import Foundation
import NyxDomain
import os

/// When the app last went to the background: the monotonic instant the lock deadline is measured
/// from, and the wall-clock time beside it.
public struct AppLockBackgrounding: Sendable, Hashable {
  /// The instant on `ContinuousClock`, which counts while the device sleeps, as Android's
  /// `elapsedRealtime` does, and which nobody can set.
  public let monotonic: ContinuousClock.Instant

  /// The time on the wall clock. The deadline never reads it, as the user can set the wall clock.
  /// The observer writes it to its `AppLockBackgroundStore`, for a process that dies in the
  /// background: an instant of `ContinuousClock` means nothing once the process or the device
  /// restarts, a wall time does. It outlives the process only when the composition root backs the
  /// store with persistent storage (S13); the in-memory default dies with it.
  public let wall: Date

  public init(monotonic: ContinuousClock.Instant, wall: Date) {
    self.monotonic = monotonic
    self.wall = wall
  }
}

/// Locks the app at its lock deadline: the moment it has been in the background for the timeout
/// the user picked in Settings (`docs/protocols/push.md`, "What a woken app does").
///
/// Threat model: see `AppLockPolicy`. This class is the platform-facing half: it owns the clock,
/// the lifecycle subscription, the deadline timer and the navigation side effect; `AppLockPolicy`
/// owns the rule. The lock itself, and the session close that follows it, are
/// `AuthenticationStateManager.onLocked()`'s.
///
/// Behaviour:
/// - `onBackground()` (`didEnterBackgroundNotification`, Android's `onStop`) records the monotonic
///   time and arms the deadline timer. When the deadline passes, the timer locks the session and
///   queues the login screen (`navigateToLogin`), while the app is still in the background.
/// - `onForeground()` (`willEnterForegroundNotification`, Android's `onStart`) cancels the timer
///   and asks `AppLockPolicy` whether the deadline passed anyway, against the timeout read fresh
///   on every check, which happens when the timer could not run in time. If it did, and the
///   session is still open, it locks there and then. It is the deadline check of the foreground,
///   so the composition root starts this observer before anything else that acts on the return to
///   the foreground, such as the mediator socket's liveness monitor.
/// - `lockIfDeadlinePassed()` (`LockDeadlineCheck`) is the same check for the mediator socket,
///   which runs it before each dial attempt and each inbound frame, on its own threads.
/// - `checkLockDeadline()` is the same check again for the entry points that run before anything
///   else, such as the notification service and the attachment transfers
///   (`checkSessionUsable()`). `isSessionUsable` is the predicate it leaves behind.
/// - The wall time of each trip to the background goes to an `AppLockBackgroundStore` as the app
///   leaves, and is cleared after the check at its return; `start(lifecycle:)` reads what a
///   previous process left there (`backgroundedBeforeLaunch`), the trip it never came back from,
///   for the composition root's restore after process death (S13).
///
/// - A lock always locks the screens. While a backup or a transfer holds the work
///   (`BackupWorkHold`), only the close of the session waits: it runs the moment the last holder
///   releases, so the database is not closed under the work.
///
/// The deadline is the user's timeout, as on Android. Android's alarm closes the keys at the
/// deadline even in a frozen process; iOS has no such wake, so the session is closed before every
/// suspension, and parked (`AppLockSession.park(closeAfter:)`) so a return inside the timeout still
/// asks no PIN (`docs/parity.md`, IA2):
/// - **The device locks** while the app is in the background (`ProtectedDataSource`), or the app
///   leaves with the device locking: at once.
/// - **The background time runs out** (`AppLockBackgroundTime`, some 30 s), or the system grants
///   none.
///
/// The park closes the session as the lock does and leaves a one-time ticket: the data keys sealed
/// under a key only this process holds. The login screen shows in place of the stack
/// (`parkScreens`), which keeps the screens aside. `onForeground()` is the one place that redeems
/// the ticket (`resumeParked`), and only after the deadline check: inside the deadline the session
/// and the screens come back, past it the lock gives the ticket up and the PIN follows. No push,
/// call or background wake resumes. With the deadline less than `expiryLockMargin` away there is
/// nothing to resume into, and the session locks instead. A process iOS ends in the background
/// takes the ticket's key with it, and the new one starts on the login screen.
///
/// The timer waits on `ContinuousClock`, as the deadline is measured; a process iOS suspends in
/// the background runs no timer, so the wait is capped at
/// `FeatureConstants.appLockDeadlineRecheck` and the check comes soon after the process runs
/// again, as on Android after a deep sleep. Until then, `isSessionUsable` already reads false, and
/// the socket's own check locks first if a redial or a delivery comes sooner.
///
/// Cases that deliberately do not lock:
/// - **First cold start.** `backgroundedAt` is nil until the process has been in the background
///   once, and `AppLockPolicy.shouldLock` returns false for nil.
/// - **Onboarding.** `AuthenticationStateManager.isFullyAuthenticated()` is false until onboarding
///   is complete, so `onLocked()` finds no session, and going to the background mid-setup returns the
///   user to where they were.
/// - **Already on the login screen.** There `isAuthenticated` is false, which fails the same
///   guard: there is no session left to lock, and no second navigation is queued. The same holds
///   when the timer locked the session in the background: the login screen it queued is the one
///   the return to the foreground shows.
///
/// A session that starts while the app is in the background, as when a PIN check outlasts the
/// trip there, is closed the same way at once if the device is locked or no background time is
/// held, and after the call where one is answered or on (`onSessionStarted()`).
///
/// An engaged call (preparing, offered, accepting, connecting, active or reconnecting) holds the
/// close back like a backup does (`BackupWorkHold`): the screens lock, the call stays up, and the
/// close runs when the call ends (`docs/protocols/calls.md`, "On the device"). A ringing call, an
/// unlocking one and a fetching one hold nothing: the close runs and the generic ring continues
/// from memory.
///
/// The observer logs nothing itself: `AuthenticationStateManager.onLocked()` logs the lock.
public final class AppLockObserver: LockDeadlineCheck, SessionUsableCheck, Sendable {
  private struct State: Sendable {
    var backgroundedAt: AppLockBackgrounding?
    /// The timer armed by the last `onBackground()`, until it ends or is cancelled.
    var deadlineTimer: Task<Void, Never>?
    /// Counts the timers armed, so a timer that ends clears `deadlineTimer` only while it is the
    /// current one.
    var timerGeneration = 0
    var isObserving = false
    /// What `start(lifecycle:)` read from the store: a trip the previous process never came back
    /// from.
    var backgroundedBeforeLaunch: Date?
    /// The token of the background task the last `onBackground()` took, until it ends.
    var backgroundTimeToken: Int?
    /// Whether the device is locked or locking, from the protected data's last change: the
    /// notification comes seconds before `ProtectedDataSource.isAvailable` turns false.
    var isDeviceLocked = false
    /// True while a resume of the parked session runs, so a second return does not start another.
    var isResuming = false
    /// A close before a suspension that came while a resume ran, which runs once the resume ends.
    var isCloseOwed = false
  }

  private let session: any AppLockSession
  private let appLockPolicy: any AppLockDeciding
  private let navigateToLogin: @Sendable () -> Void
  private let parkScreens: @Sendable () -> Void
  private let resumeParked: @MainActor @Sendable () async -> Void
  private let getAppLockTimeout: @Sendable () throws -> AppLockTimeout
  private let monotonicNow: @Sendable () -> ContinuousClock.Instant
  private let wallNow: @Sendable () -> Date
  private let timerClock: any Clock<Duration>
  private let backgroundStore: any AppLockBackgroundStore
  /// The background time the lock closes the keys in before the suspension. Read by the wiring
  /// test, which checks that the container hands the observer the app's.
  let backgroundTime: any AppLockBackgroundTime
  /// The `delivered` receipts owed, flushed when the background time is up: the lock that
  /// follows empties the queue. Read by the wiring test, which checks that the container hands
  /// the observer the app's.
  let receipts: any DeliveredReceiptQueue
  /// Whether the device is locked, which closes the session of an app in the background. Read by
  /// the wiring test, which checks that the container hands the observer the app's.
  let protectedData: any ProtectedDataSource
  /// How long the close of a lock may keep the background task, which the system ends the app
  /// over when it is kept past the expiration.
  static let closeGrace = Duration.seconds(4)
  /// How near the deadline must be for the close before a suspension to lock rather than park: a
  /// deadline further away leaves time for a return that asks no PIN.
  static let expiryLockMargin = Duration.seconds(10)
  /// How long the calls' hold stays let go before the call counts as over: a ring that turns out to
  /// be a group call's passes from one owner to the next.
  static let callHandover = Duration.seconds(1)
  /// The work the lock waits for. Read by the wiring test, which checks that the container hands
  /// the observer the hold its screens take.
  let workHold: BackupWorkHold
  /// Held while a call is answered or on. Read by the wiring test, which checks that the
  /// container hands the observer the hold its calls take.
  let answeredCallHold: BackupWorkHold
  /// The instant the policy's timestamps count from: the monotonic time this observer was made.
  private let origin: ContinuousClock.Instant
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// `navigateToLogin` queues the login screen in place of the whole stack, Android's
  /// `navigateAndClearStack(LOGIN)`. It runs on the thread of the check that locked, the main
  /// actor or the socket's, so it only queues the navigation and returns. `parkScreens` queues the
  /// login screen at a park and keeps the screens aside; `resumeParked` resumes the parked session
  /// and puts them back. `backgroundStore` keeps the wall time of the last trip to the background;
  /// the default keeps it in memory only. `workHold` has no default: an observer made without the
  /// app's hold would let the lock run mid-backup.
  public convenience init(
    authenticationStateManager: AuthenticationStateManager,
    appLockPolicy: AppLockPolicy = AppLockPolicy(),
    navigateToLogin: @escaping @Sendable () -> Void,
    parkScreens: @escaping @Sendable () -> Void,
    resumeParked: @escaping @MainActor @Sendable () async -> Void,
    getAppLockTimeoutUseCase: GetAppLockTimeoutUseCase,
    backgroundStore: any AppLockBackgroundStore = InMemoryAppLockBackgroundStore(),
    backgroundTime: any AppLockBackgroundTime = UnlimitedAppLockBackgroundTime(),
    protectedData: any ProtectedDataSource = AlwaysAvailableProtectedData(),
    receipts: any DeliveredReceiptQueue,
    workHold: BackupWorkHold,
    answeredCallHold: BackupWorkHold
  ) {
    self.init(
      session: authenticationStateManager,
      appLockPolicy: appLockPolicy,
      navigateToLogin: navigateToLogin,
      parkScreens: parkScreens,
      resumeParked: resumeParked,
      getAppLockTimeout: { try getAppLockTimeoutUseCase() },
      monotonicNow: { .now },
      wallNow: { Date() },
      timerClock: ContinuousClock(),
      backgroundStore: backgroundStore,
      backgroundTime: backgroundTime,
      protectedData: protectedData,
      receipts: receipts,
      workHold: workHold,
      answeredCallHold: answeredCallHold
    )
  }

  /// The test seam: the session and the policy as protocols, and the clocks. `monotonicNow` is
  /// the clock the deadline is measured on, `timerClock` the one the timer waits on.
  init(
    session: any AppLockSession,
    appLockPolicy: any AppLockDeciding,
    navigateToLogin: @escaping @Sendable () -> Void,
    parkScreens: @escaping @Sendable () -> Void = {},
    resumeParked: @escaping @MainActor @Sendable () async -> Void = {},
    getAppLockTimeout: @escaping @Sendable () throws -> AppLockTimeout,
    monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant,
    wallNow: @escaping @Sendable () -> Date,
    timerClock: any Clock<Duration>,
    backgroundStore: any AppLockBackgroundStore = InMemoryAppLockBackgroundStore(),
    backgroundTime: any AppLockBackgroundTime = UnlimitedAppLockBackgroundTime(),
    protectedData: any ProtectedDataSource = AlwaysAvailableProtectedData(),
    receipts: any DeliveredReceiptQueue,
    workHold: BackupWorkHold,
    answeredCallHold: BackupWorkHold
  ) {
    self.session = session
    self.appLockPolicy = appLockPolicy
    self.navigateToLogin = navigateToLogin
    self.parkScreens = parkScreens
    self.resumeParked = resumeParked
    self.getAppLockTimeout = getAppLockTimeout
    self.monotonicNow = monotonicNow
    self.wallNow = wallNow
    self.timerClock = timerClock
    self.backgroundStore = backgroundStore
    self.backgroundTime = backgroundTime
    self.protectedData = protectedData
    self.receipts = receipts
    self.workHold = workHold
    self.answeredCallHold = answeredCallHold
    self.origin = monotonicNow()
  }

  /// When the app last went to the background, or nil while it is in the foreground or has not
  /// been in the background yet.
  ///
  /// Safe to read from any thread.
  public var backgroundedAt: AppLockBackgrounding? { state.withLock { $0.backgroundedAt } }

  /// The wall time of a trip to the background that a previous process never came back from, as
  /// `start(lifecycle:)` read it from the store, or nil when there was none or the observer has
  /// not started. A record the store could not read is `Date.distantPast`: a trip long past, so a
  /// check against it fails closed.
  ///
  /// Safe to read from any thread.
  public var backgroundedBeforeLaunch: Date? {
    state.withLock { $0.backgroundedBeforeLaunch }
  }

  /// `sessionUsable` (`docs/protocols/push.md`, "What a woken app does"): Navia is open, the
  /// session is authenticated and not locked, and the lock deadline has not passed. It reads false
  /// past the deadline even before any lock ran, as when the timer of a suspended process has not
  /// fired yet. The one predicate for work that uses the open keys outside a screen the user is
  /// looking at.
  ///
  /// Safe to read from any thread.
  public var isSessionUsable: Bool {
    session.isSessionOpen() && !isDeadlinePassed(backgroundedAtTimestamp())
  }

  /// The deadline check for the entry points that run it before anything else
  /// (`docs/protocols/push.md`, "What a woken app does"; see the class comment). When the deadline
  /// has passed but no lock ran yet, because the timer could not run in time, it locks now: the
  /// session is locked when this returns, the login screen is queued, and the close follows.
  ///
  /// Safe to call from any thread.
  ///
  /// - Returns: `isSessionUsable` after the check.
  @discardableResult
  public func checkLockDeadline() -> Bool {
    lockIfOverdue()
    return isSessionUsable
  }

  /// `checkLockDeadline()`, for the transfer jobs (`SessionUsableCheck`).
  public func checkSessionUsable() -> Bool { checkLockDeadline() }

  /// The mediator socket's deadline check (`LockDeadlineCheck`): it locks the way
  /// `checkLockDeadline()` does, and reports whether the session is closing after a lock rather
  /// than whether it is usable, so a dial at login, with Navia still opening, goes ahead. While a
  /// hold keeps the close back (an engaged call, a backup) the session is not closing yet: the
  /// socket keeps working, and a call's relay, ice-servers request and re-AUTH go through
  /// (`docs/protocols/calls.md`, "On the device").
  ///
  /// Safe to call from any thread.
  public func lockIfDeadlinePassed() -> Bool {
    lockIfOverdue()
    return session.isClosingAfterLock() && !workHold.isActive
  }

  /// Starts following the app's lifecycle, after reading what a previous process left in the
  /// store (`backgroundedBeforeLaunch`). Idempotent; the composition root calls it once, before it
  /// starts anything else that acts on the return to the foreground.
  @MainActor
  public func start(lifecycle: any AppLockLifecycleSource) {
    let alreadyObserving = state.withLock { state in
      defer { state.isObserving = true }
      return state.isObserving
    }
    if alreadyObserving { return }
    let leftBehind: Date?
    do {
      leftBehind = try backgroundStore.load()
    } catch {
      leftBehind = .distantPast
    }
    state.withLock { $0.backgroundedBeforeLaunch = leftBehind }
    session.onSessionStarted { [self] in onSessionStarted() }
    lifecycle.observe { [self] event in
      switch event {
      case .background: onBackground()
      case .foreground: onForeground()
      }
    }
    let isDeviceLocked = !protectedData.isAvailable
    state.withLock { $0.isDeviceLocked = isDeviceLocked }
    protectedData.observe { [self] available in onProtectedDataChange(available: available) }
  }

  /// The app went to the background. A device that is locking already, as when the button locks
  /// it with the app on screen, closes the session now (`closeBeforeSuspension()`).
  @MainActor
  func onBackground() {
    let backgroundedAt = AppLockBackgrounding(monotonic: monotonicNow(), wall: wallNow())
    let isDeviceLocked = state.withLock { state in
      state.backgroundedAt = backgroundedAt
      return state.isDeviceLocked
    }
    backgroundStore.save(backgroundedAt.wall)
    armDeadlineTimer(timestamp(of: backgroundedAt))
    takeBackgroundTime()
    if isDeviceLocked { closeBeforeSuspension() }
  }

  /// The device locked or was unlocked. Locking it while the app is in the background closes the
  /// session at once, whatever the timeout: a locked phone holds no keys of a process that runs.
  @MainActor
  func onProtectedDataChange(available: Bool) {
    let inBackground = state.withLock { state in
      state.isDeviceLocked = !available
      return state.backgroundedAt != nil
    }
    if !available && inBackground { closeBeforeSuspension() }
  }

  /// A session started, as when a PIN check ends after the app left the foreground. With the
  /// device locked, or no background time held, nothing later would close it before the
  /// suspension, so it closes now. A call that is answered or on needs the keys, and the process
  /// runs while it does: the close then waits for the call to be over.
  @MainActor
  func onSessionStarted() {
    guard isAboutToBeSuspended else { return }
    if !answeredCallHold.isActive { return closeStartedSession() }
    let timerClock = timerClock
    Task { @MainActor [self] in
      while true {
        await answeredCallHold.untilIdle()
        // A call that ends behind a locked phone leaves the process little time of its own
        let token = takeBackgroundTimeIfNone()
        try? await timerClock.sleep(for: Self.callHandover)
        if !answeredCallHold.isActive { break }
        // The call goes on, so the expiry of this time must not close its session
        if let token { endBackgroundTime(token) }
      }
      if isAboutToBeSuspended { closeStartedSession() }
    }
  }

  private var isAboutToBeSuspended: Bool {
    state.withLock {
      $0.backgroundedAt != nil && ($0.isDeviceLocked || $0.backgroundTimeToken == nil)
    }
  }

  /// `closeBeforeSuspension()`, in background time of its own when none is held.
  @MainActor
  private func closeStartedSession() {
    _ = takeBackgroundTimeIfNone()
    closeBeforeSuspension()
  }

  /// Takes background time in the background when none is held, and returns its token, or nil
  /// when none was taken.
  @MainActor
  private func takeBackgroundTimeIfNone() -> Int? {
    guard state.withLock({ $0.backgroundedAt != nil && $0.backgroundTimeToken == nil }),
      let token = backgroundTime.begin(expiration: { [self] in backgroundTimeExpired() })
    else { return nil }
    state.withLock { $0.backgroundTimeToken = token }
    return token
  }

  /// Ends the task of `token`, when it is still the one held.
  @MainActor
  private func endBackgroundTime(_ token: Int) {
    let isHeld = state.withLock { $0.backgroundTimeToken == token }
    if isHeld { endBackgroundTime() }
  }

  /// Asks the system for time to run in the background, so the receipts owed can be sent before
  /// the session closes, and a deadline inside that time locks while the process runs. A system
  /// that grants none gets the close at once.
  @MainActor
  private func takeBackgroundTime() {
    endBackgroundTime()
    guard let token = backgroundTime.begin(expiration: { [self] in backgroundTimeExpired() })
    else {
      closeBeforeSuspension()
      return
    }
    state.withLock { $0.backgroundTimeToken = token }
  }

  /// The system took the background time back: send the receipts owed, which the socket, still
  /// open, can carry, then close the session before the suspension, and give the task back once
  /// the close has run, the deadline timer's too. Nothing is done after the flush when the app
  /// came back meanwhile.
  @MainActor
  private func backgroundTimeExpired() {
    let token = state.withLock { $0.backgroundTimeToken }
    guard token != nil else { return }
    Task { @MainActor [self] in
      try? await receipts.flushNow()
      guard state.withLock({ $0.backgroundTimeToken == token }) else { return }
      closeBeforeSuspension()
    }
  }

  /// Closes the session before iOS suspends the process with the keys in its memory: parks it, so
  /// a return inside the deadline asks no PIN, or locks it when the deadline is less than
  /// `expiryLockMargin` away. Keeps the background task until the close has run.
  ///
  /// While a resume runs, the session is neither open nor closed: the close waits for the resume
  /// to end, and the background task is kept for it.
  @MainActor
  private func closeBeforeSuspension() {
    let isResuming = state.withLock { state in
      if state.isResuming { state.isCloseOwed = true }
      return state.isResuming
    }
    if isResuming { return }
    guard let backgroundedAt = backgroundedAtTimestamp() else { return }
    let left = appLockPolicy.timeUntilLock(
      backgroundedAt: backgroundedAt, now: nowTimestamp(), timeoutMs: timeoutMs())
    if .milliseconds(left) < Self.expiryLockMargin { lock() } else { park() }
    endBackgroundTimeAfterClose()
  }

  /// Locks now, in the background, and keeps the background task until the close has run.
  @MainActor
  private func lockBeforeSuspension() {
    lock()
    endBackgroundTimeAfterClose()
  }

  /// Ends the background task once the close of a lock has run, or after `closeGrace`, whichever
  /// comes first. Does nothing when no task is held.
  @MainActor
  private func endBackgroundTimeAfterClose() {
    guard state.withLock({ $0.backgroundTimeToken != nil }) else { return }
    let session = session
    let timerClock = timerClock
    Task { @MainActor [self] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await session.awaitLockClose() }
        group.addTask { try? await timerClock.sleep(for: Self.closeGrace) }
        await group.next()
        group.cancelAll()
      }
      endBackgroundTime()
    }
  }

  /// Ends the background task, when one is held.
  @MainActor
  private func endBackgroundTime() {
    let token = state.withLock { state in
      defer { state.backgroundTimeToken = nil }
      return state.backgroundTimeToken
    }
    if let token { backgroundTime.end(token) }
  }

  /// The app came back to the foreground.
  @MainActor
  func onForeground() {
    let backgroundedAt = state.withLock { state in
      state.deadlineTimer?.cancel()
      state.deadlineTimer = nil
      // Consume it either way: once in the foreground the clock restarts from the next
      // onBackground, so a short trip away cannot accumulate against an earlier long one.
      defer { state.backgroundedAt = nil }
      return state.backgroundedAt
    }

    endBackgroundTime()

    // The deadline first: past it the lock gives the ticket up before anything could redeem it
    if isDeadlinePassed(backgroundedAt.map(timestamp(of:))) {
      lock()
    } else if session.isParked {
      resume()
    }

    // After the check: the trip is over, so a later launch finds no trip left behind.
    backgroundStore.clear()
  }

  /// Resumes the parked session, once at a time, and then runs the close a new trip to the
  /// background owes meanwhile.
  @MainActor
  private func resume() {
    let alreadyResuming = state.withLock { state in
      defer { state.isResuming = true }
      return state.isResuming
    }
    if alreadyResuming { return }
    Task { @MainActor [self] in
      await resumeParked()
      let isCloseOwed = state.withLock { state in
        defer {
          state.isResuming = false
          state.isCloseOwed = false
        }
        return state.isCloseOwed && state.backgroundedAt != nil
      }
      if isCloseOwed { closeBeforeSuspension() }
    }
  }

  /// Locks at the deadline of the trip to the background that began at `backgroundedAt`.
  ///
  /// The time left is read from the policy on every pass, against the timeout as it is then, and
  /// each wait is capped at `FeatureConstants.appLockDeadlineRecheck` (see the class comment).
  /// `onForeground()` cancels the timer; a lock it reaches after another entry point already
  /// locked does nothing.
  @MainActor
  private func armDeadlineTimer(_ backgroundedAt: Int64) {
    let generation = state.withLock { state in
      state.deadlineTimer?.cancel()
      state.timerGeneration += 1
      return state.timerGeneration
    }
    let timer = Task { @MainActor [self] in
      defer {
        state.withLock { state in
          if state.timerGeneration == generation { state.deadlineTimer = nil }
        }
      }
      while true {
        let left = appLockPolicy.timeUntilLock(
          backgroundedAt: backgroundedAt, now: nowTimestamp(), timeoutMs: timeoutMs())
        if left == 0 { break }
        do {
          try await timerClock.sleep(
            for: min(.milliseconds(left), FeatureConstants.appLockDeadlineRecheck))
        } catch {
          // Cancelled by onForeground or the next onBackground.
          return
        }
      }
      lockBeforeSuspension()
    }
    // The timer starts a main-actor turn later, so it is stored before it can end.
    state.withLock { $0.deadlineTimer = timer }
  }

  /// Whether a deadline timer is armed and has not ended: a test seam, for the tests that let the
  /// timer run to its next wait or its end.
  var isDeadlineTimerArmed: Bool { state.withLock { $0.deadlineTimer != nil } }

  /// Locks now when the deadline of the current trip to the background has passed. In the
  /// foreground it reads neither the clock nor the timeout: the socket runs this on every inbound
  /// frame.
  private func lockIfOverdue() {
    guard let backgroundedAt = backgroundedAtTimestamp() else { return }
    if isDeadlinePassed(backgroundedAt) { lock() }
  }

  private func isDeadlinePassed(_ backgroundedAt: Int64?) -> Bool {
    appLockPolicy.shouldLock(
      backgroundedAt: backgroundedAt, now: nowTimestamp(), timeoutMs: timeoutMs())
  }

  /// The user's choice, read on every check rather than cached: Settings can shorten the timeout
  /// while the app is running, and a stale longer value would keep the session unlocked past the
  /// point the user asked for. A timeout that cannot be read is 0, which locks at once: the check
  /// fails closed.
  private func timeoutMs() -> Int64 {
    (try? getAppLockTimeout())?.millis ?? 0
  }

  private func backgroundedAtTimestamp() -> Int64? {
    backgroundedAt.map(timestamp(of:))
  }

  private func timestamp(of backgroundedAt: AppLockBackgrounding) -> Int64 {
    AppLockPolicy.timestamp(of: backgroundedAt.monotonic, since: origin)
  }

  private func nowTimestamp() -> Int64 {
    AppLockPolicy.timestamp(of: monotonicNow(), since: origin)
  }

  /// Parks the session and shows the login screen, with the screens kept aside for the resume. A
  /// park that could leave no ticket has locked: the login screen replaces the stack, as at a lock.
  private func park() {
    if !session.park(closeAfter: workHold) { return }
    if session.isParked { parkScreens() } else { navigateToLogin() }
  }

  private func lock() {
    // Lock first, synchronously: a second check that reaches the deadline, from the timer or
    // another entry point, then finds the session locked and queues no second navigation.
    if !session.onLocked(closeAfter: workHold) { return }

    // navigateToLogin only queues the navigation, so it returns at once. In the foreground the
    // authenticated screen is replaced on this frame; in the background the login screen is what
    // the user comes back to. The cleanups and the close run after this, on the main actor.
    navigateToLogin()
  }
}
