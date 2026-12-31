import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import FeatureLock

/// `AppLockObserver`'s wiring at the return to the foreground. Ported from nyx-android's
/// `AppLockObserverTest`.
///
/// The clock and the deadline timer are not exercised here: `AppLockPolicy` owns the timing rule
/// and has its own exhaustive tests, and `AppLockDeadlineTests` drives the timer, the entry-point
/// check and the lock's two halves on a test clock. What matters at this level is who gets asked,
/// in what order, and which guards suppress the lock. The session and the policy are recording
/// fakes where Android mocks them. The timer each `onBackground()` arms waits on a `TestClock` no
/// test moves, as Android's never runs because no test advances the scheduler.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AppLockObserverTests {
  private let session = RecordingAppLockSession()
  private let appLockPolicy = RecordingAppLockPolicy()
  private let timeline = Timeline()
  /// Unless a test says otherwise, the user is on the shipped default.
  private let timeout = StateValue(AppLockTimeout.oneMinute)
  private let timeoutFailure = StateValue(false)
  private let wallNow = StateValue(Date(timeIntervalSince1970: 1_700_000_000))
  /// The store behind the observer, which a simulated relaunch hands the next observer.
  private let backgroundStore = RecordingAppLockBackgroundStore()
  private let receipts = RecordingDeliveredReceiptQueue()
  /// What a resume waits on while `resumeHeld` is true.
  private let resumeGate = TestGate()
  private let resumeHeld = StateValue(false)

  private func observer(
    workHold: BackupWorkHold = BackupWorkHold(), clock: TestClock = TestClock(),
    backgroundTime: any AppLockBackgroundTime = UnlimitedAppLockBackgroundTime(),
    protectedData: any ProtectedDataSource = AlwaysAvailableProtectedData()
  ) -> AppLockObserver {
    let timeline = timeline
    let timeout = timeout
    let timeoutFailure = timeoutFailure
    let wallNow = wallNow
    let session = session
    let resumeGate = resumeGate
    let resumeHeld = resumeHeld
    session.onLockedHook = { timeline.record("onLocked") }
    session.parkHook = { timeline.record("park") }
    receipts.onFlush { timeline.record("flush") }
    return AppLockObserver(
      session: session,
      appLockPolicy: appLockPolicy,
      navigateToLogin: { timeline.record("navigateToLogin") },
      parkScreens: { timeline.record("parkScreens") },
      resumeParked: {
        timeline.record("resume")
        if resumeHeld.value { try? await resumeGate.wait() }
        session.resumed()
      },
      getAppLockTimeout: {
        if timeoutFailure.value { throw KotlinException("timeout unreadable") }
        return timeout.value
      },
      monotonicNow: { .now },
      wallNow: { wallNow.value },
      timerClock: clock,
      backgroundStore: backgroundStore,
      backgroundTime: backgroundTime,
      protectedData: protectedData,
      receipts: receipts,
      workHold: workHold,
      answeredCallHold: BackupWorkHold()
    )
  }

  @Test("should lock the session and navigate to login when the timeout has elapsed")
  func locksAndNavigates() {
    // Given a backgrounded session that has timed out
    appLockPolicy.shouldLockAnswer = true
    session.onLockedAnswer = true
    let observer = observer()

    // When the process is backgrounded and comes back
    observer.onBackground()
    observer.onForeground()

    // Then the session is locked, and the login screen replaces the stack straight away
    #expect(timeline.events == ["onLocked", "navigateToLogin"])
  }

  @Test("should not navigate when there is no session to lock")
  func noSessionToLock() {
    // Given onboarding is incomplete, the user is already sitting on the login screen, or the
    // deadline timer locked the session while the app was away
    appLockPolicy.shouldLockAnswer = true
    session.onLockedAnswer = false
    let observer = observer()

    // When
    observer.onBackground()
    observer.onForeground()

    // Then no redundant navigation is queued
    #expect(timeline.events == ["onLocked"])
  }

  @Test("should not lock when the timeout has not elapsed")
  func insideTheTimeout() {
    // Given a momentary trip away from the app
    appLockPolicy.shouldLockAnswer = false
    let observer = observer()

    // When
    observer.onBackground()
    observer.onForeground()

    // Then
    #expect(timeline.events.isEmpty)
    #expect(session.onLockedCalls == 0)
  }

  @Test("should report no background timestamp on a cold start")
  func coldStart() {
    // Given a process that has never been backgrounded
    appLockPolicy.shouldLockAnswer = false
    let observer = observer()

    // When the first foreground event arrives with no preceding onBackground
    observer.onForeground()

    // Then the policy is asked with a nil timestamp, which never locks
    #expect(appLockPolicy.shouldLockCalls.map(\.backgroundedAt) == [nil])
    #expect(timeline.events.isEmpty)
  }

  @Test("should hand the policy the timeout the user chose in Settings")
  func chosenTimeout() {
    // Given the user shortened the window to 30 seconds
    appLockPolicy.shouldLockAnswer = false
    timeout.value = .thirtySeconds
    let observer = observer()

    // When
    observer.onBackground()
    observer.onForeground()

    // Then the persisted value is what the rule is evaluated against, not the constant
    #expect(appLockPolicy.shouldLockCalls.map(\.timeoutMs) == [AppLockTimeout.thirtySeconds.millis])
  }

  @Test("should fall back to the shipped default when the user has never chosen a timeout")
  func defaultTimeout() {
    // Given the preference has never been written, so the use case returns the default
    appLockPolicy.shouldLockAnswer = false
    timeout.value = .defaultTimeout
    let observer = observer()

    // When
    observer.onBackground()
    observer.onForeground()

    // Then
    #expect(appLockPolicy.shouldLockCalls.map(\.timeoutMs) == [AppLockPolicy.defaultTimeoutMs])
  }

  @Test("should re-read the timeout on every foregrounding so a change in Settings takes effect")
  func timeoutReadEachTime() {
    // Given a session that starts on the long window
    appLockPolicy.shouldLockAnswer = false
    timeout.value = .fifteenMinutes
    let observer = observer()
    observer.onBackground()
    observer.onForeground()

    // When the user shortens it and backgrounds the app again
    timeout.value = .thirtySeconds
    observer.onBackground()
    observer.onForeground()

    // Then the second evaluation uses the new, shorter value. Caching it at construction would
    // leave the session unlocked past the point the user asked for.
    #expect(
      appLockPolicy.shouldLockCalls.map(\.timeoutMs) == [
        AppLockTimeout.fifteenMinutes.millis, AppLockTimeout.thirtySeconds.millis,
      ])
  }

  @Test("should clear the background timestamp after evaluating it")
  func timestampConsumed() {
    // Given a foreground round trip has already been evaluated
    appLockPolicy.shouldLockAnswer = false
    let observer = observer()
    observer.onBackground()
    observer.onForeground()

    // When the app is foregrounded again without being backgrounded in between
    observer.onForeground()

    // Then the second evaluation starts from nil rather than accumulating against the earlier
    // trip
    #expect(appLockPolicy.shouldLockCalls.count == 2)
    #expect(appLockPolicy.shouldLockCalls[0].backgroundedAt != nil)
    #expect(appLockPolicy.shouldLockCalls[1].backgroundedAt == nil)
    #expect(observer.backgroundedAt == nil)
  }

  // MARK: - Not on Android

  @Test("should hand the policy no timeout at all when the timeout cannot be read")
  func unreadableTimeout() {
    // Given a timeout the store cannot answer
    appLockPolicy.shouldLockAnswer = false
    timeoutFailure.value = true
    let observer = observer()

    // When
    observer.onBackground()
    observer.onForeground()

    // Then the rule runs against a timeout of 0, which the policy locks on at once (fail closed;
    // `AppLockDeadlineTests` locks with the real policy)
    #expect(appLockPolicy.shouldLockCalls.map(\.timeoutMs) == [0])
  }

  @Test("should keep the wall time of the trip to the background beside its monotonic instant")
  func backgroundedAtWallTime() {
    // Given
    let observer = observer()
    let before = ContinuousClock.now

    // When
    observer.onBackground()

    // Then
    let backgroundedAt = observer.backgroundedAt
    #expect(backgroundedAt?.wall == wallNow.value)
    #expect(backgroundedAt.map { $0.monotonic >= before } == true)
  }

  @Test("should save the wall time of each trip to the background in the store")
  func savesAtBackground() {
    // Given
    let observer = observer()

    // When
    observer.onBackground()

    // Then
    #expect(backgroundStore.calls == [.save(wallNow.value)])
    #expect(backgroundStore.stored == wallNow.value)
  }

  @Test("should clear the store after the check at the return to the foreground")
  func clearsAfterTheCheck() {
    // Given
    appLockPolicy.shouldLockAnswer = true
    session.onLockedAnswer = true
    let store = backgroundStore
    let timeline = timeline
    store.onClear = { timeline.record("clear") }
    let observer = observer()
    observer.onBackground()

    // When
    observer.onForeground()

    // Then - the check ran and locked first, then the record went
    #expect(timeline.events == ["onLocked", "navigateToLogin", "clear"])
    #expect(store.stored == nil)
  }

  @Test("should read the trip a previous process never came back from, after a relaunch")
  func readsAfterRelaunch() {
    // Given - a process that went to the background and died there
    appLockPolicy.shouldLockAnswer = false
    observer().onBackground()
    let leftBehind = wallNow.value

    // When - the next process starts its observer over the same store
    wallNow.value = leftBehind.addingTimeInterval(3_600)
    let relaunched = observer()
    #expect(relaunched.backgroundedBeforeLaunch == nil)
    let lifecycle = FakeAppLockLifecycleSource()
    relaunched.start(lifecycle: lifecycle)

    // Then - it reports that trip, and has no trip of its own
    #expect(relaunched.backgroundedBeforeLaunch == leftBehind)
    #expect(relaunched.backgroundedAt == nil)

    // When it comes to the foreground
    lifecycle.send(.foreground)

    // Then - the record is cleared after the check, and the launch fact stays
    #expect(backgroundStore.stored == nil)
    #expect(relaunched.backgroundedBeforeLaunch == leftBehind)

    // When the process after that starts
    let next = observer()
    next.start(lifecycle: FakeAppLockLifecycleSource())

    // Then - no trip was left behind
    #expect(next.backgroundedBeforeLaunch == nil)
  }

  @Test("should count a record the store cannot read as a trip long past")
  func unreadableRecord() {
    // Given
    backgroundStore.loadFails = true
    let observer = observer()

    // When
    observer.start(lifecycle: FakeAppLockLifecycleSource())

    // Then - fail closed: never "no trip at all"
    #expect(observer.backgroundedBeforeLaunch == .distantPast)
  }

  @Test("should keep the record in memory by default, for the life of the process only")
  func inMemoryStore() throws {
    let store = InMemoryAppLockBackgroundStore()
    let wall = Date(timeIntervalSince1970: 1_700_000_000)

    #expect(try store.load() == nil)
    store.save(wall)
    #expect(try store.load() == wall)
    store.clear()
    #expect(try store.load() == nil)
  }

  /// Lets the work queued on the main actor run, for the checks that something has not happened.
  private func letQueuedWorkRun() async {
    for _ in 0..<50 { await Task.yield() }
  }

  @Test("should lock the screens while a backup or transfer runs and hand the hold to the close")
  func locksTheScreensWhileTheWorkRuns() {
    appLockPolicy.shouldLockAnswer = true
    session.onLockedAnswer = true
    let hold = BackupWorkHold()
    let observer = observer(workHold: hold)
    observer.start(lifecycle: FakeAppLockLifecycleSource())
    hold.acquire()

    observer.onBackground()
    observer.onForeground()

    #expect(timeline.events == ["onLocked", "navigateToLogin"])
    #expect(session.closeHolds == [true])
  }

  @Test("should not report the session closing to the socket while a hold defers the close")
  func socketKeepsWorkingWhileTheCloseIsHeld() {
    // Given a locked session whose close an engaged call holds back
    session.closingAfterLock = true
    let hold = BackupWorkHold()
    let observer = observer(workHold: hold)
    hold.acquire()

    // Then the socket may still relay, ask for ice servers and re-AUTH
    #expect(!observer.lockIfDeadlinePassed())

    // When the call ends and the close runs, nothing new starts
    hold.release()
    #expect(observer.lockIfDeadlinePassed())
  }

  @Test("should follow the lifecycle it is started on, once")
  func startFollowsTheLifecycle() {
    // Given
    appLockPolicy.shouldLockAnswer = false
    let lifecycle = FakeAppLockLifecycleSource()
    let observer = observer()

    // When it is started twice, and the app goes to the background and back
    observer.start(lifecycle: lifecycle)
    observer.start(lifecycle: lifecycle)
    lifecycle.send(.background)
    #expect(observer.backgroundedAt != nil)
    lifecycle.send(.foreground)

    // Then it subscribed once, and the return was checked once, against the trip
    #expect(lifecycle.observerCount == 1)
    #expect(appLockPolicy.shouldLockCalls.count == 1)
    #expect(appLockPolicy.shouldLockCalls[0].backgroundedAt != nil)
    #expect(observer.backgroundedAt == nil)
  }
}

