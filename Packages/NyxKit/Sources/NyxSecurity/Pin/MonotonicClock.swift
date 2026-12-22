import Darwin
import Foundation

/// The clock the PIN lockout runs on: a time that the user's date and time settings cannot move,
/// and an identifier of the device's boot, which says when that time started over. The port of
/// nyx-android's `data/security/MonotonicClock.kt`, with the boot's identifier where Android has a
/// boot count.
public protocol MonotonicClock: Sendable {
  /// Milliseconds since an arbitrary point of the boot, asleep included. Starts over at every
  /// boot.
  func elapsedMillis() -> Int64

  /// An identifier of the current boot, or nil when the system does not give one.
  func bootId() -> String?
}

/// `MonotonicClock` over `CLOCK_MONOTONIC_RAW`, which keeps counting while the device sleeps and
/// which no change of the date or the time zone moves, and `kern.bootsessionuuid`.
public struct SystemMonotonicClock: MonotonicClock {
  public init() {}

  public func elapsedMillis() -> Int64 {
    Int64(clamping: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000)
  }

  public func bootId() -> String? {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else {
      return nil
    }
    var bytes = [CChar](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return nil }
    let id = String(cString: bytes)
    return id.isEmpty ? nil : id
  }
}
