import os

/// A fair counting semaphore for async code: the places the onion relay gives one whistle account
/// for its transfers (Kotlin's `Semaphore(2)`). A task cancelled while it waits leaves the queue
/// at once and throws `CancellationError`, without a place.
final class Places: Sendable {
  private struct Waiter: Sendable {
    let id: UInt64
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State: Sendable {
    var free: Int
    var lastWaiterID: UInt64 = 0
    var waiters: [Waiter] = []
  }

  /// What `take()` found when it came to queue its waiter.
  private enum Taken: Sendable {
    case took
    case cancelled
    case queued
  }

  private let state: OSAllocatedUnfairLock<State>

  /// How many callers wait for a place, for a test to know that its caller has queued.
  var waiting: Int { state.withLock { $0.waiters.count } }

  init(_ count: Int) {
    state = OSAllocatedUnfairLock(initialState: State(free: count))
  }

  /// Runs `body` while holding a place, and gives it back however `body` ends.
  ///
  /// - Throws: `CancellationError` when cancelled while waiting, and then `body` does not run;
  ///   otherwise what `body` throws.
  func withPlace<T>(_ body: () async throws -> T) async throws -> T {
    try await take()
    defer { give() }
    return try await body()
  }

  private func take() async throws {
    let id: UInt64? = state.withLock { state in
      if state.free > 0 {
        state.free -= 1
        return nil
      }
      state.lastWaiterID += 1
      return state.lastWaiterID
    }
    guard let id else { return }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let outcome: Taken = state.withLock { state in
          // A place freed, or the task cancelled, before the waiter could be queued
          if state.free > 0 {
            state.free -= 1
            return .took
          }
          if Task.isCancelled { return .cancelled }
          state.waiters.append(Waiter(id: id, continuation: continuation))
          return .queued
        }
        switch outcome {
        case .took: continuation.resume()
        case .cancelled: continuation.resume(throwing: CancellationError())
        case .queued: break
        }
      }
    } onCancel: {
      let waiter: Waiter? = state.withLock { state in
        guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
        return state.waiters.remove(at: index)
      }
      waiter?.continuation.resume(throwing: CancellationError())
    }
    // Handed a place as the task was cancelled: pass it on rather than run a call nobody wants
    if Task.isCancelled {
      give()
      throw CancellationError()
    }
  }

  private func give() {
    let next: Waiter? = state.withLock { state in
      if state.waiters.isEmpty {
        state.free += 1
        return nil
      }
      return state.waiters.removeFirst()
    }
    next?.continuation.resume()
  }
}
