import NyxFoundation
import os

// The helpers the hand-written fakes and the tests that drive them share: what Mockito's
// `thenReturn(a).thenReturn(b)`, a `CompletableDeferred`, `awaitCancellation()`, `flowOf`,
// `runCurrent()` and the virtual clock of `runTest` give nyx-android's tests.

/// Whether the tests run on iOS, the simulator or a device, and not on the macOS host
/// (`scripts/test-host.sh`): the gate of a test of what only iOS does, such as the file protection
/// classes and the Keychain's access groups.
public let runsOnIOS: Bool = {
  #if os(iOS)
    true
  #else
    false
  #endif
}()

/// An error a fake throws, with the text Android's tests give their `RuntimeException`s. Its
/// description is that text, so the domain reads it as the exception's `message`.
public struct TestFailure: Error, Hashable, Sendable, CustomStringConvertible {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}

/// An error a fake throws with no text, as Android's tests throw `RuntimeException()`: the domain
/// reads no `message` from it, so a use case falls back to its default text.
public struct MessagelessFailure: Error, Hashable, Sendable {
  public init() {}
}

/// The events the stubs of several fakes record, in the order they happened: what Mockito's
/// `inOrder` across mocks checks.
public final class Timeline: Sendable {
  private let recorded = OSAllocatedUnfairLock<[String]>(initialState: [])

  public init() {}

  /// Every event so far, in order.
  public var events: [String] { recorded.withLock { $0 } }

  /// Appends `event`.
  public func record(_ event: String) {
    recorded.withLock { $0.append(event) }
  }
}

/// Successive answers of a stub, as Mockito's chained `thenReturn`: each call takes the next one,
/// and the last one answers every call after it.
public final class Replies<Value: Sendable>: Sendable {
  private let remaining: OSAllocatedUnfairLock<[Value]>

  public convenience init(_ first: Value, _ rest: Value...) {
    self.init(first, then: rest)
  }

  /// Answers `first`, then each of `rest` in turn.
  public init(_ first: Value, then rest: [Value]) {
    remaining = OSAllocatedUnfairLock(initialState: [first] + rest)
  }

  /// The next answer.
  public func next() -> Value {
    remaining.withLock { remaining in
      remaining.count > 1 ? remaining.removeFirst() : remaining[0]
    }
  }
}

/// Answers by argument, as Mockito's `whenever(f(x)).thenReturn(...)` stubs pile up: each key
/// answers with its own `Replies`, and a key never set answers nil.
public final class StubTable<Value: Sendable>: Sendable {
  private let table = OSAllocatedUnfairLock<[String: Replies<Value>]>(initialState: [:])

  public init() {}

  /// Makes `key` answer `first`, then each of `rest` in turn, the last one for good.
  public func set(_ key: String, _ first: Value, _ rest: Value...) {
    let replies = Replies(first, then: rest)
    table.withLock { $0[key] = replies }
  }

  /// The next answer for `key`, or nil when it was never set.
  public func answer(_ key: String) -> Value? {
    table.withLock { $0[key] }?.next()
  }
}

/// A gate a stub waits at until the test opens it: a `CompletableDeferred<Unit>`.
public final class TestGate: Sendable {
  private struct State: Sendable {
    var isOpen = false
    var nextWaiter = 0
    var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Returns once the gate is open, at once when it is already.
  ///
  /// - Throws: `CancellationError` when the waiting task is cancelled first.
  public func wait() async throws {
    let id = state.withLock { state in
      defer { state.nextWaiter += 1 }
      return state.nextWaiter
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let resumeNow: Bool = state.withLock { state in
          if state.isOpen || Task.isCancelled { return true }
          state.waiters[id] = continuation
          return false
        }
        // A task cancelled before it got here has had its cancellation handler run on nothing.
        if resumeNow { continuation.resume() }
      }
    } onCancel: {
      let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
      waiter?.resume(throwing: CancellationError())
    }
    try Task.checkCancellation()
  }

