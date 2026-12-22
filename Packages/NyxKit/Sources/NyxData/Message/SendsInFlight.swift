import NyxDomain
import os

/// The messages this process is actively sending right now, with the number of attempts holding
/// each one. The stale-send sweep and the expiry sweep both leave a row listed here to the attempt
/// that works on it.
///
/// A count rather than a set: an attempt that registers and then finds the row already claimed
/// backs out, and its exit leaves the registration of the attempt that is still sending intact.
public final class SendsInFlight: Sendable {
  private let held = OSAllocatedUnfairLock(initialState: [CodeUnitKey: Int]())

  public init() {}

  /// Registers one more attempt on `messageId` and returns how many hold it now, this one included.
  func enter(_ messageId: String) -> Int {
    held.withLock { held in
      let count = held[CodeUnitKey(messageId), default: 0] + 1
      held[CodeUnitKey(messageId)] = count
      return count
    }
  }

  func leave(_ messageId: String) {
    held.withLock { held in
      let key = CodeUnitKey(messageId)
      guard let count = held[key] else { return }
      held[key] = count > 1 ? count - 1 : nil
    }
  }

  func holds(_ messageId: String) -> Bool {
    held.withLock { $0[CodeUnitKey(messageId)] != nil }
  }
}
