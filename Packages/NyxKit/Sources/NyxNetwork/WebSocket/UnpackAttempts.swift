import NyxFoundation
import os

/// Counts, per frame, the deliveries that failed to unpack with a failure that may be transient,
/// so `WebSocketManager` can settle a frame that fails the same way on every delivery.
///
/// The count is per frame, keyed on `MediatorEnvelope.Inbound.redeliveryKey`, because the mediator
/// mints a new random `delivery_id` for every delivery of the same stored message, reclaims
/// included. A count keyed on the delivery id would start again at one on every delivery and stay
/// below any cap. The mediator still accepts an ACK for any delivery id it issued for that entry,
/// so the delivery that reaches the cap is ACKed by its own id.
///
/// Only the SHA-256 digest of the key is kept: recognising a frame takes its digest, and the frame
/// text stays with the delivery that carried it. Logs built from this class carry counts only.
///
/// An entry stays after its frame has been ACKed. When that ACK is lost, the mediator delivers the
/// frame again, its count is already at the cap, and that delivery is ACKed at once rather than
/// starting a fresh count.
///
/// The map is bounded at `capacity` digests. When it is full, the entry recorded least recently
/// makes room, so a frame that keeps coming back keeps its count while frames that have stopped
/// failing age out. The mediator has at most ten deliveries in flight per consumer, so the bound
/// sits far above the frames that can be failing at one time; it keeps a long-lived process from
/// growing the map without end.
///
/// Thread-safe: the lock covers plain map operations only.
final class UnpackAttempts: Sendable {
  private struct State: Sendable {
    /// Failure counts by hex SHA-256 of the redelivery key.
    var counts: [String: Int] = [:]
    /// The digests in `counts`, least recently recorded first.
    var order: [String] = []
  }

  private let capacity: Int
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// A count of at most `capacity` frames.
  init(capacity: Int = AppConstants.WebSocket.unpackAttemptsCapacity) {
    precondition(capacity > 0, "capacity must be positive")
    self.capacity = capacity
  }

  /// How many frames are counted right now, for logs and tests.
  var size: Int { state.withLock { $0.counts.count } }

  /// Records one transient unpack failure of the frame `redeliveryKey` identifies and returns the
  /// number of failures recorded for that frame, this one included.
  func record(_ redeliveryKey: String) -> Int {
    let digest = FrameDigest.of(redeliveryKey)
    return state.withLock { state in
      let failures = (state.counts[digest] ?? 0) + 1
      if state.counts[digest] != nil, let index = state.order.firstIndex(of: digest) {
        state.order.remove(at: index)
      }
      state.counts[digest] = failures
      state.order.append(digest)
      if state.counts.count > capacity {
        let eldest = state.order.removeFirst()
        state.counts[eldest] = nil
      }
      return failures
    }
  }

  /// Every string the instance holds, its digests and counts, for the test that no frame text is
  /// kept.
  var storedStrings: [String] {
    state.withLock { state in
      Array(state.counts.keys) + state.counts.values.map(String.init) + state.order
    }
  }
}
