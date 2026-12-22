import os

/// A value with observers: the port of a Kotlin `MutableStateFlow` that a domain or data class
/// keeps and shows as a `StateFlow`.
///
/// As with a `StateFlow`, setting a value equal to the current one notifies nobody, and an observer
/// that reads slowly sees the latest value rather than every one in between.
///
/// Two locks: `state` for the value and the observers, and `yielding`, held while a value is
/// yielded, so that changes reach every observer in the order they were made. Nothing is yielded
/// under `state`: yielding resumes a waiting reader, which takes that reader's task lock, and a
/// cancel of the reader holds the same task lock while it ends the reader's stream, which takes
/// `state` to remove the observer. Yielding under `state` would deadlock the two.
public final class StateCell<Value: Sendable & Equatable>: Sendable {
  /// What `onEachChange(_:)` registers.
  public typealias ChangeAction = @Sendable (Value) -> Void

  private struct State: Sendable {
    var value: Value
    var nextObserver = 0
    var observers: [Int: AsyncStream<Value>.Continuation] = [:]
    var changeActions: [ChangeAction] = []
  }

  private let state: OSAllocatedUnfairLock<State>
  private let yielding = OSAllocatedUnfairLock()

  public init(_ value: Value) {
    state = OSAllocatedUnfairLock(initialState: State(value: value))
  }

  /// The current value. Setting it notifies each observer once the value changes.
  public var value: Value {
    get { state.withLock { $0.value } }
    set {
      let actions = yielding.withLock {
        let change = state.withLock { state in Self.change(&state, to: newValue) }
        return change.notify(newValue)
      }
      for action in actions { action(newValue) }
    }
  }

  /// Sets the value to `newValue` if it is `expected`, in one step: Kotlin's
  /// `MutableStateFlow.compareAndSet`. Observers are notified as by a set.
  ///
  /// - Returns: true when the value was `expected`, and is now `newValue`.
  public func compareAndSet(expected: Value, newValue: Value) -> Bool {
    let (swapped, actions) = yielding.withLock { () -> (Bool, [ChangeAction]) in
      let change = state.withLock { state -> Change? in
        guard state.value == expected else { return nil }
        return Self.change(&state, to: newValue)
      }
      guard let change else { return (false, []) }
      return (true, change.notify(newValue))
    }
    for action in actions { action(newValue) }
    return swapped
  }

  /// The current value first, then each change, until the reader is cancelled.
  public func observe() -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Value.self, bufferingPolicy: .bufferingNewest(1))
    let id = yielding.withLock {
      let (id, value) = state.withLock { state in
        let id = state.nextObserver
        state.nextObserver += 1
        state.observers[id] = continuation
        return (id, state.value)
      }
      // Under `yielding`, so no change can be yielded ahead of the value it replaces.
      continuation.yield(value)
      return id
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.observers.removeValue(forKey: id) }
    }
    return stream
  }

  /// Calls `action` with each new value on the thread that set it, before the set returns: a
  /// collector on Kotlin's `Dispatchers.Unconfined`, which resumes inside the write. For the tests
  /// that check what else holds at the moment of a change; `action` stays for the cell's life.
  public func onEachChange(_ action: @escaping ChangeAction) {
    state.withLock { $0.changeActions.append(action) }
  }

  /// Who a change is for: the observers to yield it to, and the actions of `onEachChange(_:)`.
  private struct Change {
    var observers: [AsyncStream<Value>.Continuation] = []
    var actions: [ChangeAction] = []

    /// Yields `value` to every observer, under `yielding`, so two changes reach each of them in
    /// the order they were made.
    ///
    /// - Returns: the actions, to call once `yielding` is released.
    func notify(_ value: Value) -> [ChangeAction] {
      for observer in observers { observer.yield(value) }
      return actions
    }
  }

  /// Sets `newValue` in `state`, unless it is the value already.
  ///
  /// - Returns: who to notify of it, outside `state`; nobody when the value did not change.
  private static func change(_ state: inout State, to newValue: Value) -> Change {
    guard state.value != newValue else { return Change() }
    state.value = newValue
    return Change(observers: Array(state.observers.values), actions: state.changeActions)
  }
}
