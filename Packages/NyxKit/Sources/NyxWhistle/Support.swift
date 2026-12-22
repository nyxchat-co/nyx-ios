import Foundation
import os

/// A signal that coalesces: any number of `ring()`s before a `wait()` wake it once.
final class Bell: Sendable {
  private struct State {
    var pending = false
    var waiter: CheckedContinuation<Void, Never>?
    var waiterID: UInt64 = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func ring() {
    let waiter: CheckedContinuation<Void, Never>? = state.withLock { state in
      if let waiter = state.waiter {
        state.waiter = nil
        return waiter
      }
      state.pending = true
      return nil
    }
    waiter?.resume()
  }

  /// Returns once the bell has rung since the last `wait()`, or the caller is cancelled.
  func wait() async {
    let id = state.withLock { state in
      state.waiterID &+= 1
      return state.waiterID
    }
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeNow = state.withLock { state in
          if state.pending {
            state.pending = false
            return true
          }
          state.waiter = continuation
          return false
        }
        if resumeNow { continuation.resume() }
      }
    } onCancel: {
      let waiter: CheckedContinuation<Void, Never>? = state.withLock { state in
        guard state.waiterID == id, let waiter = state.waiter else { return nil }
        state.waiter = nil
        return waiter
      }
      waiter?.resume()
    }
  }
}

/// An unbounded queue with one reader: what the pump of a socket's events and the timers of a link
/// feed, and the link's loop reads, so a timer never races a frame for being lost.
final class EventQueue<Item: Sendable>: Sendable {
  private struct State {
    var items: [Item] = []
    var waiter: CheckedContinuation<Item?, Never>?
    var waiterID: UInt64 = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func push(_ item: Item) {
    let waiter: CheckedContinuation<Item?, Never>? = state.withLock { state in
      if let waiter = state.waiter {
        state.waiter = nil
        return waiter
      }
      state.items.append(item)
      return nil
    }
    waiter?.resume(returning: item)
  }

  /// The next item, or nil when the caller is cancelled.
  func next() async -> Item? {
    let id = state.withLock { state in
      state.waiterID &+= 1
      return state.waiterID
    }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Item?, Never>) in
        let ready: Item?? = state.withLock { state in
          if !state.items.isEmpty { return .some(state.items.removeFirst()) }
          state.waiter = continuation
          return nil
        }
        if let ready { continuation.resume(returning: ready) }
      }
    } onCancel: {
      let waiter: CheckedContinuation<Item?, Never>? = state.withLock { state in
        guard state.waiterID == id, let waiter = state.waiter else { return nil }
        state.waiter = nil
        return waiter
      }
      waiter?.resume(returning: nil)
    }
  }
}

/// The latest value of a state, and a stream of it for each reader: the first element is the value
/// at the time of the subscription.
final class StateBroadcast<Value: Sendable & Equatable>: Sendable {
  private struct State {
    var value: Value
    var observers: [Int: AsyncStream<Value>.Continuation] = [:]
    var next = 0
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ initial: Value) {
    state = OSAllocatedUnfairLock(initialState: State(value: initial))
  }

  var value: Value { state.withLock { $0.value } }

  func set(_ value: Value) {
    let observers: [AsyncStream<Value>.Continuation] = state.withLock { state in
      guard state.value != value else { return [] }
      state.value = value
      return Array(state.observers.values)
    }
    for observer in observers { observer.yield(value) }
  }

  func updates() -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Value.self, bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state in
      let id = state.next
      state.next += 1
      state.observers[id] = continuation
      continuation.yield(state.value)
      return id
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.observers.removeValue(forKey: id) }
    }
    return stream
  }
}

/// Each value sent, to every stream made before it: what a reader that was not there misses stays
/// missed.
final class EventBroadcast<Value: Sendable>: Sendable {
  private struct State {
    var observers: [Int: AsyncStream<Value>.Continuation] = [:]
    var next = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func send(_ value: Value) {
    let observers = state.withLock { Array($0.observers.values) }
    for observer in observers { observer.yield(value) }
  }

  func stream() -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
    let id = state.withLock { state in
      defer { state.next += 1 }
      state.observers[state.next] = continuation
      return state.next
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.observers.removeValue(forKey: id) }
    }
    return stream
  }
}
