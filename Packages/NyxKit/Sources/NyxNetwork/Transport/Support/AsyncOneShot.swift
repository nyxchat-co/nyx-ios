import Foundation
import os

/// A value that is set once and awaited by any number of tasks: the part of Kotlin's
/// `CompletableDeferred` the control plane uses, for the answer of a control request and the ACK
/// of the AUTH.
///
/// `complete(_:)` sets it the first time and is ignored after that. `value()` returns it, waiting
/// until it is set; a task cancelled while it waits stops waiting and throws `CancellationError`,
/// and the value stays unset for the others, as cancelling `await()` leaves a `CompletableDeferred`
/// as it was.
public final class AsyncOneShot<Value: Sendable>: Sendable {
  private struct State: Sendable {
    var value: Value?
    var waiters: [UInt64: CheckedContinuation<Value?, Never>] = [:]
    var cancelled: Set<UInt64> = []
    var nextWaiter: UInt64 = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Sets the value and wakes every waiter, unless it was set already.
  ///
  /// - Returns: true when this call set it, as `CompletableDeferred.complete` returns.
  @discardableResult
  public func complete(_ value: Value) -> Bool {
    let waiters: [CheckedContinuation<Value?, Never>]? = state.withLock { state in
      guard state.value == nil else { return nil }
      state.value = value
      defer { state.waiters = [:] }
      return Array(state.waiters.values)
    }
    guard let waiters else { return false }
    for waiter in waiters { waiter.resume(returning: value) }
    return true
  }

  /// True once the value is set.
  public var isCompleted: Bool { state.withLock { $0.value != nil } }

  /// The value when it is set, nil before: `CompletableDeferred.getCompleted` without the throw.
  public var completedValue: Value? { state.withLock { $0.value } }

  /// The value, once it is set.
  ///
  /// - Throws: `CancellationError` when the calling task is cancelled before it is set.
  public func value() async throws -> Value {
    let id = state.withLock { state in
      defer { state.nextWaiter &+= 1 }
      return state.nextWaiter
    }
    let value: Value? = await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
        let resumeNow: Value?? = state.withLock { state in
          if let value = state.value { return .some(value) }
          if state.cancelled.remove(id) != nil { return .some(nil) }
          state.waiters[id] = continuation
          return .none
        }
        if let resumeNow { continuation.resume(returning: resumeNow) }
      }
    } onCancel: {
      let waiter: CheckedContinuation<Value?, Never>? = state.withLock { state in
        if let waiter = state.waiters.removeValue(forKey: id) { return waiter }
        if state.value == nil { state.cancelled.insert(id) }
        return nil
      }
      waiter?.resume(returning: nil)
    }
    guard let value else { throw CancellationError() }
    return value
  }
}

/// The result of `operation`, or nil when `duration` on `clock` passes first: Kotlin's
/// `withTimeoutOrNull`.
///
/// When the time is up, `operation` is cancelled and waited for, so it should stop at once when
/// cancelled, as `AsyncOneShot.value()` does.
///
/// - Throws: what `operation` throws, and `CancellationError` when the calling task is cancelled.
public func withTimeoutOrNil<T: Sendable>(
  _ duration: Duration,
  clock: any Clock<Duration>,
  operation: @escaping @Sendable () async throws -> T
) async throws -> T? {
  try await withThrowingTaskGroup(of: TimedResult<T>.self) { group in
    group.addTask { .value(try await operation()) }
    group.addTask {
      try await clock.sleep(for: duration)
      return .timedOut
    }
    defer { group.cancelAll() }
    guard let first = try await group.next() else { return nil }
    switch first {
    case .value(let value): return value
    case .timedOut:
      try Task.checkCancellation()
      return nil
    }
  }
}

/// What finished first in `withTimeoutOrNil`.
private enum TimedResult<T: Sendable>: Sendable {
  case value(T)
  case timedOut
}
