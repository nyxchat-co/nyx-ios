import os

/// How far this device's clock runs ahead of the mediator's, learned on one connection: the port
/// of nyx-android's `data/websocket/MediatorClockOffset.kt`.
///
/// An inbound message is stamped with the mediator's `received_at`, but the device's own messages
/// carry the device clock. With the device a couple of minutes ahead, a reply the other side sent
/// a second after our message would sort above it. The connection's own reply to the upgrade request
/// carries the mediator's `Date`, which is the clock difference with no queue in it, and
/// `seed(serverTime:now:)` takes it. Every frame shows `now - received_at`, the clock difference plus
/// the time the frame spent on its way, so a frame can only refine the estimate downwards.
/// `adjust(_:now:)` moves a mediator time onto the device clock with it. The estimate starts afresh
/// on every connection, since a clock can be set between two.
///
/// A frame alone makes no estimate: after a long offline stretch the first ones are hours old, and
/// would all be stamped with the time they were fetched. So a connection whose reply carries no
/// `Date` has none.
public final class MediatorClockOffset: Sendable {
  private let smallest = OSAllocatedUnfairLock<Int64?>(initialState: nil)

  public init() {}

  /// Takes the mediator's clock reading `serverTime`, seen at device time `now`, as a sample.
  public func seed(serverTime: Int64, now: Int64) {
    let sample = now &- serverTime
    smallest.withLock { $0 = min($0 ?? sample, sample) }
  }

  /// How far the device clock runs ahead, in milliseconds, or nil while there is no estimate.
  public var aheadMillis: Int64? { smallest.withLock { $0 } }

  /// `receivedAt` on the device clock, never later than `now`; as it is while there is no estimate.
  public func adjust(_ receivedAt: Int64, now: Int64) -> Int64 {
    let offset = smallest.withLock { current in
      current = current.map { min($0, now &- receivedAt) }
      return current ?? 0
    }
    return min(receivedAt &+ offset, now)
  }
}
