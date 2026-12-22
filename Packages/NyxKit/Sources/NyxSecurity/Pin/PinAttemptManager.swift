import NyxFoundation
import os

/// Counts wrong PINs and locks the PIN out after too many.
///
/// Every `maxAttempts` wrong PINs start a lockout, each longer than the one before by how many
/// wrong PINs came before it (`lockoutDurations`: 1 minute, 5 minutes, 30 minutes, 1 hour, then 24
/// hours each time), to discourage a search of the PINs. A right PIN clears every count.
///
/// The lockout runs on the `MonotonicClock`, never on the wall clock: the date and time settings
/// cannot shorten it. A reboot restarts the monotonic time, so a lockout still running when the
/// device booted again starts over at its full length (`reanchorAfterReboot()`); a reboot never
/// shortens a lockout either. A lockout that has run out is ended in the record at the first read
/// that finds it so (`settledRecord()`), so the reboot after it does not start it again.
///
/// An attempt is counted before the PIN is checked (`reserveAttempt()`) and written to the
/// Keychain before that returns, so a process killed in the middle of the check has still used its
/// attempt. An attempt that cannot be written is not counted, and the PIN is not checked.
///
/// The attempts are stored through `SecurePreferences` (`PinAttemptRecord`). Each read-modify-write
/// runs under one lock, so two wrong PINs at once are both counted.
public final class PinAttemptManager: Sendable {
  /// The wrong PINs that start a lockout: `AppConstants.Security.maxPinAttempts`.
  public static let maxAttempts = AppConstants.Security.maxPinAttempts

  /// How long each lockout lasts, by how many came before it; every lockout after the fourth
  /// lasts the last one.
  public static let lockoutDurations: [Duration] = [
    AppConstants.Security.LockoutDurations.first,
    AppConstants.Security.LockoutDurations.second,
    AppConstants.Security.LockoutDurations.third,
    AppConstants.Security.LockoutDurations.fourth,
    AppConstants.Security.LockoutDurations.final,
  ]

  /// The attempts and how much of the lockout is left at the moment they were read.
  public struct AttemptStatus: Sendable, Hashable {
    public let record: PinAttemptRecord
    public let remainingLockoutMs: Int64

    public var failedAttempts: Int { record.failedAttempts }
    public var totalFailedAttempts: Int { record.totalFailedAttempts }
    public var remainingAttempts: Int { record.remainingAttempts }
    public var isLockedOut: Bool { remainingLockoutMs > 0 }

    /// The whole seconds left, rounded toward zero; 0 when no lockout runs.
    public var remainingLockoutSeconds: Int64 { remainingLockoutMs / 1_000 }
  }

  private let preferences: SecurePreferences
  private let clock: any MonotonicClock
  private let changes = AsyncLock()

  /// Whether the stored lockout has been checked against this boot (`reanchorAfterReboot()`).
  private let anchored = OSAllocatedUnfairLock(initialState: false)

  /// Attempts stored in `preferences`, timed by `clock`.
  public init(preferences: SecurePreferences, clock: any MonotonicClock = SystemMonotonicClock()) {
    self.preferences = preferences
    self.clock = clock
  }

