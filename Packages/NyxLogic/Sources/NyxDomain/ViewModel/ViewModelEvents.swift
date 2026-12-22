import os

/// The one-shot events a view model sends its screen, such as "the flow is done, leave": the port
/// of the `MutableSharedFlow(replay = 0, extraBufferCapacity = 1, onBufferOverflow = DROP_OLDEST)`
/// an Android view model shows as a `SharedFlow`.
///
/// Each read of `stream` subscribes anew, and the subscriber gets every event sent while it is
/// subscribed. An event sent with no subscriber is dropped, as a shared flow with no collector
/// drops an emission, and a subscriber that has not taken one event when the next arrives keeps
/// only the newer. A subscription ends when its reader stops iterating.
public final class ViewModelEvents<Event: Sendable>: Sendable {
  private struct State {
    var nextID = 0
    var subscribers: [Int: AsyncStream<Event>.Continuation] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  deinit {
    for continuation in state.withLock({ $0.subscribers.values }) { continuation.finish() }
  }

  /// A new subscription to the events.
  public var stream: AsyncStream<Event> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Event.self, bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state in
      defer { state.nextID += 1 }
      state.subscribers[state.nextID] = continuation
      return state.nextID
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
    }
    return stream
  }

  /// How many subscriptions are open.
  public var subscriberCount: Int { state.withLock { $0.subscribers.count } }

  /// Sends `event` to every subscriber: Kotlin's `tryEmit`, which never waits.
  public func send(_ event: Event) {
    for continuation in state.withLock({ Array($0.subscribers.values) }) {
      continuation.yield(event)
    }
  }
}