// MARK: - Background time (IA2)

extension AppLockObserverTests {
  @Test("should take background time as the app leaves the foreground and give it back on return")
  func takesAndEndsBackgroundTime() {
    // Given
    appLockPolicy.shouldLockAnswer = false
    let time = FakeBackgroundTime()
    let observer = observer(backgroundTime: time)

    // When
    observer.onBackground()

    // Then a task is held
    #expect(time.begun == 1)
    #expect(time.ended.isEmpty)

    // When the app comes back
    observer.onForeground()

    // Then it is given back
    #expect(time.ended == [1])
  }

  @Test(
    "should send the receipts and park when the time is up far from the deadline, the device locked or not",
    arguments: [true, false])
  func parksWhenTheTimeIsUp(deviceLocked: Bool) async {
    // Given a deadline a minute away
    appLockPolicy.shouldLockAnswer = false
    let time = FakeBackgroundTime()
    let protectedData = FakeProtectedData()
    protectedData.isAvailable = !deviceLocked
    let observer = observer(backgroundTime: time, protectedData: protectedData)
    observer.onBackground()

    // When the expiration handler runs
    time.expire()

    // Then the receipts go first, then the park, and the task goes back after the close
    #expect(await waitUntil { time.ended == [1] })
    #expect(timeline.events == ["flush", "park", "parkScreens"])
    #expect(session.onLockedCalls == 0)
    #expect(session.closeHolds == [false])
  }

