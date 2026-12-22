import NyxTestSupport
import Testing
import os

@testable import NyxWhistle

@Suite(.timeLimit(.minutes(1)))
struct PlacesTests {
  @Test("should run no more than its places at once, the rest waiting in the order they came")
  func fairQueue() async throws {
    let places = Places(1)
    let gate = TestGate()
    let order = OSAllocatedUnfairLock(initialState: [Int]())
    let holding = OSAllocatedUnfairLock(initialState: false)
    let holder = Task {
      try await places.withPlace {
        holding.withLock { $0 = true }
        try await gate.wait()
      }
    }
    #expect(await waitUntil { holding.withLock { $0 } })
    var waiters: [Task<Void, any Error>] = []
    for index in 0..<3 {
      waiters.append(Task { try await places.withPlace { order.withLock { $0.append(index) } } })
      // Queued before the next one starts, so the order of arrival is the order of the loop
      #expect(await waitUntil { places.waiting == index + 1 })
    }
    #expect(order.withLock { $0 }.isEmpty)

    gate.open()

    try await holder.value
    for waiter in waiters { try await waiter.value }
    #expect(order.withLock { $0 } == [0, 1, 2])
  }

  @Test("should leave the queue at once, without a place, when the waiting task is cancelled")
  func cancelledWhileWaiting() async throws {
    let places = Places(1)
    let gate = TestGate()
    let ran = OSAllocatedUnfairLock(initialState: false)
    let holder = Task { try await places.withPlace { try await gate.wait() } }
    try await Task.sleep(for: .milliseconds(20))
    let waiting = Task { try await places.withPlace { ran.withLock { $0 = true } } }
    try await Task.sleep(for: .milliseconds(20))

    waiting.cancel()

    await #expect(throws: CancellationError.self) { try await waiting.value }
    gate.open()
    try await holder.value
    #expect(!ran.withLock { $0 })
    // The place came back: the next call takes it at once
    try await places.withPlace { ran.withLock { $0 = true } }
    #expect(ran.withLock { $0 })
  }

  @Test("should give the place back when its body throws")
  func givenBackOnThrow() async throws {
    struct Failure: Error {}
    let places = Places(1)

    await #expect(throws: Failure.self) { try await places.withPlace { throw Failure() } }

    try await places.withPlace {}
  }
}
