import os

/// A fair, non-reentrant mutual exclusion lock for async code: the counterpart of the Kotlin
/// coroutines `Mutex` that nyx-android holds across suspension points.
///
/// An actor alone does not give that: actors are reentrant, so another call can run on the actor
/// at every `await` inside a critical section. Hold an `AsyncLock` around such a section instead.
///
/// ```swift
/// actor Dispatcher {
///   private let dispatchLock = AsyncLock()
///
///   func dispatch(_ frame: Frame) async throws {
///     try await dispatchLock.withLock {
///       // Awaits in here run one dispatch at a time, on this actor.
///     }
///   }
/// }
/// ```
///
/// - Fair: waiters get the lock first come, first served. `unlock()` hands it straight to the
///   longest waiter, so a newcomer cannot overtake the queue. `lock()` and `withLock` run on the
///   caller's actor until they wait, so calls an actor makes in turn queue in that order.
/// - Cancellation: a task cancelled while it waits leaves the queue at once and throws
///   `CancellationError`, without the lock. A task handed the lock as it was cancelled gives it
///   back to the next waiter and throws too, as a Kotlin `Mutex` does. A cancelled task that finds
///   the lock free takes it without waiting, as Kotlin's does.
/// - Not reentrant: a task that holds the lock and asks for it again waits for itself until it
///   is cancelled, as with a Kotlin `Mutex` locked without an owner. Code under the lock must not
///   take it again, directly or through a callee.
/// - `unlock()` of a lock that is not locked is a programming error and stops the process.
public final class AsyncLock: Sendable {
  private struct Waiter: Sendable {
    let id: UInt64
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State: Sendable {
    var isLocked = false
    var lastWaiterID: UInt64 = 0
    /// The tasks waiting for the lock, longest first.
    var waiters: [Waiter] = []
  }

  /// What `lock()` found when it came to queue its waiter.
  private enum Enqueued: Sendable {
    /// The lock had been released meanwhile, and is now the caller's.
    case acquired
    /// The task had been cancelled.
    case cancelled
    /// The waiter is in the queue.
    case queued
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Takes the lock, waiting while another task holds it.
  ///
  /// - Throws: `CancellationError` when the task is cancelled while it waits; the lock is then
  ///   not held.
  public func lock(isolation: isolated (any Actor)? = #isolation) async throws {
    let id: UInt64? = state.withLock { state in
      if !state.isLocked {
        state.isLocked = true
        return nil
      }
      state.lastWaiterID += 1
      return state.lastWaiterID
    }
    guard let id else { return }

    // The operation names `isolation`, so it runs on the caller's actor and the waiter is queued
    // before the actor can start another call.
    try await withTaskCancellationHandler(
      operation: {
        try await withCheckedThrowingContinuation(isolation: isolation) { continuation in
          enqueue(id, continuation)
        }
      },
      onCancel: { cancelWaiter(id) },
      isolation: isolation
    )

    // Handed the lock while the task was being cancelled: pass it on rather than run a section
    // the caller no longer wants.
    if Task.isCancelled {
      unlock()
      throw CancellationError()
    }
  }

  /// Queues the waiter `id`, or resumes it at once when the lock has been released meanwhile or
  /// the task has been cancelled before the waiter could be queued.
  private func enqueue(_ id: UInt64, _ continuation: CheckedContinuation<Void, any Error>) {
    let outcome: Enqueued = state.withLock { state in
      if !state.isLocked {
        state.isLocked = true
        return .acquired
      }
      // Cancelled before the waiter was queued, so the cancellation handler found nothing.
      if Task.isCancelled { return .cancelled }
      state.waiters.append(Waiter(id: id, continuation: continuation))
      return .queued
    }
    switch outcome {
    case .acquired: continuation.resume()
    case .cancelled: continuation.resume(throwing: CancellationError())
    case .queued: break
    }
  }

  /// Takes the waiter `id` out of the queue, if it is still there, and resumes it with
  /// `CancellationError`.
  private func cancelWaiter(_ id: UInt64) {
    let waiter: Waiter? = state.withLock { state in
      guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
      return state.waiters.remove(at: index)
    }
    waiter?.continuation.resume(throwing: CancellationError())
  }

  /// Takes the lock if no task holds it, without waiting.
  ///
  /// - Returns: Whether the lock is now held by the caller.
  public func tryLock() -> Bool {
    state.withLock { state in
      guard !state.isLocked else { return false }
      state.isLocked = true
      return true
    }
  }

  /// Releases the lock, handing it to the longest waiter if there is one.
  public func unlock() {
    let next: Waiter? = state.withLock { state in
      precondition(state.isLocked, "AsyncLock.unlock() of a lock that is not locked")
      guard !state.waiters.isEmpty else {
        state.isLocked = false
        return nil
      }
      return state.waiters.removeFirst()
    }
    next?.continuation.resume()
  }

  /// Runs `body` on the caller's actor while holding the lock, and releases it however `body`
  /// ends.
  ///
  /// - Throws: `CancellationError` when the task is cancelled while it waits for the lock, in
  ///   which case `body` does not run; otherwise whatever `body` throws.
  public func withLock<T>(
    isolation: isolated (any Actor)? = #isolation,
    _ body: () async throws -> T
  ) async throws -> T {
    try await lock(isolation: isolation)
    defer { unlock() }
    return try await body()
  }

  /// Whether a task holds the lock.
  var isLocked: Bool { state.withLock { $0.isLocked } }

  /// The number of tasks waiting for the lock.
  var waiterCount: Int { state.withLock { $0.waiters.count } }
}
