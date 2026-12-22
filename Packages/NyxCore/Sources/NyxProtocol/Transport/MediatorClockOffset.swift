import os

/// How far this device's clock runs ahead of the mediator's, learned on one connection: the port
/// of nyx-android's `data/websocket/MediatorClockOffset.kt`.
///
/// An inbound message is stamped with the mediator's `received_at`, but the device's own messages
/// carry the device clock. With the device a couple of minutes ahead, a reply the other side sent
/// a second after our message would sort above it. Every frame shows `now - received_at`, which is
/// the clock difference plus the time the frame spent on its way, so the smallest value seen on a
/// connection is the best estimate of the difference. `adjust(_:now:)` moves a mediator time onto
/// the device clock with it. The estimate starts afresh on every connection, since a clock can be
/// set between two.
///
/// Frames alone would misread a queue: the first frames after a long offline stretch are hours old,
/// and an estimate taken from them would stamp every one of them with the time it was fetched. The
/// connection's own reply to the upgrade request carries the mediator's `Date`, which is the clock
/// difference with no queue in it, so `seed(serverTime:now:)` takes it first and the frames only
/// refine it downwards.
public final class MediatorClockOffset: Sendable {
  private let smallest = OSAllocatedUnfairLock<Int64?>(initialState: nil)

  public init() {}

  /// Takes the mediator's clock reading `serverTime`, seen at device time `now`, as a sample.
  public func seed(serverTime: Int64, now: Int64) {
    _ = lower(to: now &- serverTime)
  }

  /// `receivedAt` on the device clock, never later than `now`. A frame older than any seen before
  /// lowers the estimate first, so the first frame of a connection gets an offset of its own delay.
  public func adjust(_ receivedAt: Int64, now: Int64) -> Int64 {
    let offset = lower(to: now &- receivedAt)
    return min(receivedAt &+ offset, now)
  }

  /// Keeps the smaller of the estimate and `sample`, and returns it.
  private func lower(to sample: Int64) -> Int64 {
    smallest.withLock { current in
      let next = current.map { min($0, sample) } ?? sample
      current = next
      return next
    }
  }
}
