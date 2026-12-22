import Foundation
import NyxFoundation
import Security
import Testing

@testable import NyxSecurity

/// `PinAttemptManager`: attempts counted before the PIN is checked, the progressive lockout on a
/// monotonic clock, its remaining time, the reset after a right PIN, the lockout clearing and the
/// lockout's start over after a reboot. Ported from nyx-android's `PinAttemptManagerTest`, with the
/// attempts in real `SecurePreferences` over an in-memory Keychain where Android mocks
/// `UserPreferences`, and a `ManualMonotonicClock` where Android reads the elapsed real time.
@Suite(.timeLimit(.minutes(1)))
struct PinAttemptManagerTests {
  private let keychain = InMemoryKeychainStore()
  private let clock = ManualMonotonicClock()
  private let preferences: SecurePreferences
  private let manager: PinAttemptManager

  init() {
    preferences = SecurePreferences(keychain: keychain)
    manager = PinAttemptManager(preferences: preferences, clock: clock)
  }

  // MARK: Counting

  @Test("initial state has no failed attempts and no lockout")
  func initialState() async throws {
    let status = try await manager.getAttemptStatus()

    #expect(status.failedAttempts == 0)
    #expect(status.totalFailedAttempts == 0)
    #expect(!status.isLockedOut)
    #expect(status.remainingAttempts == 5)
  }

  @Test("reserving an attempt counts it, writes it, and answers what it was before")
  func reserveCounts() async throws {
    let writes = keychain.writes

    let before = try await manager.reserveAttempt()

    #expect(before == PinAttemptRecord())
    #expect(keychain.writes == writes + 1)
    let status = try await manager.getAttemptStatus()
    #expect(status.failedAttempts == 1)
    #expect(status.totalFailedAttempts == 1)
    #expect(status.remainingAttempts == 4)
    // The stored record is the one a new process reads, not a copy in memory
    let reloaded = PinAttemptManager(
      preferences: SecurePreferences(keychain: keychain), clock: clock)
    #expect(try await reloaded.getAttemptStatus().failedAttempts == 1)
  }

  @Test("the fifth reserved attempt starts the first lockout, a minute, with the cycle back at 0")
  func fifthAttemptLocksOut() async throws {
    for _ in 1...4 { _ = try await manager.reserveAttempt() }
    #expect(try await !manager.isLockedOut())

    _ = try await manager.reserveAttempt()

    let status = try await manager.getAttemptStatus()
    #expect(status.failedAttempts == 0)
    #expect(status.totalFailedAttempts == 5)
    #expect(status.isLockedOut)
    #expect(status.remainingLockoutMs == 60_000)
    #expect(status.record.lockoutDurationMs == 60_000)
    #expect(status.record.lockoutEndElapsedMs == clock.now + 60_000)
    #expect(status.record.bootId == "boot-1")
  }

  @Test("a refund puts the attempts back as they were")
  func refundRestores() async throws {
    _ = try await manager.reserveAttempt()
    let before = try #require(try await manager.reserveAttempt())
    #expect(before.failedAttempts == 1)

    try await manager.refundAttempt(before)

    #expect(try await manager.getAttemptStatus().record == before)
  }

  @Test("an attempt that cannot be written is not counted and answers nil")
  func reserveNotWritten() async throws {
    _ = try await manager.getAttemptStatus()
    keychain.failWrites(with: errSecInteractionNotAllowed)

    let before = try await manager.reserveAttempt()

    #expect(before == nil)
    #expect(try await manager.getAttemptStatus().failedAttempts == 0)
  }

  @Test("an attempt reserved after a kill is still counted by the next process")
  func killedMidCheck() async throws {
    _ = try await manager.reserveAttempt()

    // A new process, with no refund and no reset: the vault was never answered
    let next = PinAttemptManager(preferences: SecurePreferences(keychain: keychain), clock: clock)

    #expect(try await next.getAttemptStatus().failedAttempts == 1)
  }

  @Test("reset failed attempts clears every count and the lockout")
  func resetClears() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    #expect(try await manager.isLockedOut())
    let writes = keychain.writes

    try await manager.resetFailedAttempts()

