import Foundation
import NyxTestSupport
import Testing

@testable import FeatureLock
@testable import NyxDomain

/// The app lock at its deadline (`docs/protocols/push.md`, "What a woken app does"), end to end:
/// `AppLockObserver` with a real `AuthenticationStateManager` and `AppLockPolicy`, the session's
/// collaborators the `NyxTestSupport` fakes (`SessionFixture`). Ported from nyx-android's
/// `AppLockDeadlineTest`.
///
/// The `TestClock` stands in for the clock the timer waits on, Android's test scheduler, and
/// `elapsedRealtime` for the monotonic clock the deadline is measured on: the boot reading, plus
/// the test clock's time, plus `stalled`, the time the timer never saw, as a suspended process's
/// or a deep sleep's.
///
/// Two Android tests have no counterpart: "should lock at the deadline but close only when an
/// engaged call ends" and "should not report the session closing to the socket while an engaged
/// call defers the close". The app has no calls, so nothing defers the close, which always
/// follows the lock at once (`docs/parity.md`).
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class AppLockDeadlineTests {
  /// Any non-zero reading, so no test relies on the clock starting at zero.
  private static let bootMs: Int64 = 7_200_000
  private static let timeoutMs: Int64 = 60_000

  private let session = SessionFixture()
  private let clock = TestClock()
  private let timeline = Timeline()
  private let timeout = StateValue(AppLockTimeout.oneMinute)
  private let timeoutUnreadable = StateValue(false)
  /// What the monotonic clock reads beyond the test clock's time: the boot reading, and then the
  /// time stalled.
  private let stalled = StateValue(Duration.zero)

  private lazy var observer = makeObserver()
  private let backgroundTime = FakeBackgroundTime()
  private let protectedData = FakeProtectedData()
  private let lifecycle = FakeAppLockLifecycleSource()
  private let answeredCall = BackupWorkHold()

  init() {
    let timeline = timeline
    session.cleanup.stub { $0.onLocked = { timeline.record("cleanup") } }
    session.webSocketRepository.stub { $0.disconnect = { timeline.record("disconnect") } }
    session.naviaRepository.stub { $0.close = { timeline.record("navia cleanup") } }
  }

  @Test("should lock and then close the session at the deadline while the app is in the background")
  func locksAndClosesAtTheDeadline() async throws {
    // Given a session left in the background
    try await signIn()
    observer.onBackground()

    // When the app stays away for a millisecond short of the timeout
    await advanceTime(byMs: Self.timeoutMs - 1)

    // Then nothing has happened yet
    #expect(!session.manager.isLocked)
    #expect(timeline.events.isEmpty)

    // When the deadline passes, the app still in the background
    await advanceTime(byMs: 1)

    // Then the lock fired (login screen, cleanups) and the close followed (socket, Navia)
    #expect(session.manager.isLocked)
    #expect(!session.manager.isAuthenticated)
    #expect(timeline.events == ["navigateToLogin", "cleanup", "disconnect", "navia cleanup"])

    // And the message notifications wait in Notification Center for the PIN
    #expect(session.clearer.cleared.isEmpty)
  }

  @Test("should cancel the deadline when the app returns before it")
  func returnCancelsTheDeadline() async throws {
    // Given
    try await signIn()
    observer.onBackground()
    await advanceTime(byMs: Self.timeoutMs / 2)

    // When the app comes back, and then stays in the foreground well past the old deadline
    observer.onForeground()
    await advanceTime(byMs: 10 * Self.timeoutMs)

    // Then the session is still open
    #expect(!session.manager.isLocked)
    #expect(session.manager.isAuthenticated)
    #expect(observer.isSessionUsable)
    #expect(timeline.events.isEmpty)
  }

  @Test("should count the deadline from the latest trip to the background")
  func latestTripCounts() async throws {
    // Given a short trip away, then a second one
    try await signIn()
    observer.onBackground()
    await advanceTime(byMs: Self.timeoutMs / 2)
    observer.onForeground()
    observer.onBackground()

    // When the second trip lasts a millisecond short of the timeout
    await advanceTime(byMs: Self.timeoutMs - 1)

    // Then the first trip's time did not count
    #expect(!session.manager.isLocked)

    // And the lock lands at the second trip's deadline
    await advanceTime(byMs: 1)
    #expect(session.manager.isLocked)
  }

  @Test("should show the PIN screen when the app returns after the deadline")
  func returnAfterTheDeadline() async throws {
    // Given the deadline passed while the app was away
    try await signIn()
    observer.onBackground()
    await advanceTime(byMs: Self.timeoutMs)

    // When the app comes back
    observer.onForeground()
    await runCurrent()

    // Then the login screen the lock queued in the background is the one shown, and the return
    // neither queues another nor locks again
    #expect(navigations == 1)
    #expect(session.disconnects == 1)
    #expect(!observer.isSessionUsable)
  }

  @Test("should still lock at the foregrounding when the timer could not run")
  func returnLocksWhenTheTimerDidNotRun() async throws {
    // Given the deadline passed while the process could not run its timer
    try await signIn()
    observer.onBackground()
    stalled.value += .milliseconds(Self.timeoutMs)

    // When the app comes back
    observer.onForeground()
    await runCurrent()

    // Then the return locks, as the backstop it was before the timer existed
    #expect(navigations == 1)
    #expect(session.manager.isLocked)
    #expect(!session.manager.isAuthenticated)
  }

  @Test("should report the session unusable past the deadline even when the timer did not run")
  func unusablePastTheDeadline() async throws {
    // Given a session in the background, inside the timeout
    try await signIn()
    observer.onBackground()
    await advanceTime(byMs: Self.timeoutMs / 2)
    #expect(observer.isSessionUsable)

    // When the deadline passes while the process is suspended, so its timer has not run
    stalled.value += .milliseconds(Self.timeoutMs)

    // Then the predicate already says no, before any lock has run
    #expect(!session.manager.isLocked)
    #expect(!observer.isSessionUsable)

    // And an entry point's check locks there and then
    #expect(!observer.checkLockDeadline())
    #expect(session.manager.isLocked)
    #expect(navigations == 1)

    // And the close follows, once
    await runCurrent()
    #expect(!session.manager.isAuthenticated)
    #expect(session.disconnects == 1)
    #expect(session.naviaCleanups == 1)
    #expect(navigations == 1)

    // And the timer that runs again reaches the deadline too, and does nothing more
    clock.advance(by: FeatureConstants.appLockDeadlineRecheck)
    await runCurrent()
    #expect(!observer.isDeadlineTimerArmed)
    #expect(session.disconnects == 1)
    #expect(navigations == 1)
  }

  @Test("should leave the session alone when an entry point checks inside the timeout")
  func entryPointInsideTheTimeout() async throws {
    // Given
    try await signIn()
    observer.onBackground()
    await advanceTime(byMs: Self.timeoutMs - 1)

    // When / Then
    #expect(observer.checkLockDeadline())
    #expect(observer.checkSessionUsable())
    #expect(!session.manager.isLocked)
    #expect(navigations == 0)
  }

  @Test("should lock soon after the device wakes from a deep sleep that ran past the deadline")
  func deepSleepPastTheDeadline() async throws {
    // Given ten seconds in the background, then an hour the timer's waits did not count
    try await signIn()
    observer.onBackground()
    await advanceTime(byMs: 10_000)
    stalled.value += .milliseconds(3_600_000)

    // When the process has run again for one recheck interval
    clock.advance(by: FeatureConstants.appLockDeadlineRecheck)
    await runCurrent()

    // Then the timer has seen the deadline, instead of waiting out the 50 s it had left
    #expect(session.manager.isLocked)
    #expect(session.disconnects == 1)
  }

  @Test("should close the session once whatever reaches the deadline")
  func closesOnce() async throws {
    // Given the timer locked the session in the background
    try await signIn()
    observer.onBackground()
    await advanceTime(byMs: Self.timeoutMs)

    // When an entry point checks and then the app comes back
    observer.checkLockDeadline()
    observer.onForeground()
    await advanceTime(byMs: Self.timeoutMs)

    // Then everything ran exactly once
    #expect(navigations == 1)
    #expect(session.cleanup.calls.filter { $0 == .onLocked }.count == 1)
    #expect(session.disconnects == 1)
    #expect(session.naviaCleanups == 1)
  }

  @Test("should lock at the deadline of the shortest timeout")
  func shortestTimeout() async throws {
    // Given
    timeout.value = .thirtySeconds
    try await signIn()
    observer.onBackground()

    // When / Then
    await advanceTime(byMs: AppLockTimeout.thirtySeconds.millis - 1)
    #expect(!session.manager.isLocked)
    await advanceTime(byMs: 1)
    #expect(session.manager.isLocked)
  }

  @Test("should hold the session through the longest timeout until its deadline")
  func longestTimeout() async throws {
    // Given
    timeout.value = .fifteenMinutes
    try await signIn()
    observer.onBackground()

    // When / Then
    await advanceTime(byMs: AppLockTimeout.fifteenMinutes.millis - 1)
    #expect(!session.manager.isLocked)
    #expect(observer.isSessionUsable)
    await advanceTime(byMs: 1)
    #expect(session.manager.isLocked)
    #expect(!observer.isSessionUsable)
  }

  @Test("should not lock in the background when no session is open")
  func noSessionInTheBackground() async {
    // Given onboarding, which opens no session until Terms are accepted
    session.manager.setSetupCompletedState(false)
    observer.onBackground()

    // When
    await advanceTime(byMs: 2 * Self.timeoutMs)

    // Then
    #expect(!session.manager.isLocked)
    #expect(!observer.checkLockDeadline())
    #expect(timeline.events.isEmpty)
  }

  @Test(
    "should lock at the socket's deadline check when the timer has not run, and report the session closing"
  )
  func socketCheckLocks() async throws {
    // Given a session in the background whose deadline passed while its timer could not run
    try await signIn()
    observer.onBackground()
    stalled.value += .milliseconds(Self.timeoutMs)

    // When the socket, redialling on wake or decoding a frame, checks the deadline
    let closing = observer.lockIfDeadlinePassed()

    // Then it locked there and then, once, and the close follows
    #expect(closing)
    #expect(session.manager.isLocked)
    #expect(navigations == 1)
    await session.settle()
    #expect(!session.manager.isAuthenticated)
    #expect(session.disconnects == 1)
    #expect(observer.lockIfDeadlinePassed())
    #expect(navigations == 1)
  }

  @Test("should let the socket dial at login while Navia is still opening")
  func socketDialsAtLogin() async throws {
    // Given a PIN just entered in the foreground, Navia still initialising
    let naviaOpening = TestGate()
    session.naviaRepository.stub { $0.initialize = { try await naviaOpening.wait() } }
    session.manager.setSetupCompletedState(true)
    session.keyGate.load(.testKeys())
    try await session.manager.onLoginSuccess()

    // When / Then - not usable yet, but not closing either, so the login's dial goes ahead
    #expect(!observer.isSessionUsable)
    #expect(!observer.lockIfDeadlinePassed())
    #expect(!session.manager.isLocked)

    naviaOpening.open()
    await session.settle()
  }

  @Test("should report the session usable only while Navia is open")
  func usableOnlyWhileNaviaIsOpen() async throws {
    // Given
    try await signIn()

    // When / Then - Navia closed under the session, where Android stubs isNaviaReady false
    #expect(observer.isSessionUsable)
    await session.naviaInitializer.cleanupOnLogout()
    #expect(!observer.isSessionUsable)
  }

  // MARK: - Not on Android

  @Test("should lock at once in the background when the timeout cannot be read")
  func unreadableTimeoutLocks() async throws {
    // Given a session, and a timeout the store cannot answer
    try await signIn()
    timeoutUnreadable.value = true

    // When the app goes to the background
    observer.onBackground()
    await runCurrent()

    // Then the check fails closed: the timer locks and the close follows, with no time passed
    #expect(session.manager.isLocked)
    #expect(!session.manager.isAuthenticated)
    #expect(navigations == 1)
    #expect(!observer.isSessionUsable)
  }

  // MARK: - A session that starts while the app is away

  @Test(
    "a session that starts behind a locked phone, or with no background time, is closed",
    arguments: [(true, true), (false, false)])
  func aSessionThatStartsAwayIsClosed(deviceLocked: Bool, timeGranted: Bool) async throws {
    // Given the app went away while the PIN was still being checked
    backgroundTime.grants = timeGranted
    observer.start(lifecycle: lifecycle)
    lifecycle.send(.background)
    if deviceLocked { protectedData.change(available: false) }

    // When the check ends and the session starts
    try await startTheSession()

    // Then it parks at once: no keys, and a return inside the deadline asks no PIN
    #expect(session.manager.isParked)
    #expect(!session.manager.isAuthenticated)
    #expect(!session.keyGate.isOpen)
  }

  @Test("a session that starts with the phone unlocked and background time held stays open")
  func aSessionThatStartsWithTimeHeldStays() async throws {
    observer.start(lifecycle: lifecycle)
    lifecycle.send(.background)

    try await startTheSession()

    #expect(!session.manager.isLocked)
    #expect(session.keyGate.isOpen)
  }

  @Test("an answered call keeps the keys behind a locked phone until it is over")
  func anAnsweredCallKeepsTheKeys() async throws {
    // Given a call answered on the phone, which then locked while the PIN was checked
    observer.start(lifecycle: lifecycle)
    lifecycle.send(.background)
    protectedData.change(available: false)
    answeredCall.acquire()

    // When the session starts
    try await startTheSession()

    // Then the call has its keys
    #expect(!session.manager.isLocked)
    #expect(session.keyGate.isOpen)

    // And a hold that passes to another owner of the call closes nothing
    let time = backgroundTime
    answeredCall.release()
    await waitForTheHandover()
    #expect(time.begun == time.ended.count + 1)
    answeredCall.acquire()
    clock.advance(by: AppLockObserver.callHandover)
    #expect(await waitUntil { time.begun == time.ended.count })
    #expect(session.keyGate.isOpen)

    // And once it is over the session closes
    answeredCall.release()
    await waitForTheHandover()
    clock.advance(by: AppLockObserver.callHandover)
    let manager = session.manager
    let gate = session.keyGate
    #expect(await waitUntil { manager.isParked && !gate.isOpen })
  }

  /// Waits until the observer waits out the time the calls' hold may pass to another owner.
  private func waitForTheHandover() async {
    let clock = clock
    let isWaiting = await waitUntil {
      clock.deadlines.contains(clock.now.advanced(by: AppLockObserver.callHandover))
    }
    #expect(isWaiting)
  }

  /// The end of a PIN check: the unlock loads the keys and the session starts.
  private func startTheSession() async throws {
    session.manager.setSetupCompletedState(true)
    let gate = session.keyGate
    _ = try await session.manager.unlockAndStartSession(
      unlock: {
        gate.load(.testKeys())
        return true
      },
      opened: { $0 })
    await session.settle()
  }

  // MARK: - Fixtures

  /// How many times the login screen was queued.
  private var navigations: Int { timeline.events.filter { $0 == "navigateToLogin" }.count }

  /// The observer as Android's test builds it: the real policy, its clock the boot reading plus
  /// the test clock's time plus `stalled`.
  private func makeObserver() -> AppLockObserver {
    let timeline = timeline
    let timeout = timeout
    let timeoutUnreadable = timeoutUnreadable
    let clock = clock
    let stalled = stalled
    let base = ContinuousClock.now
    let observer = AppLockObserver(
      session: session.manager,
      appLockPolicy: AppLockPolicy(),
      navigateToLogin: { timeline.record("navigateToLogin") },
      getAppLockTimeout: {
        if timeoutUnreadable.value { throw KotlinException("timeout unreadable") }
        return timeout.value
      },
      monotonicNow: { base.advanced(by: clock.now.offset + stalled.value) },
      wallNow: { Date(timeIntervalSince1970: 1_700_000_000) },
      timerClock: clock,
      backgroundTime: backgroundTime,
      protectedData: protectedData,
      receipts: RecordingDeliveredReceiptQueue(),
      workHold: BackupWorkHold(),
      answeredCallHold: answeredCall
    )
    // The observer counts from the reading it was made at; from here on it reads the boot time.
    stalled.value = .milliseconds(Self.bootMs)
    return observer
  }

  /// Opens a fully authenticated session the way a returning user does, in the foreground, and
  /// lets the login's Navia initialise and notification permission request finish.
  private func signIn() async throws {
    try await session.signIn()
  }

  /// Android's `advanceTimeBy(ms)` then `runCurrent()`.
  private func advanceTime(byMs ms: Int64) async {
    clock.advance(by: .milliseconds(ms))
    await runCurrent()
  }

  /// Android's `runCurrent()`: the timer runs to its next wait or its end, and a lock's teardown
  /// to its end.
  private func runCurrent() async {
    let observer = observer
    let clock = clock
    let manager = session.manager
    #expect(
      await waitUntil {
        (!observer.isDeadlineTimerArmed || clock.sleeperCount > 0)
          && manager.runningJobCount == 0
      }, "the timer or the lock's teardown did not settle")
  }
}