  @Test("should lock and not park when the session cannot be parked")
  func lockScreensWhenTheParkHoldsNoTicket() async {
    // Given a park that locks the session but could not leave a ticket
    session.parkIssues = false
    let time = FakeBackgroundTime()
    let observer = observer(backgroundTime: time)
    observer.onBackground()

    // When
    time.expire()

    // Then the login screen replaces the stack, with nothing kept for a resume
    #expect(await waitUntil { time.ended == [1] })
    #expect(timeline.events == ["flush", "park", "navigateToLogin"])
  }

  @Test("should lock when the background time is up less than ten seconds before the deadline")
  func locksAtExpiryNearTheDeadline() async {
    // Given an unlocked device and a deadline 9 s away
    session.onLockedAnswer = true
    appLockPolicy.timeUntilLockAnswer = 9_000
    let time = FakeBackgroundTime()
    let observer = observer(backgroundTime: time)
    observer.onBackground()

    // When the expiration handler runs
    time.expire()

    // Then the session closes before the suspension
    #expect(await waitUntil { time.ended == [1] })
    #expect(timeline.events == ["flush", "onLocked", "navigateToLogin"])
  }

  @Test("should check the end of the background time at once when the system grants none")
  func noTimeNearTheDeadlineLocks() {
    // Given a deadline 9 s away, and no background time
    session.onLockedAnswer = true
    appLockPolicy.timeUntilLockAnswer = 9_000
    let time = FakeBackgroundTime()
    time.grants = false
    let observer = observer(backgroundTime: time)

    // When
    observer.onBackground()

    // Then
    #expect(timeline.events == ["onLocked", "navigateToLogin"])
  }

