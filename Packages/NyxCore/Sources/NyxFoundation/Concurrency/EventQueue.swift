import os

/// Events for one reader at a time, which may go and be followed by another, as a view does that is
/// made again. An `AsyncStream` alone ends for good with the task that first reads it.
///
/// A new reader takes over from the one before it, and first gets the newest `limit` events that
/// came while nobody read.
public final class EventQueue<Value: Sendable>: Sendable {
  private struct State {
    var waiting: [Value] = []
    var reader: AsyncStream<Value>.Continuation?
    /// Counts the readers, so the end of an earlier one leaves its successor alone.
    var readers = 0
  }

  private let limit: Int
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(limit: Int) {
    self.limit = limit
  }

  public func send(_ value: Value) {
    state.withLock { state in
      if let reader = state.reader {
        reader.yield(value)
      } else {
        state.waiting = (state.waiting + [value]).suffix(limit)
      }
    }
  }

  /// The events from now on, and those that waited.
  public func read() -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Value.self, bufferingPolicy: .bufferingNewest(limit))
    let (number, previous) = state.withLock { state in
      for value in state.waiting { continuation.yield(value) }
      state.waiting = []
      state.readers += 1
      defer { state.reader = continuation }
      return (state.readers, state.reader)
    }
    previous?.finish()
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { if $0.readers == number { $0.reader = nil } }
    }
    return stream
  }
}
