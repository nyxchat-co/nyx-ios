import Foundation
import os

/// The two clocks the app reads, injectable so tests can set them: a monotonic one for timeouts
/// and deadlines, and the wall clock for timestamps.
///
/// nyx-android reads `SystemClock.elapsedRealtime` for the first and `System.currentTimeMillis`
/// for the second. Measure a deadline on the monotonic clock: the wall clock is user-settable, so
/// someone holding the device could wind it back and walk straight past a timeout.
public protocol NyxClock: Sendable {
  /// Now on the monotonic clock: `ContinuousClock`, which keeps counting while the device sleeps,
  /// as `elapsedRealtime` does, and which nobody can set.
  var monotonicNow: ContinuousClock.Instant { get }

  /// Now on the wall clock, which the user can set.
  var wallNow: Date { get }
}

extension NyxClock {
  /// `wallNow` in milliseconds since 1970-01-01 00:00 UTC, rounded down: the timestamps
  /// nyx-android stores (`System.currentTimeMillis`).
  public var currentTimeMillis: Int64 {
    Int64((wallNow.timeIntervalSince1970 * 1_000).rounded(.down))
  }

  /// Returns once the wall clock reaches `time`, in milliseconds since 1970. The wait is made of
  /// sleeps on `sleeper` of at most 30 s each, so a phone that slept through the time catches up
  /// within a slice of waking.
  public func wait(until time: Int64, sleeper: any Clock<Duration>) async throws {
    while true {
      let remaining = time - currentTimeMillis
      if remaining <= 0 { return }
      try await sleeper.sleep(for: .milliseconds(min(remaining, 30_000)))
    }
  }
}

extension Duration {
  /// The duration in whole milliseconds, rounded toward zero: what nyx-android's `Long`
  /// millisecond constants hold, for the modules that hand a duration to a millisecond API.
  public var wholeMilliseconds: Int64 {
    components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
  }

  /// The duration in whole seconds, rounded toward zero.
  public var wholeSeconds: Int64 { components.seconds }

  /// The duration in seconds.
  var timeInterval: TimeInterval {
    TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
  }
}

/// The device's clocks.
public struct SystemClock: NyxClock {
  public init() {}

  public var monotonicNow: ContinuousClock.Instant { .now }

  public var wallNow: Date { Date() }
}

/// Clocks that move only when told to, for tests.
public final class ManualClock: NyxClock {
  private struct State: Sendable {
    var monotonic: ContinuousClock.Instant
    var wall: Date
  }

  private let state: OSAllocatedUnfairLock<State>

  /// Clocks that read `monotonic` and `wall` until moved.
  public init(monotonic: ContinuousClock.Instant = .now, wall: Date) {
    state = OSAllocatedUnfairLock(initialState: State(monotonic: monotonic, wall: wall))
  }

  /// Clocks that read `monotonic` and `wallMillis` milliseconds since 1970 until moved.
  public convenience init(monotonic: ContinuousClock.Instant = .now, wallMillis: Int64) {
    self.init(monotonic: monotonic, wall: Date(timeIntervalSince1970: Double(wallMillis) / 1_000))
  }

  public var monotonicNow: ContinuousClock.Instant { state.withLock { $0.monotonic } }

  public var wallNow: Date { state.withLock { $0.wall } }

  /// Moves both clocks forward by `duration`, as time passing does.
  public func advance(by duration: Duration) {
    state.withLock { state in
      state.monotonic += duration
      state.wall += duration.timeInterval
    }
  }

  /// Sets the wall clock to `date` and leaves the monotonic clock, as a user changing the time
  /// does.
  public func setWall(_ date: Date) {
    state.withLock { $0.wall = date }
  }
}
