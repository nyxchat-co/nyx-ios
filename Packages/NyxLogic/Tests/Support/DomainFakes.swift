import NyxDomain
import os

/// A `LockDeadlineCheck` whose answer the test sets: true while the session is closing after a
/// lock. It counts the checks, and records each one in `steps` as "deadline check" when given a
/// timeline.
public final class FakeLockDeadlineCheck: LockDeadlineCheck {
  private let state = OSAllocatedUnfairLock(initialState: (closing: false, checks: 0))

  /// Where each check is recorded, in order with the other fakes' events, when the test gave one.
  public let steps: Timeline?

  public init(closing: Bool = false, steps: Timeline? = nil) {
    self.steps = steps
    state.withLock { $0.closing = closing }
  }

  /// What the check answers from now on.
  public var closing: Bool {
    get { state.withLock { $0.closing } }
    set { state.withLock { $0.closing = newValue } }
  }

  /// How many times the check ran.
  public var checks: Int { state.withLock { $0.checks } }

  public func lockIfDeadlinePassed() -> Bool {
    steps?.record("deadline check")
    return state.withLock { state in
      state.checks += 1
      return state.closing
    }
  }
}

/// A `MediatorDidRepository` that holds the socket DID the test sets, or none, or fails with the
/// `failure` it sets. It counts the reads, and runs the `onRead` hook at each read before it
/// answers: Android's mocked repository with an answer.
public final class FakeMediatorDidRepository: MediatorDidRepository {
  private let state = OSAllocatedUnfairLock(
    initialState: (
      did: String?.none, failure: (any Error)?.none, reads: 0, onRead: (@Sendable () -> Void)?.none
    ))

  public init(did: String? = nil) {
    state.withLock { $0.did = did }
  }

  /// The DID the repository holds from now on.
  public var did: String? {
    get { state.withLock { $0.did } }
    set { state.withLock { $0.did = newValue } }
  }

  /// The error each read throws from now on, or nil for none.
  public var failure: (any Error)? {
    get { state.withLock { $0.failure } }
    set { state.withLock { $0.failure = newValue } }
  }

  /// How many times the DID was read.
  public var reads: Int { state.withLock { $0.reads } }

  /// Runs `body` at each read, outside the fake's lock, before it answers; the read answers the
  /// DID held once `body` returns.
  public func onRead(_ body: (@Sendable () -> Void)?) {
    state.withLock { $0.onRead = body }
  }

  public func getOwnMediatorDid() async throws -> String? {
    state.withLock { $0.onRead }?()
    return try state.withLock { state in
      state.reads += 1
      if let failure = state.failure { throw failure }
      return state.did
    }
  }
}