  /// Opens the gate for every waiter, now and later.
  public func open() {
    let waiters = state.withLock { state in
      state.isOpen = true
      defer { state.waiters = [:] }
      return Array(state.waiters.values)
    }
    for waiter in waiters { waiter.resume() }
  }
}

/// Waits until the task is cancelled, then throws `CancellationError`: Kotlin's
/// `awaitCancellation()`.
public func awaitCancellation() async throws -> Never {
  while true {
    try await Task.sleep(for: .seconds(60))
  }
}

/// Time a test moves by hand, for a class that waits through a `sleep` seam: the virtual clock of
/// kotlinx-coroutines-test (`currentTime`, `advanceTimeBy`).
///
/// A sleeper waits until `advance(by:)` has moved `now` to its deadline. With `autoAdvance`, a
/// sleep moves `now` itself and returns at once, as `runTest` skips a delay when nothing else is
/// waiting.
public final class VirtualTime: Sendable {
  private struct Sleeper: Sendable {
    let deadline: Duration
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State: Sendable {
    var now: Duration = .zero
    var nextSleeper = 0
    var sleepers: [Int: Sleeper] = [:]
    /// Sleepers cancelled before they had started waiting.
    var cancelled: Set<Int> = []
  }

  private let autoAdvance: Bool
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(autoAdvance: Bool = false) {
    self.autoAdvance = autoAdvance
  }

  /// How far the time has moved since the start.
  public var now: Duration { state.withLock { $0.now } }

  /// How many sleepers are waiting.
  public var sleeperCount: Int { state.withLock { $0.sleepers.count } }

  /// Returns once the time has moved `duration` past now.
  ///
  /// - Throws: `CancellationError` when the sleeping task is cancelled first.
  public func sleep(for duration: Duration) async throws {
    try Task.checkCancellation()
    if autoAdvance {
      state.withLock { $0.now += duration }
      return
    }
    let id = state.withLock { state in
      defer { state.nextSleeper += 1 }
      return state.nextSleeper
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let outcome: Result<Bool, CancellationError> = state.withLock { state in
          if state.cancelled.remove(id) != nil { return .failure(CancellationError()) }
          if duration <= .zero { return .success(true) }
          state.sleepers[id] = Sleeper(deadline: state.now + duration, continuation: continuation)
          return .success(false)
        }
        switch outcome {
        case .success(true): continuation.resume()
        case .success(false): break
        case .failure(let cancellation): continuation.resume(throwing: cancellation)
        }
      }
    } onCancel: {
      let sleeper: Sleeper? = state.withLock { state in
        guard let sleeper = state.sleepers.removeValue(forKey: id) else {
          state.cancelled.insert(id)
          return nil
        }
        return sleeper
      }
      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }

  /// Moves the time on by `duration`, waking every sleeper whose deadline it reaches.
  public func advance(by duration: Duration) {
    let due = state.withLock { state in
      state.now += duration
      let due = state.sleepers.filter { $0.value.deadline <= state.now }
      for id in due.keys { state.sleepers.removeValue(forKey: id) }
      return due.values.map(\.continuation)
    }
    for continuation in due { continuation.resume() }
  }
}

/// Polls `condition` until it holds: what `runCurrent()` waits for in a test that runs on real
/// threads. `condition` runs on the caller's actor, so a main-actor test can read main-actor state
/// in it.
///
/// The default timeout is a minute, far past what a loaded machine needs, so a condition that
/// never holds ends the wait instead of hanging the run: a suite's time limit only cancels its
/// test, and nothing outside the test bounds it. A shorter `timeout` is for the test that expects
/// nothing to happen. A cancelled caller ends the wait too.
///
/// - Returns: Whether `condition` held before the timeout, for the test to expect.
@discardableResult
public func waitUntil(
  timeout: Duration = .seconds(60), isolation: isolated (any Actor)? = #isolation,
  _ condition: () -> Bool
) async -> Bool {
  let clock = ContinuousClock()
  let deadline = clock.now.advanced(by: timeout)
  while !condition() {
    if clock.now >= deadline { return false }
    do { try await Task.sleep(for: .milliseconds(1)) } catch { return false }
  }
  return true
}

/// Streams for a fake to return: Kotlin's `flowOf` and a flow that fails.
public enum TestStreams {
  /// A stream of `elements`, then its end.
  public static func of<Element: Sendable>(_ elements: Element...) -> AsyncThrowingStream<
    Element, any Error
  > {
    AsyncThrowingStream { continuation in
      for element in elements { continuation.yield(element) }
      continuation.finish()
    }
  }