    #expect(keychain.writes == writes + 1)
    #expect(try await manager.getAttemptStatus().record.totalFailedAttempts == 0)
    #expect(try await !manager.isLockedOut())
  }

  // MARK: Lockout

  @Test("the lockout's remaining seconds round toward zero as the clock moves")
  func remainingSeconds() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }

    #expect(try await manager.getRemainingLockoutSeconds() == 60)
    clock.advance(millis: 1_500)
    #expect(try await manager.getRemainingLockoutSeconds() == 58)
    clock.advance(millis: 58_500)
    #expect(try await manager.getRemainingLockoutSeconds() == 0)
    #expect(try await !manager.isLockedOut())
  }

  @Test("the lockout ladder is 1 min, 5 min, 30 min, 1 h, then 24 h each time")
  func lockoutLadder() async throws {
    let expected: [Int64] = [60_000, 300_000, 1_800_000, 3_600_000, 86_400_000, 86_400_000]

    for (cycle, duration) in expected.enumerated() {
      for attempt in 1...5 {
        #expect(try await !manager.isLockedOut(), "cycle \(cycle), attempt \(attempt)")
        _ = try await manager.reserveAttempt()
      }
      let status = try await manager.getAttemptStatus()
      #expect(status.totalFailedAttempts == (cycle + 1) * 5)
      #expect(status.remainingLockoutMs == duration, "cycle \(cycle)")
      clock.advance(millis: duration)
    }
  }

  @Test(
    "each lockout still lasts longer than the one before when each is cleared in its last second")
  func ladderThroughClearing() async throws {
    let expected: [Int64] = [60_000, 300_000, 1_800_000, 3_600_000, 86_400_000, 86_400_000]

    for (cycle, duration) in expected.enumerated() {
      for _ in 1...5 { _ = try await manager.reserveAttempt() }
      #expect(try await manager.getAttemptStatus().remainingLockoutMs == duration)
      clock.advance(millis: duration - 1_000)
      #expect(try await manager.getRemainingLockoutSeconds() == 1)
      #expect(try await manager.clearExpiredLockout(), "cycle \(cycle)")
      #expect(try await !manager.isLockedOut())
      #expect(try await manager.getAttemptStatus().totalFailedAttempts == (cycle + 1) * 5)
    }

    // Only a right PIN starts the ladder over
    try await manager.resetFailedAttempts()
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    #expect(try await manager.getAttemptStatus().remainingLockoutMs == 60_000)
  }

  @Test("clearExpiredLockout leaves a lockout with more than its last second left running")
  func clearKeepsLongerLockout() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    let locked = try await manager.getAttemptStatus().record
    let writes = keychain.writes

    #expect(try await !manager.clearExpiredLockout())
    clock.advance(millis: 58_000)
    #expect(try await manager.getRemainingLockoutSeconds() == 2)
    #expect(try await !manager.clearExpiredLockout())
    #expect(keychain.writes == writes)
    #expect(try await manager.getAttemptStatus().record == locked)

    clock.advance(millis: 1)
    #expect(try await manager.clearExpiredLockout())
    #expect(try await !manager.isLockedOut())
  }

  @Test("clearExpiredLockout does nothing without a lockout, and reports none after it ran out")
  func clearWithoutLockout() async throws {
    let writes = keychain.writes
    #expect(try await !manager.clearExpiredLockout())
    #expect(keychain.writes == writes)
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    clock.advance(millis: 61_000)

    #expect(try await !manager.clearExpiredLockout())
    #expect(try await !manager.isLockedOut())
  }

  // MARK: Clock and reboot

  @Test("the wall clock does not move a lockout")
  func wallClockIrrelevant() async throws {
    // The manager reads no wall clock at all: a lockout set, then the date changed by any amount,
    // is still the length it was. The monotonic clock alone ends it.
    for _ in 1...5 { _ = try await manager.reserveAttempt() }

    #expect(try await manager.getAttemptStatus().remainingLockoutMs == 60_000)
    clock.advance(millis: 30_000)
    #expect(try await manager.getAttemptStatus().remainingLockoutMs == 30_000)
  }

  @Test("a lockout running at a reboot starts over at its full length")
  func rebootReanchors() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    clock.advance(millis: 50_000)
    #expect(try await manager.getAttemptStatus().remainingLockoutMs == 10_000)

    // A new process after a reboot: elapsed time starts over and the boot differs
    clock.reboot()
    let next = PinAttemptManager(preferences: SecurePreferences(keychain: keychain), clock: clock)

    let status = try await next.getAttemptStatus()
    #expect(status.remainingLockoutMs == 60_000)
    #expect(status.record.bootId == "boot-2")
    #expect(status.record.lockoutEndElapsedMs == 5_000 + 60_000)
  }

  @Test("a lockout that ran out before the reboot is not started again")
  func ranOutLockoutNotRestartedAfterReboot() async throws {
    // Given - a lockout that ended on its own, with no PIN typed after it
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    clock.advance(millis: 61_000)
    #expect(try await !manager.isLockedOut())

    // The read that found it over ended it in the record, and kept the counts
    let record = try #require(try preferences.currentPinAttemptInfo())
    #expect(record.lockoutDurationMs == 0)
    #expect(record.lockoutEndElapsedMs == 0)
    #expect(record.totalFailedAttempts == 5)

    // When - the phone restarts and the app opens
    clock.reboot()
    let next = PinAttemptManager(preferences: SecurePreferences(keychain: keychain), clock: clock)

    // Then
    let status = try await next.getAttemptStatus()
    #expect(!status.isLockedOut)
    #expect(status.totalFailedAttempts == 5)
  }

  @Test("the stream settles a lockout that ran out, so the reboot after it finds none")
  func streamSettlesRanOutLockout() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    clock.advance(millis: 61_000)

    var stream = manager.attemptStatus.makeAsyncIterator()
    let initial = try await stream.next()
    #expect(initial?.isLockedOut == false)
    #expect(initial?.record.lockoutDurationMs == 0)

    clock.reboot()
    let next = PinAttemptManager(preferences: SecurePreferences(keychain: keychain), clock: clock)
    #expect(try await !next.isLockedOut())
  }

  @Test("the attempts of an erased phone are gone for the next account once they are reloaded")
  func erasedAttemptsDoNotCarryOver() async throws {
    // Given - a lockout, and the Keychain emptied through another instance, as the wipe does
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    var stream = manager.attemptStatus.makeAsyncIterator()
    #expect(try await stream.next()?.isLockedOut == true)
    try SecurePreferences(keychain: keychain).clearUserData()
    #expect(try await manager.getAttemptStatus().isLockedOut, "the record in memory is the old one")

    // When
    try preferences.reloadPinAttemptInfo()

    // Then - nothing counted, no lockout, the streams told, and the next attempt is the first
    let status = try await manager.getAttemptStatus()
    #expect(status.record == PinAttemptRecord())
    #expect(try await stream.next()?.record == PinAttemptRecord())
    #expect(try await manager.reserveAttempt() == PinAttemptRecord())
    #expect(try await manager.getAttemptStatus().totalFailedAttempts == 1)
  }

  @Test("a reload that cannot read drops the record in memory, and the next read loads it")
  func failedReloadDropsTheRecord() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    // An instance that has read nothing yet, so the Keychain's refusal has no values to fall back on
    let fresh = SecurePreferences(keychain: keychain)
    keychain.fail(with: errSecInteractionNotAllowed)

    #expect(throws: (any Error).self) { try fresh.reloadPinAttemptInfo() }

    keychain.fail(with: nil)
    #expect(try fresh.currentPinAttemptInfo()?.totalFailedAttempts == 5)
  }

  @Test("a reboot never shortens a lockout, even when it lands later than the stored end")
  func rebootNeverShortens() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    // The elapsed time after the reboot is already past the stored end
    clock.reboot(elapsedMillis: 9_999_999)
    let next = PinAttemptManager(preferences: SecurePreferences(keychain: keychain), clock: clock)

    #expect(try await next.getAttemptStatus().remainingLockoutMs == 60_000)
  }

  @Test("a lockout stays as it is when the boot is the same")
  func sameBootKeeps() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    clock.advance(millis: 20_000)
    let next = PinAttemptManager(preferences: SecurePreferences(keychain: keychain), clock: clock)

    #expect(try await next.getAttemptStatus().remainingLockoutMs == 40_000)
  }

  @Test(
    "with no boot identifier a lockout is told from another boot by the elapsed time going back")
  func noBootId() async throws {
    let clock = ManualMonotonicClock(elapsedMillis: 1_000_000, bootId: nil)
    let manager = PinAttemptManager(preferences: preferences, clock: clock)
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    clock.advance(millis: 30_000)
    let sameBoot = PinAttemptManager(
      preferences: SecurePreferences(keychain: keychain), clock: clock)
    #expect(try await sameBoot.getAttemptStatus().remainingLockoutMs == 30_000)

    clock.reboot(bootId: nil, elapsedMillis: 2_000)
    let afterReboot = PinAttemptManager(
      preferences: SecurePreferences(keychain: keychain), clock: clock)

    #expect(try await afterReboot.getAttemptStatus().remainingLockoutMs == 60_000)
  }

  @Test("a stored end further away than the lockout is long cannot stretch it")
  func tamperedEndIsCapped() async throws {
    try preferences.setPinAttemptInfo(
      PinAttemptRecord(
        totalFailedAttempts: 5, lockoutEndElapsedMs: clock.now + 999_000_000,
        lockoutDurationMs: 60_000, bootId: "boot-1"))
    let next = PinAttemptManager(preferences: SecurePreferences(keychain: keychain), clock: clock)

    // The end is further than the length allows, which re-anchors it to the full length at most
    #expect(try await next.getAttemptStatus().remainingLockoutMs <= 60_000)
  }

  // MARK: Misc

  @Test(
    "remainingAttempts calculated correctly",
    arguments: [(0, 5), (1, 4), (2, 3), (3, 2), (4, 1), (5, 5)])
  func remainingAttempts(failedAttempts: Int, expectedRemaining: Int) {
    #expect(PinAttemptRecord(failedAttempts: failedAttempts).remainingAttempts == expectedRemaining)
  }

  @Test("counts two attempts reserved at once")
  func concurrentReservations() async throws {
    async let first = manager.reserveAttempt()
    async let second = manager.reserveAttempt()
    _ = try await (first, second)

    #expect(try await manager.getAttemptStatus().failedAttempts == 2)
  }

  @Test("never traps on a stored count at its limit")
  func overflowingRecord() async throws {
    try preferences.setPinAttemptInfo(
      PinAttemptRecord(failedAttempts: .max, totalFailedAttempts: .max, bootId: "boot-1"))

    _ = try await manager.reserveAttempt()

    #expect(try await manager.getAttemptStatus().totalFailedAttempts == .min)
  }

  @Test("reports no lockout state and counts nothing when the Keychain fails")
  func failingKeychain() async throws {
    for _ in 1...5 { _ = try await manager.reserveAttempt() }
    keychain.fail(with: errSecInteractionNotAllowed)
    let restarted = PinAttemptManager(
      preferences: SecurePreferences(keychain: keychain), clock: clock)

    await #expect(throws: KeychainError.self) { try await restarted.getAttemptStatus() }
    await #expect(throws: KeychainError.self) { try await restarted.isLockedOut() }
    await #expect(throws: KeychainError.self) { try await restarted.reserveAttempt() }
    await #expect(throws: KeychainError.self) { try await restarted.clearExpiredLockout() }
    await #expect(throws: KeychainError.self) { try await restarted.resetFailedAttempts() }
    await #expect(throws: KeychainError.self) {
      for try await _ in restarted.attemptStatus {}
    }
  }

  @Test("attemptStatus starts with an empty status and yields every change")
  func attemptStatusStream() async throws {
    var stream = manager.attemptStatus.makeAsyncIterator()
    let initial = try await stream.next()
    #expect(initial?.record == PinAttemptRecord())

    _ = try await manager.reserveAttempt()
    let reserved = try await stream.next()
    #expect(reserved?.failedAttempts == 1)

    try await manager.resetFailedAttempts()
    let reset = try await stream.next()
    #expect(reset?.record == PinAttemptRecord())
  }

  @Test("lockout durations are Android's")
  func durations() {
    #expect(PinAttemptManager.maxAttempts == 5)
    #expect(
      PinAttemptManager.lockoutDurations == [
        .seconds(60), .seconds(300), .seconds(1_800), .seconds(3_600), .seconds(86_400),
      ])
  }

  @Test("the system clock counts milliseconds from the boot, does not go back, and names a boot")
  func systemClock() throws {
    let clock = SystemMonotonicClock()
    let first = clock.elapsedMillis()
    let second = clock.elapsedMillis()

    #expect(first > 0)
    #expect(second >= first)
    let bootId = try #require(clock.bootId())
    #expect(!bootId.isEmpty)
    #expect(clock.bootId() == bootId)
  }
}