  @Test("should park at once when the device locks while the app is in the background")
  func deviceLockInTheBackgroundParks() async {
    // Given a trip far from its deadline
    session.holdTheClose()
    let time = FakeBackgroundTime()
    let protectedData = FakeProtectedData()
    let observer = observer(backgroundTime: time, protectedData: protectedData)
    observer.start(lifecycle: FakeAppLockLifecycleSource())
    observer.onBackground()
    #expect(timeline.events.isEmpty)

    // When the device locks
    protectedData.change(available: false)

    // Then the session parks, and the task is kept until the close has run
    #expect(timeline.events == ["park", "parkScreens"])
    for _ in 0..<50 { await Task.yield() }
    #expect(time.ended.isEmpty)
    session.closeGate.open()
    #expect(await waitUntil { time.ended == [1] })
  }

  @Test("should park as the app leaves when the device locked with the app on screen")
  func deviceLockBeforeTheBackgroundParks() {
    // Given
    let protectedData = FakeProtectedData()
    let observer = observer(protectedData: protectedData)
    observer.start(lifecycle: FakeAppLockLifecycleSource())

    // When the device locks with the app in the foreground
    protectedData.change(available: false)

    // Then nothing locks while the app is on screen
    #expect(timeline.events.isEmpty)

    // When the app goes to the background
    observer.onBackground()

    // Then it parks
    #expect(timeline.events == ["park", "parkScreens"])
  }

