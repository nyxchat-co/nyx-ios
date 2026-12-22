import Foundation
import os

/// A value with every change to it broadcast: the part of Kotlin's `MutableStateFlow` the network
/// layer uses.
///
/// Setting an equal value changes nothing and yields nothing, as a `StateFlow` conflates equal
/// values. Each stream starts with the current value and then yields every change, until its
/// consumer stops iterating; a slow consumer gets every change in order.
final class StateBroadcast<Value: Sendable & Equatable>: Sendable {
  private struct State: Sendable {
    var value: Value
    var observers: [UInt64: AsyncStream<Value>.Continuation] = [:]
    var nextObserver: UInt64 = 0
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ initial: Value) {
    state = OSAllocatedUnfairLock(initialState: State(value: initial))
  }

  /// The current value.
  var value: Value { state.withLock { $0.value } }

  /// Sets the value and yields it to every stream, unless it equals the current one.
  ///
  /// The yield happens under the lock, so two changes reach every stream in the order they were
  /// made.
  ///
  /// - Returns: true when the value changed.
  @discardableResult
  func set(_ value: Value) -> Bool {
    state.withLock { state in
      guard state.value != value else { return false }
      state.value = value
      for observer in state.observers.values { observer.yield(value) }
      return true
    }
  }

  /// Sets the value to `transform` of the current one, as `MutableStateFlow.update` does.
  func update(_ transform: @Sendable (Value) -> Value) {
    state.withLock { state in
      let value = transform(state.value)
      guard state.value != value else { return }
      state.value = value
      for observer in state.observers.values { observer.yield(value) }
    }
  }

  /// The current value and every change to it.
  func stream() -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
    let id: UInt64 = state.withLock { state in
      defer { state.nextObserver &+= 1 }
      return state.nextObserver
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { state in _ = state.observers.removeValue(forKey: id) }
    }
    state.withLock { state in
      state.observers[id] = continuation
      continuation.yield(state.value)
    }
    return stream
  }
}
