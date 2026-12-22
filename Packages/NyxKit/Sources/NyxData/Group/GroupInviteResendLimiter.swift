import os

/// Lets one pending invite go out again at most once a minute per contact and group. The window
/// lives in memory only: a restart forgets it, which costs at most one extra resend.
final class GroupInviteResendLimiter: Sendable {
  static let window = Duration.seconds(60)

  private let lastResend = OSAllocatedUnfairLock(initialState: [String: ContinuousClock.Instant]())

  /// True and starts a new window when `now`, a reading of the monotonic clock, is at least
  /// `window` past the last resend.
  func tryAcquire(groupId: String, contactPairwiseDid: String, now: ContinuousClock.Instant)
    -> Bool
  {
    let key = "\(groupId)|\(contactPairwiseDid)"
    return lastResend.withLock { windows in
      if let last = windows[key], now - last < Self.window { return false }
      windows[key] = now
      return true
    }
  }

  /// Frees the window again when the resend never left the device.
  func release(groupId: String, contactPairwiseDid: String) {
    lastResend.withLock { _ = $0.removeValue(forKey: "\(groupId)|\(contactPairwiseDid)") }
  }
}