  @Test("should park the device lock, and lock it less than ten seconds before the deadline")
  func deviceLockNearTheDeadlineLocks() {
    session.onLockedAnswer = true
    appLockPolicy.timeUntilLockAnswer = 9_000
    let protectedData = FakeProtectedData()
    let observer = observer(protectedData: protectedData)
    observer.start(lifecycle: FakeAppLockLifecycleSource())
    observer.onBackground()

    protectedData.change(available: false)

    #expect(timeline.events == ["onLocked", "navigateToLogin"])
  }

  @Test("should resume a parked session once on return inside the timeout, with no PIN")
  func returnInsideTheTimeoutResumesOnce() async {
    // Given a parked session, and a resume that takes its time
    appLockPolicy.shouldLockAnswer = false
    let time = FakeBackgroundTime()
    let observer = observer(backgroundTime: time)
    observer.onBackground()
    time.expire()
    #expect(await waitUntil { time.ended == [1] })
    resumeHeld.value = true

    // When the app comes back, leaves and comes back while the resume runs
    observer.onForeground()
    observer.onBackground()
    observer.onForeground()
    resumeGate.open()

    // Then one resume, no lock and no login screen
    #expect(await waitUntil { !session.isParked })
    #expect(timeline.events.filter { $0 == "resume" }.count == 1)
    #expect(session.onLockedCalls == 0)
    #expect(!timeline.events.contains("navigateToLogin"))
  }

  @Test("should park again once a resume ends that the device lock came in the middle of")
  func closeOwedDuringAResume() async {
    // Given a session parked by the device lock, and a resume that is still running
    let time = FakeBackgroundTime()
    let protectedData = FakeProtectedData()
    let observer = observer(backgroundTime: time, protectedData: protectedData)
    observer.start(lifecycle: FakeAppLockLifecycleSource())
    observer.onBackground()
    protectedData.change(available: false)
    #expect(await waitUntil { time.ended == [1] })
    resumeHeld.value = true
    protectedData.change(available: true)
    observer.onForeground()
    #expect(await waitUntil { timeline.events.contains("resume") })

    // When the device locks again before the resume has ended
    observer.onBackground()
    protectedData.change(available: false)

    // Then nothing parks a session that is neither open nor closed, and the task is kept
    #expect(timeline.events.filter { $0 == "park" }.count == 1)
    resumeGate.open()

    // And the park follows the resume, before the task goes back
    #expect(await waitUntil { timeline.events.filter { $0 == "park" }.count == 2 })
    #expect(await waitUntil { time.ended == [1, 2] })
    #expect(session.isParked)
  }

  @Test("should lock a parked session on return past the deadline, and resume nothing")
  func returnPastTheDeadlineLocks() async {
    let time = FakeBackgroundTime()
    let observer = observer(backgroundTime: time)
    observer.onBackground()
    time.expire()
    #expect(await waitUntil { time.ended == [1] })

    appLockPolicy.shouldLockAnswer = true
    observer.onForeground()
    await letQueuedWorkRun()

    #expect(timeline.events == ["flush", "park", "parkScreens", "onLocked"])
    #expect(!session.isParked)
  }

