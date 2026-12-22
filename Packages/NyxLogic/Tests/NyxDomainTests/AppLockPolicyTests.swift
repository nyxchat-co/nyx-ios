import NyxFoundation
import Testing

@testable import NyxDomain

/// `AppLockPolicy`, the lock-again decision behind the background app lock. The policy is a pure
/// function over two monotonic timestamps, so every branch is covered here. Ported from
/// nyx-android's `AppLockPolicyTest`.
struct AppLockPolicyTests {
  private let policy = AppLockPolicy()
  private let timeout = AppLockPolicy.defaultTimeoutMs

  @Test("should not lock when the app has never been backgrounded")
  func coldStart() {
    // Given a cold start: no recorded background timestamp
    // When / Then - the start destination decides authentication, not this policy
    #expect(!policy.shouldLock(backgroundedAt: nil, now: 10_000))
  }

  @Test("should not lock when backgrounded for less than the timeout")
  func shortOfTheTimeout() {
    let backgroundedAt: Int64 = 1_000
    #expect(!policy.shouldLock(backgroundedAt: backgroundedAt, now: backgroundedAt + timeout - 1))
  }

  @Test("should lock when backgrounded for exactly the timeout")
  func exactlyTheTimeout() {
    // The boundary is inclusive: 60 s away is long enough to lock
    let backgroundedAt: Int64 = 1_000
    #expect(policy.shouldLock(backgroundedAt: backgroundedAt, now: backgroundedAt + timeout))
  }

  @Test("should lock when backgrounded for longer than the timeout")
  func longerThanTheTimeout() {
    let backgroundedAt: Int64 = 1_000
    #expect(policy.shouldLock(backgroundedAt: backgroundedAt, now: backgroundedAt + 3_600_000))
  }

  @Test("should lock when the clock appears to run backwards")
  func clockRunsBackwards() {
    // A "now" earlier than the moment the app went to the background, which a monotonic clock
    // should never produce: treated as tampering, failing secure
    #expect(policy.shouldLock(backgroundedAt: 500_000, now: 1_000))
  }

  @Test("should not lock immediately on returning from a momentary background trip")
  func momentaryTrip() {
    let backgroundedAt: Int64 = 42_000
    #expect(!policy.shouldLock(backgroundedAt: backgroundedAt, now: backgroundedAt + 250))
  }

  @Test("should honour a caller-supplied timeout over the default")
  func callerTimeout() {
    // A Settings-style override of five seconds
    #expect(!policy.shouldLock(backgroundedAt: 0, now: 4_999, timeoutMs: 5_000))
    #expect(policy.shouldLock(backgroundedAt: 0, now: 5_000, timeoutMs: 5_000))
  }

  @Test("should default to the sixty second app lock timeout")
  func sixtySecondDefault() {
    #expect(timeout == 60_000)
    #expect(!policy.shouldLock(backgroundedAt: 0, now: 59_999))
    #expect(policy.shouldLock(backgroundedAt: 0, now: 60_000))
  }

  @Test("should count down to the deadline while the app is in the background")
  func countsDown() {
    let backgroundedAt: Int64 = 1_000

    // What is left of the timeout, down to its last millisecond
    #expect(policy.timeUntilLock(backgroundedAt: backgroundedAt, now: backgroundedAt) == timeout)
    #expect(
      policy.timeUntilLock(backgroundedAt: backgroundedAt, now: backgroundedAt + 25_000)
        == timeout - 25_000)
    #expect(
      policy.timeUntilLock(backgroundedAt: backgroundedAt, now: backgroundedAt + timeout - 1) == 1)
  }

  @Test("should report no time left exactly when it locks")
  func noTimeLeftExactlyWhenItLocks() {
    let backgroundedAt: Int64 = 1_000
    let instants: [Int64] = [
      backgroundedAt + timeout - 1, backgroundedAt + timeout, backgroundedAt + 3_600_000, 0,
    ]

    // Zero left and shouldLock are the same rule, the clock running backwards included
    for now in instants {
      #expect(
        policy.shouldLock(backgroundedAt: backgroundedAt, now: now)
          == (policy.timeUntilLock(backgroundedAt: backgroundedAt, now: now) == 0),
        "now=\(now)")
    }
  }

  @Test("should count down from a caller-supplied timeout")
  func countsDownFromCallerTimeout() {
    // The shortest and the longest rung Settings offers
    #expect(policy.timeUntilLock(backgroundedAt: 0, now: 0, timeoutMs: 30_000) == 30_000)
    #expect(policy.timeUntilLock(backgroundedAt: 0, now: 899_999, timeoutMs: 900_000) == 1)
    #expect(policy.timeUntilLock(backgroundedAt: 0, now: 900_000, timeoutMs: 900_000) == 0)
  }

  @Test("should leave no time when the timeout is zero")
  func zeroTimeout() {
    // The deadline is the moment the app left
    #expect(policy.shouldLock(backgroundedAt: 5_000, now: 5_000, timeoutMs: 0))
    #expect(policy.timeUntilLock(backgroundedAt: 5_000, now: 5_000, timeoutMs: 0) == 0)
  }

  @Test("should not overflow when the timeout has no practical end")
  func noOverflowOnALongTimeout() {
    // A timeout that a sum with the timestamp would overflow
    let backgroundedAt: Int64 = 3_600_000
    let now = backgroundedAt + 86_400_000

    // Still counting down, never wrapped into a lock
    #expect(!policy.shouldLock(backgroundedAt: backgroundedAt, now: now, timeoutMs: .max))
    #expect(
      policy.timeUntilLock(backgroundedAt: backgroundedAt, now: now, timeoutMs: .max)
        == .max - 86_400_000)
  }

  // MARK: Not on Android

  @Test("should lock, not trap, when the time in the background does not fit in 64 bits")
  func lockOnASpanTooLongToHold() {
    // Kotlin's subtraction wraps to a negative span here; Swift's would stop the process
    #expect(policy.shouldLock(backgroundedAt: .min, now: .max, timeoutMs: .max))
    #expect(policy.timeUntilLock(backgroundedAt: .min, now: .max, timeoutMs: .max) == 0)
  }

  @Test(
    "should read a ContinuousClock instant as whole milliseconds since the origin",
    arguments: [
      (Duration.zero, Int64(0)), (.milliseconds(60_000), 60_000), (.microseconds(1_999), 1),
      (.microseconds(-1_999), -1), (.seconds(-30), -30_000),
    ] as [(Duration, Int64)])
  func timestampOfAnInstant(sinceOrigin: Duration, expected: Int64) {
    let origin = ContinuousClock.now
    let instant = origin.advanced(by: sinceOrigin)

    #expect(AppLockPolicy.timestamp(of: instant, since: origin) == expected)
    #expect(AppLockPolicy.timestamp(of: instant, since: origin) == sinceOrigin.wholeMilliseconds)
  }
}
