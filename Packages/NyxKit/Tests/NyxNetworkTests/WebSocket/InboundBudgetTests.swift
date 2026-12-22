import Foundation
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// `InboundBudget`, its charges, the transport's `ReadGate` and the `ReadPauser`: the bounds of
/// the inbound pipeline of IB10.
@Suite(.timeLimit(.minutes(1)))
struct InboundBudgetTests {
  private final class Changes: Sendable {
    private let seen = OSAllocatedUnfairLock(initialState: [Bool]())
    var values: [Bool] { seen.withLock { $0 } }
    func record(_ full: Bool) { seen.withLock { $0.append(full) } }
  }

  @Test("the limits are Android's: 1024 frames, 8 Mi characters, 5 MiB for one frame")
  func limits() {
    #expect(AppConstants.WebSocket.maxInboundQueuedFrames == 1_024)
    #expect(AppConstants.WebSocket.maxInboundQueuedChars == 8 * 1_024 * 1_024)
    #expect(AppConstants.WebSocket.maxInboundFrameBytes == 5 * 1_024 * 1_024)
  }

  @Test("the budget is full at the frame limit, and has room again once a frame is released")
  func fullAtFrameLimit() {
    let changes = Changes()
    let budget = InboundBudget(maxFrames: 2, maxChars: 1_000, onFullChanged: changes.record)

    let first = budget.charge(chars: 1)
    #expect(!budget.isFull)
    let second = budget.charge(chars: 1)
    #expect(budget.isFull)
    first.release()
    #expect(!budget.isFull)
    second.release()

    #expect(changes.values == [true, false])
    #expect(budget.held == (0, 0))
  }

  @Test("the budget is full at the character limit, whatever the frame count")
  func fullAtCharacterLimit() {
    let changes = Changes()
    let budget = InboundBudget(maxFrames: 100, maxChars: 10, onFullChanged: changes.record)

    let small = budget.charge(chars: 4)
    let big = budget.charge(chars: 6)

    #expect(budget.isFull)
    #expect(budget.held == (2, 10))
    big.release()
    #expect(!budget.isFull)
    small.release()
    #expect(changes.values == [true, false])
  }

  @Test("a frame over the limit by itself fills the budget until it is released")
  func oneFrameOverTheLimit() {
    let budget = InboundBudget(maxFrames: 100, maxChars: 10)

    let charge = budget.charge(chars: 50)

    #expect(budget.isFull)
    charge.release()
    #expect(!budget.isFull)
    #expect(budget.held == (0, 0))
  }

  @Test("a charge is released once: again, or after a transfer, it gives nothing back")
  func releaseOnce() {
    let budget = InboundBudget(maxFrames: 10, maxChars: 100)
    let charge = budget.charge(chars: 5)
    let other = budget.charge(chars: 7)

    charge.release()
    charge.release()
    #expect(budget.held == (1, 7))

    let moved = other.transfer()
    other.release()
    #expect(budget.held == (1, 7))
    moved.release()
    moved.release()
    #expect(budget.held == (0, 0))
  }

  @Test("a gate that is open lets a read go at once, and one that is paused holds it")
  func gateHoldsAndReleases() async throws {
    let gate = ReadGate()
    await gate.waitUntilOpen()

    gate.setPaused(true)
    let released = OSAllocatedUnfairLock(initialState: false)
    let waiter = Task {
      await gate.waitUntilOpen()
      released.withLock { $0 = true }
    }
    try await Task.sleep(for: .milliseconds(50))
    #expect(!released.withLock { $0 })

    gate.setPaused(false)
    await waiter.value
    #expect(released.withLock { $0 })
  }

  @Test("cancelling a task that waits at a paused gate lets it go")
  func gateCancel() async {
    let gate = ReadGate()
    gate.setPaused(true)

    let waiter = Task { await gate.waitUntilOpen() }
    try? await Task.sleep(for: .milliseconds(20))
    waiter.cancel()

    await waiter.value
    #expect(gate.isPaused)
  }

  @Test("a socket attached while the budget is full starts paused, and follows it after that")
  func pauserFollowsTheBudget() {
    let pauser = ReadPauser()
    let first = FakeWebSocketTransport()
    let second = FakeWebSocketTransport()

    pauser.attach(first)
    pauser.setPaused(true)
    pauser.attach(second)
    pauser.setPaused(false)

    #expect(first.readPauses == [true])
    #expect(second.readPauses == [true, false])
  }
}