  @Test("should give the ticket up when the deadline timer runs while the session is parked")
  func timerDiscardsTheTicket() async {
    // Given a parked session and a timer waiting for its deadline
    let clock = TestClock()
    let protectedData = FakeProtectedData()
    let observer = observer(clock: clock, protectedData: protectedData)
    observer.start(lifecycle: FakeAppLockLifecycleSource())
    observer.onBackground()
    protectedData.change(available: false)
    #expect(session.isParked)
    #expect(await waitUntil { clock.sleeperCount >= 1 })

    // When the deadline comes while the process runs
    appLockPolicy.timeUntilLockAnswer = 0
    clock.advance(by: FeatureConstants.appLockDeadlineRecheck)

    // Then the lock gives the ticket up, and the return does not resume
    #expect(await waitUntil { session.onLockedCalls == 1 })
    #expect(!session.isParked)
    observer.onForeground()
    await letQueuedWorkRun()
    #expect(!timeline.events.contains("resume"))
  }

  @Test("should not lock a session the app came back to while the receipts were being sent")
  func foregroundDuringTheFlush() async {
    // Given a flush that is still running when the time is up
    let gate = TestGate()
    session.onLockedAnswer = true
    let time = FakeBackgroundTime()
    let observer = observer(backgroundTime: time)
    receipts.onFlush { try await gate.wait() }
    observer.onBackground()
    time.expire()
    #expect(await waitUntil { receipts.flushCount == 1 })

    // When the app comes back, and then the flush ends
    observer.onForeground()
    gate.open()
    for _ in 0..<50 { await Task.yield() }

    // Then nothing is locked
    #expect(timeline.events.isEmpty)
  }

  @Test("should keep the background task until the close of the lock has ended")
  func holdsTheTaskUntilTheCloseEnds() async {
    // Given a close that is still running
    session.onLockedAnswer = true
    session.holdTheClose()
    appLockPolicy.timeUntilLockAnswer = 0
    let time = FakeBackgroundTime()
    let observer = observer(backgroundTime: time)

    // When the deadline's timer locks
    observer.onBackground()
    for _ in 0..<50 { await Task.yield() }

    // Then the task is not ended yet
    #expect(time.ended.isEmpty)

    // When the close ends
    session.closeGate.open()

    // Then it is
    #expect(await waitUntil { time.ended == [1] })
  }

  @Test("should keep the task for the timer's close when the time runs out during the flush")
  func expiryFlushWaitsForTheTimersClose() async {
    // Given a flush that is still running when the time is up, and a close that is held
    let gate = TestGate()
    session.onLockedAnswer = true
    session.holdTheClose()
    let clock = TestClock()
    let time = FakeBackgroundTime()
    let observer = observer(clock: clock, backgroundTime: time)
    receipts.onFlush { try await gate.wait() }
    observer.onBackground()
    #expect(await waitUntil { clock.sleeperCount >= 1 })
    time.expire()
    #expect(await waitUntil { receipts.flushCount == 1 })

    // When the deadline's timer locks during the flush, and then the flush ends
    appLockPolicy.timeUntilLockAnswer = 0
    clock.advance(by: FeatureConstants.appLockDeadlineRecheck)
    #expect(await waitUntil { session.onLockedCalls >= 1 })
    gate.open()
    for _ in 0..<50 { await Task.yield() }

    // Then the task is still held for the close
    #expect(time.ended.isEmpty)

    // When the close ends
    session.closeGate.open()

    // Then it is given back
    #expect(await waitUntil { time.ended == [1] })
  }

  @Test("should end the background task after the grace even when the close hangs")
  func endsTheTaskAfterTheGrace() async {
    // Given a close that never ends
    session.onLockedAnswer = true
    session.holdTheClose()
    appLockPolicy.timeUntilLockAnswer = 0
    let clock = TestClock()
    let time = FakeBackgroundTime()
    let observer = observer(clock: clock, backgroundTime: time)
    observer.onBackground()
    #expect(await waitUntil { clock.sleeperCount >= 1 })

    // When the grace passes
    clock.advance(by: AppLockObserver.closeGrace)

    // Then the system gets its task back
    #expect(await waitUntil { time.ended == [1] })
    session.closeGate.open()
  }

  @Test("should park far from the deadline when the system grants no background time")
  func parksWithNoTime() {
    // Given
    let time = FakeBackgroundTime()
    time.grants = false
    let observer = observer(backgroundTime: time)

    // When
    observer.onBackground()

    // Then the session closes before the suspension, and a return inside the timeout resumes it
    #expect(timeline.events == ["park", "parkScreens"])
  }

