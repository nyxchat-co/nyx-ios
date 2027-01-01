import NyxProtocol
import os

/// Correlates outbound DIDComm messages with the mediator's ACK or NACK.
///
/// The mediator ACKs a client message with `body.ids` containing the `id` the client put into its
/// packed message, and a peer message's forward with the id of the forward (`RoutedFrame.ackId`,
/// which Navia's pack returns), so a waiter is keyed by that outbound message id. A NACK naming the
/// id ends the waiter with the refusal. Ids are compared by their code units, as Kotlin compares
/// the keys of its map.
///
/// Registration has to happen before the message is written to the socket, otherwise a fast ACK
/// can arrive before there is anything to complete.
public final class AckTracker: AckTracking {
  private let waiters = OSAllocatedUnfairLock(initialState: [WireID: AsyncOneShot<AckWait>]())

  public init() {}

  /// Number of outbound messages currently waiting for an ACK. For diagnostics and tests.
  public var pendingCount: Int { waiters.withLock { $0.count } }

  /// Registers a waiter for `messageID`. Must be called before the message is sent. Calling twice
  /// for the same id returns the same waiter.
  public func register(_ messageID: String) -> AsyncOneShot<AckWait> {
    waiters.withLock { waiters in
      let key = WireID(messageID)
      if let waiter = waiters[key] { return waiter }
      let waiter = AsyncOneShot<AckWait>()
      waiters[key] = waiter
      return waiter
    }
  }

  /// Drops the waiter for `messageID` without completing it.
  public func unregister(_ messageID: String) {
    _ = waiters.withLock { $0.removeValue(forKey: WireID(messageID)) }
  }

  /// Completes every waiter whose id appears in `ackedIDs`.
  ///
  /// - Returns: how many outstanding waiters this ACK resolved.
  @discardableResult
  public func onAckReceived(_ ackedIDs: [String]) -> Int {
    let matched: [AsyncOneShot<AckWait>] = waiters.withLock { waiters in
      ackedIDs.compactMap { waiters.removeValue(forKey: WireID($0)) }
    }
    for waiter in matched { waiter.complete(.acked) }
    return matched.count
  }

  /// Ends every waiter whose id appears in `nackedIDs` with the refusal `code`,
  /// `retryAfterSeconds` and `closed`: the mediator refused that message.
  ///
  /// - Returns: how many outstanding waiters this NACK resolved.
  @discardableResult
  public func onNackReceived(
    _ nackedIDs: [String], code: NackCode, retryAfterSeconds: Int64?, closed: Bool
  ) -> Int {
    let matched: [AsyncOneShot<AckWait>] = waiters.withLock { waiters in
      nackedIDs.compactMap { waiters.removeValue(forKey: WireID($0)) }
    }
    for waiter in matched {
      waiter.complete(
        .nacked(code: code, retryAfterSeconds: retryAfterSeconds, closed: closed))
    }
    return matched.count
  }

  /// Fails every outstanding waiter with `reason`: used when the socket drops, so callers stop
  /// waiting for an ACK that can no longer arrive. The failure is a value the caller maps
  /// (`AckWait.failed`), not a cancellation, as Android's `IOException` is.
  public func failAll(reason: String) {
    let all: [AsyncOneShot<AckWait>] = waiters.withLock { waiters in
      defer { waiters = [:] }
      return Array(waiters.values)
    }
    for waiter in all { waiter.complete(.failed(reason: reason)) }
  }
}

/// What the socket manager needs from its ACK tracker: `AckTracker`, which tests wrap to act at
/// the moment an ACK lands.
protocol AckTracking: MediatorAckWaiting {
  /// Completes every waiter whose id appears in `ackedIDs`, and returns how many it completed.
  func onAckReceived(_ ackedIDs: [String]) -> Int

  /// Ends every waiter whose id appears in `nackedIDs` with a refusal, and returns how many it
  /// ended.
  func onNackReceived(
    _ nackedIDs: [String], code: NackCode, retryAfterSeconds: Int64?, closed: Bool
  ) -> Int

  /// Fails every outstanding waiter with `reason`.
  func failAll(reason: String)
}