  /// A stream that fails with `error` before any element.
  public static func failing<Element>(_ error: any Error) -> AsyncThrowingStream<Element, any Error>
  {
    AsyncThrowingStream { continuation in continuation.finish(throwing: error) }
  }
}

/// Collects every element of `stream` until its end.
public func collect<Element>(_ stream: AsyncThrowingStream<Element, any Error>) async throws
  -> [Element]
{
  var elements: [Element] = []
  for try await element in stream { elements.append(element) }
  return elements
}

/// The first element of `stream`, or nil when it ends without one: Kotlin's `Flow.first()`, with
/// nil where Kotlin throws `NoSuchElementException`.
public func first<Element>(_ stream: AsyncThrowingStream<Element, any Error>) async throws
  -> Element?
{
  for try await element in stream { return element }
  return nil
}

/// A `LogSink` that keeps every line written to it, for the tests that pin what a class logs. It
/// can also run an action once, from inside the first line that matches, as Android's tests hook
/// `ShadowLog.stream`.
public final class RecordingLogSink: LogSink {
  /// One line as `NyxLog` wrote it, already sanitized.
  public struct Entry: Equatable, Sendable {
    public let level: NyxLog.Level
    public let category: String
    public let message: String

    public init(level: NyxLog.Level, category: String, message: String) {
      self.level = level
      self.category = category
      self.message = message
    }
  }

  private struct LineHook: Sendable {
    var matches: @Sendable (String) -> Bool
    var action: @Sendable () -> Void
    var fired: Bool
  }

  private let recorded = OSAllocatedUnfairLock<[Entry]>(initialState: [])
  private let hook = OSAllocatedUnfairLock<LineHook?>(initialState: nil)

  public init() {}

  /// Every line so far, in the order it was written.
  public var entries: [Entry] { recorded.withLock { $0 } }

  /// The messages of every line so far, in order.
  public var messages: [String] { entries.map(\.message) }

  /// The messages of the lines at `level`, in order.
  public func messages(at level: NyxLog.Level) -> [String] {
    entries.filter { $0.level == level }.map(\.message)
  }

  /// Runs `action` from inside the first line written from now on whose message `matches`, after
  /// the line is recorded and outside the sink's locks.
  public func onFirstLine(
    matching matches: @escaping @Sendable (String) -> Bool,
    _ action: @escaping @Sendable () -> Void
  ) {
    hook.withLock { $0 = LineHook(matches: matches, action: action, fired: false) }
  }

  /// True once the action armed with `onFirstLine` ran.
  public var fired: Bool { hook.withLock { $0?.fired ?? false } }

  public func write(_ level: NyxLog.Level, category: String, message: String) {
    recorded.withLock { $0.append(Entry(level: level, category: category, message: message)) }
    let action: (@Sendable () -> Void)? = hook.withLock { hook in
      guard let armed = hook, !armed.fired, armed.matches(message) else { return nil }
      hook?.fired = true
      return armed.action
    }
    action?()
  }

  /// A log of `category` that writes here, with the debug levels on.
  public func log(_ category: NyxLog.Category) -> NyxLog {
    NyxLog(category, sink: self, debugLevelsEnabled: true)
  }
}