  @Test("should end the background task when the deadline timer locks the session")
  func timerLockEndsTheTask() async {
    // Given a deadline that is due at once
    session.onLockedAnswer = true
    appLockPolicy.timeUntilLockAnswer = 0
    let time = FakeBackgroundTime()
    let observer = observer(backgroundTime: time)

    // When the app leaves and the timer runs
    observer.onBackground()

    // Then the timer locks and the task goes back
    #expect(await waitUntil { time.ended == [1] })
    #expect(timeline.events.contains("onLocked"))
  }
}

/// The session's half the observer calls, recording each call, where Android mocks
/// `AuthenticationStateManager`.
private final class RecordingAppLockSession: AppLockSession {
  private struct State {
    var onLockedAnswer = false
    var onLockedCalls = 0
    var closeHolds: [Bool] = []
    var onLockedHook: @Sendable () -> Void = {}
    var parkHook: @Sendable () -> Void = {}
    var parkAnswer = true
    var parkIssues = true
    var isParked = false
    var isSessionOpen = true
    var isClosingAfterLock = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var onLockedAnswer: Bool {
    get { state.withLock { $0.onLockedAnswer } }
    set { state.withLock { $0.onLockedAnswer = newValue } }
  }

  var onLockedHook: @Sendable () -> Void {
    get { state.withLock { $0.onLockedHook } }
    set { state.withLock { $0.onLockedHook = newValue } }
  }

  var onLockedCalls: Int { state.withLock { $0.onLockedCalls } }

  var parkHook: @Sendable () -> Void {
    get { state.withLock { $0.parkHook } }
    set { state.withLock { $0.parkHook = newValue } }
  }

  /// Whether a park leaves a ticket; false is a Keychain that refused it.
  var parkIssues: Bool {
    get { state.withLock { $0.parkIssues } }
    set { state.withLock { $0.parkIssues = newValue } }
  }

  var isParked: Bool { state.withLock { $0.isParked } }

  /// What the resume leaves: the ticket spent.
  func resumed() { state.withLock { $0.isParked = false } }

  func park(closeAfter work: BackupWorkHold?) -> Bool {
    let (answer, hook) = state.withLock { state in
      state.closeHolds.append(work?.isActive == true)
      if state.parkAnswer { state.isParked = state.parkIssues }
      return (state.parkAnswer, state.parkHook)
    }
    hook()
    return answer
  }

  var closeHolds: [Bool] { state.withLock { $0.closeHolds } }

  func onLocked(closeAfter work: BackupWorkHold?) -> Bool {
    let (answer, hook) = state.withLock { state in
      state.onLockedCalls += 1
      state.closeHolds.append(work?.isActive == true)
      // Every lock gives the ticket up
      state.isParked = false
      return (state.onLockedAnswer, state.onLockedHook)
    }
    hook()
    return answer
  }

  func isSessionOpen() -> Bool { state.withLock { $0.isSessionOpen } }

  func onSessionStarted(_ action: @escaping @MainActor @Sendable () -> Void) {}

  var closingAfterLock: Bool {
    get { state.withLock { $0.isClosingAfterLock } }
    set { state.withLock { $0.isClosingAfterLock = newValue } }
  }

  func isClosingAfterLock() -> Bool { state.withLock { $0.isClosingAfterLock } }

  /// What the close of a lock waits on: nothing, unless a test holds it.
  let closeGate = TestGate()
  private let closeHeld = OSAllocatedUnfairLock(initialState: false)

  /// Makes `awaitLockClose()` wait for `closeGate`.
  func holdTheClose() { closeHeld.withLock { $0 = true } }

  func awaitLockClose() async {
    if closeHeld.withLock({ $0 }) { try? await closeGate.wait() }
  }
}

/// The system's background task, as a fake: it records the tasks taken and ended, grants a token
/// or none, and runs the expiration handler when a test says time is up.
@MainActor
final class FakeBackgroundTime: AppLockBackgroundTime {
  var grants = true
  private(set) var begun = 0
  private(set) var ended: [Int] = []
  private var expiration: (@MainActor () -> Void)?

  nonisolated init() {}

  func begin(expiration: @escaping @MainActor () -> Void) -> Int? {
    begun += 1
    self.expiration = expiration
    return grants ? begun : nil
  }

  func end(_ token: Int) { ended.append(token) }

