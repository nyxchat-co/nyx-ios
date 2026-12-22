import Foundation
import NyxDomain
import NyxSecurity

/// `PresenceClock` on the system: the monotonic clock that no change of the date moves, the boot's
/// identity (`kern.bootsessionuuid`, which a change of the wall clock does not touch, where
/// `kern.boottime` would move with it and show a new boot), and the wall clock.
struct SystemPresenceClock: PresenceClock {
  let monotonic: any MonotonicClock

  init(monotonic: any MonotonicClock = SystemMonotonicClock()) {
    self.monotonic = monotonic
  }

  func now() -> PresenceNow {
    PresenceNow(
      elapsedMs: max(0, monotonic.elapsedMillis()), boot: monotonic.bootId(),
      wallMs: max(0, Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down))))
  }
}
