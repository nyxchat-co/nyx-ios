import os

/// A value the repository emits, as a test pushes it: Android's `MutableStateFlow`, which the chat
/// and the attachment viewer tests hand their view models. A stream starts with the current value
/// and is then told every different one, and it stays open, so a view model following it never
/// runs out of jobs; a test that holds one waits for its view model's other jobs and for the state
/// a new value makes.
public final class SupportFeed<Value: Sendable & Equatable>: Sendable {
  private struct State: Sendable {
    var value: Value
    var nextObserver = 0
    var observers: [Int: AsyncThrowingStream<Value, any Error>.Continuation] = [:]
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(_ value: Value) {
    state = OSAllocatedUnfairLock(initialState: State(value: value))
  }

  /// The current value; setting a different one tells every open stream.
  public var value: Value {
    get { state.withLock { $0.value } }
    set {
      state.withLock { state in
        guard state.value != newValue else { return }
        state.value = newValue
        for observer in state.observers.values { observer.yield(newValue) }
      }
    }
  }

  /// The current value first, then each change, until the reader is cancelled.
  public func stream() -> AsyncThrowingStream<Value, any Error> {
    let (stream, continuation) = AsyncThrowingStream.makeStream(
      of: Value.self, bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state in
      defer { state.nextObserver += 1 }
      state.observers[state.nextObserver] = continuation
      continuation.yield(state.value)
      return state.nextObserver
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.observers.removeValue(forKey: id) }
    }
    return stream
  }
}