  /// The system took the time back.
  func expire() { expiration?() }
}

/// The device's protected data, as a fake: a test sets what it reads and sends its changes.
@MainActor
final class FakeProtectedData: ProtectedDataSource {
  var isAvailable = true
  private var observers: [@MainActor @Sendable (Bool) -> Void] = []

  nonisolated init() {}

  func observe(_ onChange: @escaping @MainActor @Sendable (Bool) -> Void) {
    observers.append(onChange)
  }

  /// The device locks (false) or is unlocked (true).
  func change(available: Bool) {
    for observer in observers { observer(available) }
  }
}

/// The policy, answering `shouldLockAnswer` and recording what it is asked, where Android mocks
/// `AppLockPolicy`. The timer's `timeUntilLock` always has a minute left, so the timer waits.
private final class RecordingAppLockPolicy: AppLockDeciding {
  struct ShouldLockCall: Sendable, Hashable {
    let backgroundedAt: Int64?
    let now: Int64
    let timeoutMs: Int64
  }

  private struct State {
    var shouldLockAnswer = false
    var shouldLockCalls: [ShouldLockCall] = []
    var timeUntilLockAnswer: Int64 = 60_000
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var shouldLockAnswer: Bool {
    get { state.withLock { $0.shouldLockAnswer } }
    set { state.withLock { $0.shouldLockAnswer = newValue } }
  }

  var shouldLockCalls: [ShouldLockCall] { state.withLock { $0.shouldLockCalls } }

  /// The time the timer finds left; 0 makes it lock at once.
  var timeUntilLockAnswer: Int64 {
    get { state.withLock { $0.timeUntilLockAnswer } }
    set { state.withLock { $0.timeUntilLockAnswer = newValue } }
  }

  func shouldLock(backgroundedAt: Int64?, now: Int64, timeoutMs: Int64) -> Bool {
    state.withLock { state in
      state.shouldLockCalls.append(
        ShouldLockCall(backgroundedAt: backgroundedAt, now: now, timeoutMs: timeoutMs))
      return state.shouldLockAnswer
    }
  }

  func timeUntilLock(backgroundedAt: Int64, now: Int64, timeoutMs: Int64) -> Int64 {
    state.withLock { $0.timeUntilLockAnswer }
  }
}

/// A lifecycle the test moves: Android's `ProcessLifecycleOwner` in a test.
@MainActor
final class FakeAppLockLifecycleSource: AppLockLifecycleSource {
  private var observers: [@MainActor @Sendable (AppLockLifecycleEvent) -> Void] = []

  var observerCount: Int { observers.count }

  nonisolated func observe(
    _ onEvent: @escaping @MainActor @Sendable (AppLockLifecycleEvent) -> Void
  ) {
    MainActor.assumeIsolated { observers.append(onEvent) }
  }

  func send(_ event: AppLockLifecycleEvent) {
    for observer in observers { observer(event) }
  }
}

/// The store of the wall time of the trip to the background, recording each call and keeping the
/// record in memory, as a persistent store keeps it across a relaunch.
private final class RecordingAppLockBackgroundStore: AppLockBackgroundStore {
  enum Call: Equatable {
    case save(Date)
    case load
    case clear
  }

  private struct State {
    var stored: Date?
    var calls: [Call] = []
    var loadFails = false
    var onClear: @Sendable () -> Void = {}
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var stored: Date? { state.withLock { $0.stored } }
  var calls: [Call] { state.withLock { $0.calls.filter { $0 != .load } } }

  var loadFails: Bool {
    get { state.withLock { $0.loadFails } }
    set { state.withLock { $0.loadFails = newValue } }
  }

  var onClear: @Sendable () -> Void {
    get { state.withLock { $0.onClear } }
    set { state.withLock { $0.onClear = newValue } }
  }

  func save(_ wall: Date) {
    state.withLock {
      $0.stored = wall
      $0.calls.append(.save(wall))
    }
  }

  func load() throws -> Date? {
    try state.withLock { state in
      state.calls.append(.load)
      if state.loadFails { throw KotlinException("store unreadable") }
      return state.stored
    }
  }

  func clear() {
    let onClear = state.withLock { state in
      state.stored = nil
      state.calls.append(.clear)
      return state.onClear
    }
    onClear()
  }
}
