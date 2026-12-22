import Testing
import os

@testable import NyxFoundation

/// `AsyncLock`: mutual exclusion across awaits, first come first served, cancellation of a
/// waiter, and the reentrancy it does not allow.
@Suite(.timeLimit(.minutes(1)))
struct AsyncLockTests {
  @Test("runs one critical section at a time, across the awaits inside it")
  func excludesAcrossAwaits() async throws {
    let lock = AsyncLock()
    let inside = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))

    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<50 {
        group.addTask {
          try await lock.withLock {
            inside.withLock { state in
              state.now += 1
              state.most = max(state.most, state.now)
            }
            await Task.yield()
            inside.withLock { $0.now -= 1 }
          }
        }
      }
      try await group.waitForAll()
    }

    #expect(inside.withLock { $0.most } == 1)
    #expect(!lock.isLocked)
  }

  @Test("keeps an actor's state consistent where the actor's reentrancy alone would not")
  func protectsActorState() async throws {
    let counter = SlowCounter()

    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<100 {
        group.addTask { try await counter.increment() }
      }
      try await group.waitForAll()
    }

    #expect(await counter.value == 100)
  }

  @Test("hands the lock to waiters in the order they came")
  func isFirstComeFirstServed() async throws {
    let lock = AsyncLock()
    let order = OSAllocatedUnfairLock(initialState: [Int]())
    try await lock.lock()

    var waiters: [Task<Void, any Error>] = []
    for index in 0..<20 {
      waiters.append(
        Task {
          try await lock.withLock { order.withLock { $0.append(index) } }
        }
      )
      // Each waiter is queued before the next one starts
      await waitUntil { lock.waiterCount == index + 1 }
    }
    lock.unlock()
    for waiter in waiters { try await waiter.value }

    #expect(order.withLock { $0 } == Array(0..<20))
  }

  @Test("queues the calls an actor makes in turn in that order, since it waits on the actor")
  @MainActor
  func queuesCallsOfAnActorInOrder() async throws {
    let lock = AsyncLock()
    var order: [Int] = []
    try await lock.lock()

    // Each task runs on the main actor up to the point where it waits for the lock, so the
    // waiters queue in the order the tasks start, which is the order they were made in
    var waiters: [Task<Void, any Error>] = []
    for index in 0..<20 {
      waiters.append(Task { @MainActor in try await lock.withLock { order.append(index) } })
    }
    await waitUntil { lock.waiterCount == 20 }
    lock.unlock()
    for waiter in waiters { try await waiter.value }

    #expect(order == Array(0..<20))
  }

  @Test("lets a newcomer in only behind the queue, never ahead of it")
  func doesNotLetNewcomersBarge() async throws {
    let lock = AsyncLock()
    try await lock.lock()
    // The waiter holds its section open until the newcomer has tried, so the check below cannot
    // race the waiter finishing and releasing the lock.
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let waiter = Task {
      try await lock.withLock {
        for await _ in gate { break }
      }
    }
    await waitUntil { lock.waiterCount == 1 }

    // When the holder releases, the waiter owns the lock at once
    lock.unlock()

    #expect(!lock.tryLock())
    open.yield()
    open.finish()
    try await waiter.value
    #expect(lock.tryLock())
    lock.unlock()
  }

  @Test("releases a cancelled waiter at once, without the lock and without running its section")
  func cancelledWaiterLeavesQueue() async throws {
    let lock = AsyncLock()
    let ran = OSAllocatedUnfairLock(initialState: [String]())
    try await lock.lock()

    let cancelled = Task { try await lock.withLock { ran.withLock { $0.append("cancelled") } } }
    await waitUntil { lock.waiterCount == 1 }
    let next = Task { try await lock.withLock { ran.withLock { $0.append("next") } } }
    await waitUntil { lock.waiterCount == 2 }

    // When the first waiter is cancelled while the lock is still held
    cancelled.cancel()

    // Then it leaves the queue and throws while the holder still holds the lock
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(lock.waiterCount == 1)
    #expect(lock.isLocked)

    // And the next waiter gets the lock once the holder releases it
    lock.unlock()
    try await next.value
    #expect(ran.withLock { $0 } == ["next"])
    #expect(!lock.isLocked)
  }

  @Test("throws at once for a task already cancelled when the lock is held")
  func cancelledTaskDoesNotQueue() async throws {
    let lock = AsyncLock()
    try await lock.lock()

    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      try await lock.lock()
    }

    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(lock.waiterCount == 0)
    lock.unlock()
    #expect(!lock.isLocked)
  }

  @Test("lets a cancelled task take a free lock without waiting, as a Kotlin Mutex does")
  func cancelledTaskTakesFreeLock() async throws {
    let lock = AsyncLock()

    let ran = try await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await lock.withLock { true }
    }.value

    #expect(ran)
    #expect(!lock.isLocked)
  }

  @Test("passes the lock on when a waiter is cancelled as the lock is handed to it")
  @MainActor
  func cancelledAsHandedPassesLockOn() async throws {
    let lock = AsyncLock()
    var ran = false
    try await lock.lock()
    let waiter = Task { @MainActor in try await lock.withLock { ran = true } }
    await waitUntil { lock.waiterCount == 1 }

    // When the lock is handed to the waiter and the waiter is cancelled before it resumes, which
    // it cannot do while this test holds the main actor
    lock.unlock()
    waiter.cancel()

    // Then the waiter throws without running its section, and the lock is free again
    await #expect(throws: CancellationError.self) { try await waiter.value }
    #expect(!ran)
    #expect(!lock.isLocked)
  }

  @Test("is not reentrant: a holder that asks for the lock again waits for itself until cancelled")
  func isNotReentrant() async throws {
    let lock = AsyncLock()
    let reached = OSAllocatedUnfairLock(initialState: false)

    let holder = Task {
      try await lock.withLock {
        try await lock.withLock { reached.withLock { $0 = true } }
      }
    }
    await waitUntil { lock.waiterCount == 1 }

    // The nested request is queued behind its own holder; only cancelling the task ends it
    #expect(lock.isLocked)
    holder.cancel()

    await #expect(throws: CancellationError.self) { try await holder.value }
    #expect(!reached.withLock { $0 })
    #expect(!lock.isLocked)
  }

  @Test("releases the lock when the section throws")
  func releasesOnThrow() async {
    let lock = AsyncLock()

    await #expect(throws: IllegalStateException.self) {
      try await lock.withLock { throw IllegalStateException("bad") }
    }

    #expect(!lock.isLocked)
  }

  @Test("takes a free lock with tryLock, and refuses a held one")
  func tryLock() {
    let lock = AsyncLock()

    #expect(lock.tryLock())
    #expect(!lock.tryLock())
    lock.unlock()
    #expect(lock.tryLock())
    lock.unlock()
    #expect(!lock.isLocked)
  }

  #if os(macOS)
    @Test("stops the process on unlock of a lock that is not locked")
    func unlockOfUnlockedLockTraps() async {
      await #expect(processExitsWith: .failure) {
        AsyncLock().unlock()
      }
    }
  #endif
}

/// A counter whose increment awaits between its read and its write, so two calls on the actor
/// interleave unless something holds them apart.
private actor SlowCounter {
  private let lock = AsyncLock()
  private(set) var value = 0

  func increment() async throws {
    try await lock.withLock {
      let read = value
      await Task.yield()
      value = read + 1
    }
  }
}

/// Waits on the caller's actor, yielding, until `condition` holds.
func waitUntil(isolation: isolated (any Actor)? = #isolation, _ condition: () -> Bool) async {
  while !condition() { await Task.yield() }
}
