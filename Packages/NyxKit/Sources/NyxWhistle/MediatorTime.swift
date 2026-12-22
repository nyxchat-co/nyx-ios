import Foundation
import NyxFoundation

/// The mediator's clock as one link read it: the `Date` of its upgrade response, carried forward on
/// the monotonic clock. A direct frame of a mailbox or whistle link is stamped with it and never
/// with the device's clock, whose offset could tell two of one phone's links apart.
struct MediatorTime: Sendable, Equatable {
  private let seconds: UInt64
  private let readAt: ContinuousClock.Instant

  /// Nil when the upgrade carried no usable date.
  init?(upgradeDate: Date?, readAt: ContinuousClock.Instant) {
    guard let upgradeDate, upgradeDate.timeIntervalSince1970 >= 1 else { return nil }
    seconds = UInt64(upgradeDate.timeIntervalSince1970)
    self.readAt = readAt
  }

  /// The mediator's time now, in seconds since the epoch.
  func now(on clock: any NyxClock) -> UInt64 {
    seconds + UInt64(max(0, (clock.monotonicNow - readAt).components.seconds))
  }
}
