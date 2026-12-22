import NyxTestSupport
import Testing

@testable import NyxNetwork

/// `AckTracker`: the waiters of outbound messages, each completed only by an ACK that names its
/// message id. The port of nyx-android's `AckTrackerTest`.
@Suite(.timeLimit(.minutes(1)))
struct AckTrackerTests {
  private let tracker = AckTracker()

  @Test("should complete the waiter when the ACK names its message id")
  func ackNamesTheID() async throws {
    // Given - a message is registered before it is sent
    let waiter = tracker.register("msg-1")
    let awaiting = Task { try await waiter.value() }

    // When - the mediator ACKs that id
    let matched = tracker.onAckReceived(["msg-1"])

    // Then
    #expect(matched == 1, "Exactly one waiter should have matched")
    #expect(try await awaiting.value == .acked, "Waiter should be completed")
    #expect(tracker.pendingCount == 0, "No waiters should remain registered")
  }

  @Test("should leave the waiter pending when the ACK names a different message id")
  func ackNamesAnotherID() {
    // Given
    let waiter = tracker.register("msg-1")

    // When - an ACK arrives for somebody else's message
    let matched = tracker.onAckReceived(["msg-2", "msg-3"])

    // Then - the old code would have treated this as "my ACK"; the tracker must not
    #expect(matched == 0, "No waiter should have matched")
    #expect(!waiter.isCompleted, "Waiter must still be pending")
    #expect(tracker.pendingCount == 1)
  }

  @Test("should complete only the matching waiter when several sends are in flight")
  func severalInFlight() {
    // Given - three concurrent sends
    let first = tracker.register("msg-1")
    let second = tracker.register("msg-2")
    let third = tracker.register("msg-3")

    // When - the mediator ACKs two of them in one frame
    let matched = tracker.onAckReceived(["msg-1", "msg-3"])

    // Then
    #expect(matched == 2)
    #expect(first.isCompleted)
    #expect(!second.isCompleted)
    #expect(third.isCompleted)
    #expect(tracker.pendingCount == 1, "Only the unmatched waiter remains")
  }

  @Test("should time out when no ACK ever arrives")
  func timesOut() async throws {
    // Given
    let waiter = tracker.register("msg-1")
    let clock = TestClock()

    // When - the caller waits with a timeout and nothing acknowledges the send
    let result = Task {
      try await withTimeoutOrNil(.seconds(10), clock: clock) {
        _ = try await waiter.value()
        return true
      }
    }
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(10))

    // Then
    #expect(try await result.value == nil, "Waiting should time out rather than hang")
  }

  @Test("should fail outstanding waiters when the socket drops")
  func failAll() async throws {
    // Given
    let waiter = tracker.register("msg-1")

    // When
    tracker.failAll(reason: "WebSocket disconnected")

    // Then - the failure is a value, not a cancellation, so the caller can map it to an error
    // instead of having to re-throw it
    #expect(try await waiter.value() == .failed(reason: "WebSocket disconnected"))
    #expect(tracker.pendingCount == 0)
  }

  @Test("should drop a waiter on unregister without completing it")
  func unregister() {
    // Given
    let waiter = tracker.register("msg-1")

    // When - the caller gave up (the timeout path cleans up on its way out)
    tracker.unregister("msg-1")

    // Then
    #expect(!waiter.isCompleted)
    #expect(tracker.pendingCount == 0)
    #expect(tracker.onAckReceived(["msg-1"]) == 0, "A late ACK must find nothing to complete")
  }

  @Test("should return the same waiter when the same id is registered twice")
  func registeredTwice() {
    // Given / When
    let first = tracker.register("msg-1")
    let second = tracker.register("msg-1")

    // Then
    #expect(first === second, "Re-registering must not orphan the first waiter")
    #expect(tracker.pendingCount == 1)
  }

  @Test("should ignore an ACK that names no ids")
  func ackNamesNoIDs() {
    // Given
    _ = tracker.register("msg-1")

    // When
    let matched = tracker.onAckReceived([])

    // Then
    #expect(matched == 0)
    #expect(tracker.pendingCount == 1)
  }
}
