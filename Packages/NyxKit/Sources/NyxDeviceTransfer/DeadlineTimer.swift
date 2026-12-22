import os

/// A deadline on a clock: runs `onExpire` once `duration` has passed, unless `cancel()` came first.
///
/// Network.framework has no socket timeout (Java's `soTimeout`): a connection that waits for a
/// peer waits for ever. A deadline is therefore a timer that cancels the connection, and its
/// clock is the injected one, so a test moves it.
final class DeadlineTimer: Sendable {
  private struct State {
    var finished = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let task: Task<Void, Never>

  init(
    after duration: Duration, clock: any Clock<Duration>,
    onExpire: @escaping @Sendable () -> Void
  ) {
    let state = state
    task = Task {
      do {
        try await clock.sleep(for: duration)
      } catch {
        return
      }
      let due = state.withLock { state in
        guard !state.finished else { return false }
        state.finished = true
        return true
      }
      if due { onExpire() }
    }
  }

  /// Stops the timer. A timer that already ran its action is not undone.
  func cancel() {
    state.withLock { $0.finished = true }
    task.cancel()
  }
}