  /// The attempts and every change to them, each with the lockout time left when it is yielded.
  ///
  /// Hot, as `SecurePreferences.getPinAttemptInfo()`: each stream starts with the current record
  /// and then yields every change, until the caller stops iterating. A failed read ends the
  /// stream with its error, never with a record that reads as "not locked out".
  public var attemptStatus: AsyncThrowingStream<AttemptStatus, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await changes.withLock { _ = try settledRecord() }
          for try await record in preferences.getPinAttemptInfo() {
            continuation.yield(status(of: record ?? PinAttemptRecord()))
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// Counts one attempt, with the lockout it brings if it is the last one of the cycle, and writes
  /// it before it returns. Call it before the PIN is checked: a right PIN then
  /// `resetFailedAttempts()`, a wrong one has nothing more to record, and a check that says nothing
  /// about the PIN (`refundAttempt(_:)`) takes the attempt back. A process that dies in the middle
  /// keeps the attempt.
  ///
  /// The caller makes sure there is no lockout running, and serialises the calls: a reservation
  /// between another's reservation and its refund would be undone by the refund.
  ///
  /// - Returns: the attempts as they were before, which `refundAttempt(_:)` puts back, or nil when
  ///   the attempt could not be written. Nothing is counted then, and the caller must not check
  ///   the PIN: an attempt that exists only in memory would come back free after a kill.
  /// - Throws: `KeychainError` when the attempts cannot be read. `CancellationError` when the
  ///   task is cancelled while it waits for another change.
  public func reserveAttempt() async throws -> PinAttemptRecord? {
    try await changes.withLock {
      let before = try settledRecord()
      // Wrapping arithmetic, as Kotlin's, so a stored count or time at its limit never traps.
      let failedAttempts = before.failedAttempts &+ 1
      let totalFailedAttempts = before.totalFailedAttempts &+ 1
      let startsLockout = failedAttempts >= Self.maxAttempts
      var reserved = PinAttemptRecord(
        failedAttempts: startsLockout ? 0 : failedAttempts,
        totalFailedAttempts: totalFailedAttempts,
        bootId: clock.bootId() ?? "")
      if startsLockout {
        let index = min(
          max(totalFailedAttempts / Self.maxAttempts - 1, 0), Self.lockoutDurations.count - 1)
        let duration = Self.lockoutDurations[index].milliseconds
        reserved.lockoutDurationMs = duration
        reserved.lockoutEndElapsedMs = clock.elapsedMillis() &+ duration
      }
      do {
        try preferences.setPinAttemptInfo(reserved)
      } catch {
        return nil
      }
      return before
    }
  }

  /// Takes a reserved attempt back: the check could not run, so it says nothing about the PIN.
  ///
  /// - Throws: `KeychainError` when the attempts cannot be written; the attempt stays counted.
  ///   `CancellationError` when the task is cancelled while it waits for another change.
  public func refundAttempt(_ before: PinAttemptRecord) async throws {
    try await changes.withLock {
      try preferences.setPinAttemptInfo(before)
    }
  }

  /// Clears every count and any lockout, after a right PIN.
  ///
  /// - Throws: `KeychainError` when the attempts cannot be written; nothing changes then.
  ///   `CancellationError` when the task is cancelled while it waits for another change.
  public func resetFailedAttempts() async throws {
    try await changes.withLock {
      try preferences.setPinAttemptInfo(PinAttemptRecord())
    }
  }

  /// Ends a lockout in its last second, the one the login screen's countdown ends on, as
  /// nyx-android's `LogInViewModel` calls `clearExpiredLockout` when `remainingLockoutSeconds` is
  /// down to 1, so the PIN typed next is checked. The counts stay: the total of wrong PINs picks
  /// the next lockout's length, and only a right PIN clears it (`resetFailedAttempts()`). A
  /// lockout with more than its last second left, or none, changes nothing; one that has already
  /// run out is ended by the read this makes (`settledRecord()`), and is not reported.
  ///
  /// - Returns: true when a lockout in its last second was ended.
  /// - Throws: `KeychainError` when the attempts cannot be read or written; nothing changes then.
  ///   `CancellationError` when the task is cancelled while it waits for another change.
  @discardableResult
  public func clearExpiredLockout() async throws -> Bool {
    try await changes.withLock {
      let status = status(of: try settledRecord())
      // The whole seconds round toward zero, so the last second is anything under 2 s left.
      guard status.isLockedOut, status.remainingLockoutSeconds <= 1 else { return false }
      var record = status.record
      record.lockoutEndElapsedMs = 0
      record.lockoutDurationMs = 0
      try preferences.setPinAttemptInfo(record)
      return true
    }
  }

  /// The attempts and the lockout time left, read now.
  ///
  /// - Throws: `KeychainError` when the attempts cannot be read.
  public func getAttemptStatus() async throws -> AttemptStatus {
    try await changes.withLock {
      status(of: try settledRecord())
    }
  }

  /// Whether a lockout is running now.
  ///
  /// - Throws: `KeychainError` when the attempts cannot be read.
  public func isLockedOut() async throws -> Bool {
    try await getAttemptStatus().isLockedOut
  }

  /// The whole seconds left of the running lockout, rounded toward zero; 0 when none is running.
  ///
  /// - Throws: `KeychainError` when the attempts cannot be read.
  public func getRemainingLockoutSeconds() async throws -> Int64 {
    try await getAttemptStatus().remainingLockoutSeconds
  }

  // MARK: Reading and re-anchoring

  /// The stored attempts: an empty record while none is stored. Called under `changes`.
  private func currentRecord() throws -> PinAttemptRecord {
    try preferences.currentPinAttemptInfo() ?? PinAttemptRecord()
  }

  /// The stored attempts after `reanchorAfterReboot()`, with a lockout that has run out ended: its
  /// duration and end are cleared and the counts stay, as `clearExpiredLockout()` leaves them. A
  /// lockout that ended on its own in this boot would otherwise look like one still running at the
  /// next reboot, and start over at its full length. The write is not needed for the answer, so a
  /// failure leaves it to the next read. Called under `changes`.
  private func settledRecord() throws -> PinAttemptRecord {
    try reanchorAfterReboot()
    var record = try currentRecord()
    guard record.lockoutDurationMs > 0, status(of: record).remainingLockoutMs == 0 else {
      return record
    }
    record.lockoutEndElapsedMs = 0
    record.lockoutDurationMs = 0
    try? preferences.setPinAttemptInfo(record)
    return record
  }

  /// A lockout that was running when the device rebooted can no longer be measured: the elapsed
  /// time it was set on is gone. How much of it passed while the device was off is not known, so
  /// it starts over at its full length, which only ever lengthens it. It runs once, before the
  /// first read or change of this process, since a boot ends every process; after it the stored
  /// lockout belongs to this boot. A write that fails leaves it to run again at the next call.
  /// Called under `changes`.
  private func reanchorAfterReboot() throws {
    if anchored.withLock({ $0 }) { return }
    if let record = try preferences.currentPinAttemptInfo(), record.lockoutDurationMs > 0,
      startedBeforeThisBoot(record)
    {
      var anchoredRecord = record
      anchoredRecord.lockoutEndElapsedMs = clock.elapsedMillis() &+ record.lockoutDurationMs
      anchoredRecord.bootId = clock.bootId() ?? ""
      try preferences.setPinAttemptInfo(anchoredRecord)
    }
    anchored.withLock { $0 = true }
  }

  /// The boot differs, or, when the system gives no boot identifier, the elapsed time is below the
  /// point the lockout started at, which it cannot be within one boot.
  private func startedBeforeThisBoot(_ record: PinAttemptRecord) -> Bool {
    if let bootId = clock.bootId(), bootId != record.bootId { return true }
    return clock.elapsedMillis() < record.lockoutEndElapsedMs &- record.lockoutDurationMs
  }

  /// The lockout time left in `record`: never more than the lockout is long, so a stored end from
  /// another boot's time cannot stretch it.
  private func status(of record: PinAttemptRecord) -> AttemptStatus {
    let remaining =
      record.lockoutDurationMs > 0
      ? min(max(record.lockoutEndElapsedMs &- clock.elapsedMillis(), 0), record.lockoutDurationMs)
      : 0
    return AttemptStatus(record: record, remainingLockoutMs: remaining)
  }
}

extension PinAttemptRecord {
  /// The wrong PINs left before the next lockout.
  public var remainingAttempts: Int {
    PinAttemptManager.maxAttempts - failedAttempts % PinAttemptManager.maxAttempts
  }
}

extension Duration {
  /// The duration in whole milliseconds, rounded toward zero.
  fileprivate var milliseconds: Int64 {
    components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
  }
}
