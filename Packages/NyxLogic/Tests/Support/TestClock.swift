import os

/// A `Clock` that moves only when a test moves it: the virtual time of kotlinx-coroutines-test's
/// `TestCoroutineScheduler`, for code that takes `any Clock<Duration>`.
///
/// A sleeper parks until `advance(by:)` or `advance(to:)` moves the clock to its deadline or past
/// it; then the sleepers due are resumed in deadline order, ties in the order they parked. A sleep
/// to a deadline already reached returns at once, and a cancelled sleeper throws
/// `CancellationError` at once. The instant starts at zero.
public final class TestClock: Clock, Sendable {
  /// An instant of the test's virtual time: the time since the clock was made.
  public struct Instant: InstantProtocol, CustomStringConvertible {
    /// The virtual time since the clock was made.
    public var offset: Duration

    public init(offset: Duration = .zero) {
      self.offset = offset
    }

    public func advanced(by duration: Duration) -> Instant {
      Instant(offset: offset + duration)
    }

    public func duration(to other: Instant) -> Duration {
      other.offset - offset
    }

    public static func < (lhs: Instant, rhs: Instant) -> Bool {
      lhs.offset < rhs.offset
    }

    public var description: String { "\(offset)" }
  }

  private struct Sleeper: Sendable {
    var order: UInt64
    var deadline: Instant
    var continuation: CheckedContinuation<Void, any Error>
  }

  private struct State: Sendable {
    var now = Instant()
    var sleepers: [UInt64: Sleeper] = [:]
    var cancelled: Set<UInt64> = []
    var nextOrder: UInt64 = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public var now: Instant { state.withLock { $0.now } }

  public var minimumResolution: Duration { .zero }

  /// The sleepers parked now.
  public var sleeperCount: Int { state.withLock { $0.sleepers.count } }

  /// How many sleeps were asked for since the clock was made, whether they parked, returned at
  /// once or were cancelled: each one takes the next order.
  public var sleepRequestCount: Int { state.withLock { Int($0.nextOrder) } }

  /// The deadlines of the sleepers parked now, earliest first, ties in the order they parked.
  ///
  /// It reads the clock's own state, which `advance(by:)` and `advance(to:)` update before they
  /// return, so a check on it does not race the sleepers they resume: a sleeper still listed after
  /// an advance has not been released, and one released is gone, whatever its task does next.
  public var deadlines: [Instant] {
    state.withLock { state in
      state.sleepers.values
        .sorted { ($0.deadline, $0.order) < ($1.deadline, $1.order) }
        .map(\.deadline)
    }
  }

  /// The earliest deadline of a parked sleeper, or nil when none is parked.
  public var nextDeadline: Instant? {
    state.withLock { $0.sleepers.values.map(\.deadline).min() }
  }

  public func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
    let order = state.withLock { state in
      defer { state.nextOrder &+= 1 }
      return state.nextOrder
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let resumeNow: Result<Void, any Error>? = state.withLock { state in
          if state.cancelled.remove(order) != nil { return .failure(CancellationError()) }
          if deadline <= state.now { return .success(()) }
          state.sleepers[order] = Sleeper(
            order: order, deadline: deadline, continuation: continuation)
          return nil
        }
        if let resumeNow { continuation.resume(with: resumeNow) }
      }
    } onCancel: {
      let sleeper: Sleeper? = state.withLock { state in
        if let sleeper = state.sleepers.removeValue(forKey: order) { return sleeper }
        state.cancelled.insert(order)
        return nil
      }
      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }

  /// Moves the clock forward by `duration` and resumes every sleeper now due.
  public func advance(by duration: Duration) {
    advance(to: now.advanced(by: duration))
  }

  /// Moves the clock to `instant`, unless it is there or past it already, and resumes every
  /// sleeper now due.
  public func advance(to instant: Instant) {
    let due: [Sleeper] = state.withLock { state in
      if state.now < instant { state.now = instant }
      let now = state.now
      let due = state.sleepers.values
        .filter { $0.deadline <= now }
        .sorted { ($0.deadline, $0.order) < ($1.deadline, $1.order) }
      for sleeper in due { state.sleepers[sleeper.order] = nil }
      return due
    }
    for sleeper in due { sleeper.continuation.resume() }
  }

  /// Waits, in real time and for at most `timeout`, until at least `count` sleepers are parked.
  ///
  /// - Returns: false when the time ran out first.
  @discardableResult
  public func waitForSleepers(_ count: Int, timeout: Duration = .seconds(5)) async -> Bool {
    await waitUntil(timeout: timeout) { self.sleeperCount >= count }
  }
}

extension TestClock.Instant {
  /// The instant `offset` after the clock was made.
  public static func at(_ offset: Duration) -> TestClock.Instant {
    TestClock.Instant(offset: offset)
  }
}
