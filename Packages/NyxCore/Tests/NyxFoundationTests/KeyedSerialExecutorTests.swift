import Testing
import os

@testable import NyxFoundation

/// `KeyedSerialExecutor`: serial and in order per key, side by side across keys, and only the
/// keys in hand kept.
@Suite(.timeLimit(.minutes(1)))
struct KeyedSerialExecutorTests {
  @Test("runs the operations of one key one at a time, in the order they came")
  func runsOneKeyInOrder() async throws {
    let executor = KeyedSerialExecutor<String>()
    let gate = AsyncLock()
    let order = OSAllocatedUnfairLock(initialState: [Int]())
    try await gate.lock()

    // The first operation of the key waits on the gate, so the rest queue behind it
    let first = Task { try await executor.run("chat-a") { try await gate.withLock {} } }
    await waitUntil { gate.waiterCount == 1 }
    var later: [Task<Void, any Error>] = []
    for index in 0..<10 {
      let task = Task { try await executor.run("chat-a") { order.withLock { $0.append(index) } } }
      later.append(task)
      await waitUntil { executor.waiterCount(for: "chat-a") == index + 1 }
    }
    gate.unlock()
    try await first.value
    for task in later { try await task.value }

    #expect(order.withLock { $0 } == Array(0..<10))
  }

  @Test("queues the operations an actor starts in turn in that order")
  @MainActor
  func queuesCallsOfAnActorInOrder() async throws {
    let executor = KeyedSerialExecutor<String>()
    let gate = AsyncLock()
    var order: [Int] = []
    try await gate.lock()
    let first = Task { @MainActor in
      try await executor.run("chat-a") { try await gate.withLock {} }
    }
    await waitUntil { gate.waiterCount == 1 }

    var later: [Task<Void, any Error>] = []
    for index in 0..<20 {
      later.append(Task { @MainActor in try await executor.run("chat-a") { order.append(index) } })
    }
    await waitUntil { executor.waiterCount(for: "chat-a") == 20 }
    gate.unlock()
    try await first.value
    for task in later { try await task.value }

    #expect(order == Array(0..<20))
  }

  @Test("runs operations of different keys side by side")
  func runsKeysSideBySide() async throws {
    let executor = KeyedSerialExecutor<String>()
    let gate = AsyncLock()
    try await gate.lock()

    // An operation of one key that does not finish until the gate opens
    let blocked = Task { try await executor.run("chat-a") { try await gate.withLock {} } }
    await waitUntil { gate.waiterCount == 1 }

    // Does not hold up an operation of another key
    let other = try await executor.run("chat-b") { "ran" }

    #expect(other == "ran")
    gate.unlock()
    try await blocked.value
  }

  @Test("keeps a key only while an operation of it runs or waits")
  func dropsIdleKeys() async throws {
    let executor = KeyedSerialExecutor<Int>()
    let gate = AsyncLock()
    try await gate.lock()

    let running = Task { try await executor.run(1) { try await gate.withLock {} } }
    await waitUntil { gate.waiterCount == 1 }
    let waiting = Task { try await executor.run(1) {} }
    await waitUntil { executor.waiterCount(for: 1) == 1 }
    try await executor.run(2) {}

    #expect(executor.activeKeyCount == 1)
    gate.unlock()
    try await running.value
    try await waiting.value
    #expect(executor.activeKeyCount == 0)
  }

  @Test("throws for an operation cancelled while it waits, never runs it, and runs the next one")
  func cancelledOperationDoesNotRun() async throws {
    let executor = KeyedSerialExecutor<String>()
    let gate = AsyncLock()
    let ran = OSAllocatedUnfairLock(initialState: [String]())
    try await gate.lock()

    let first = Task { try await executor.run("chat-a") { try await gate.withLock {} } }
    await waitUntil { gate.waiterCount == 1 }
    let cancelled = Task {
      try await executor.run("chat-a") { ran.withLock { $0.append("cancelled") } }
    }
    await waitUntil { executor.waiterCount(for: "chat-a") == 1 }
    let next = Task { try await executor.run("chat-a") { ran.withLock { $0.append("next") } } }
    await waitUntil { executor.waiterCount(for: "chat-a") == 2 }

    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }

    gate.unlock()
    try await first.value
    try await next.value
    #expect(ran.withLock { $0 } == ["next"])
    #expect(executor.activeKeyCount == 0)
  }

  @Test("passes on what the operation throws, and frees the key for the next one")
  func passesOnErrors() async throws {
    let executor = KeyedSerialExecutor<String>()

    await #expect(throws: IllegalStateException.self) {
      try await executor.run("chat-a") { throw IllegalStateException("bad") }
    }

    #expect(try await executor.run("chat-a") { 1 } == 1)
    #expect(executor.activeKeyCount == 0)
  }

  @Test("runs an operation on the caller's actor")
  @MainActor
  func runsOnCallersActor() async throws {
    let executor = KeyedSerialExecutor<String>()

    try await executor.run("chat-a") {
      await Task.yield()
      MainActor.assertIsolated()
    }
  }
}
