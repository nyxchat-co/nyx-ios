import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// The pass that sends what came due: nyx-android's `SendDueScheduledMessagesUseCaseTest`. In the
/// order of the times, stamped one after the other, and only in a session that can use its keys.
@Suite(.timeLimit(.minutes(1)))
struct SendDueScheduledMessagesUseCaseTests {
  private let scheduled = FakeScheduledMessageRepository()
  private let usable = FakeSessionUsable()
  private let clock = FixedClock(now: 10_000)
  private let touched = TouchCount()

  private var useCase: SendDueScheduledMessagesUseCase {
    SendDueScheduledMessagesUseCase(
      session: usable,
      scheduled: { [scheduled, touched] in
        touched.increment()
        return scheduled
      }, clock: clock, spread: { _ in })
  }

  private func waiting(_ id: String, at: Int64, conversationId: String = "c") -> Message {
    Message(
      id: id, conversationId: conversationId, senderId: "me", content: id, timestamp: at,
      status: .scheduled, type: .text, scheduledAt: at)
  }

  @Test("sends what came due in the order of the times, each stamped after the one before")
  func sendsInOrder() async throws {
    scheduled.rows = [
      waiting("third", at: 3_000), waiting("first", at: 1_000), waiting("second", at: 2_000),
      waiting("ahead", at: 99_000),
    ]

    let claimed = try await useCase()

    #expect(claimed == 3)
    #expect(scheduled.claims.map(\.messageId) == ["first", "second", "third"])
    // The clock does not move between the claims, yet no two share a time
    #expect(scheduled.claims.map(\.at) == [10_000, 10_001, 10_002])
  }

  @Test("sends what came due as work nobody asked for in its chat, which takes its turn")
  func claimsInTurn() async throws {
    scheduled.rows = [waiting("first", at: 1_000, conversationId: "one")]

    _ = try await useCase()

    #expect(scheduled.claimsInTurn == [true])
  }

  @Test("tells of the chats that came due together before it sends any, each once")
  func spreadsSeveralChats() async throws {
    scheduled.rows = [
      waiting("a", at: 1_000, conversationId: "one"),
      waiting("b", at: 2_000, conversationId: "two"),
      waiting("c", at: 3_000, conversationId: "one"),
    ]
    let told = OSAllocatedUnfairLock(initialState: [(chats: [String], claimed: Int)]())
    let useCase = SendDueScheduledMessagesUseCase(
      session: usable, scheduled: { [scheduled] in scheduled }, clock: clock,
      spread: { [scheduled] chats in
        let claimed = scheduled.claims.count
        told.withLock { $0.append((chats, claimed)) }
      })

    try await useCase()
    // One chat alone has nothing to be kept apart from
    scheduled.rows = [waiting("d", at: 1_000, conversationId: "one")]
    try await useCase()

    #expect(told.withLock { $0.map(\.chats) } == [["one", "two"]])
    #expect(told.withLock { $0.map(\.claimed) } == [0])
  }

  @Test("sends nothing before the time")
  func waitsForTheTime() async throws {
    scheduled.rows = [waiting("ahead", at: 10_001)]

    #expect(try await useCase() == 0)
    #expect(scheduled.claims.isEmpty)
  }

  @Test("touches nothing while the session cannot use its keys, now or at Send now")
  func touchesNothingLocked() async throws {
    scheduled.rows = [waiting("a", at: 1_000)]
    usable.usable = false

    #expect(try await useCase() == nil)
    #expect(try await useCase.sendNow("a") == false)

    #expect(touched.count == 0)
    #expect(scheduled.claims.isEmpty)
  }

  @Test(
    "stops at a lock that comes in the middle of a pass and leaves the rest for the next unlock")
  func stopsAtALock() async throws {
    scheduled.rows = [waiting("a", at: 1_000), waiting("b", at: 2_000)]
    // The gate, then the first row's check, then the second's finds it locked
    usable.usableAfter(checks: 2)

    try await useCase()

    #expect(scheduled.claims.map(\.messageId) == ["a"])
    #expect(scheduled.rows.map(\.id) == ["b"])
  }

  @Test("sends now ahead of the time, once")
  func sendsNow() async throws {
    scheduled.rows = [waiting("a", at: 99_000)]

    #expect(try await useCase.sendNow("a"))
    #expect(try await useCase.sendNow("a") == false)
    #expect(scheduled.claims.count == 1)
  }

  @Test("leaves a row another send claimed first alone")
  func leavesAClaimedRow() async throws {
    scheduled.rows = [waiting("a", at: 1_000), waiting("b", at: 2_000)]
    scheduled.claimFails = ["a"]

    #expect(try await useCase() == 1)
    #expect(scheduled.claims.map(\.messageId) == ["b"])
  }
}

private final class TouchCount: Sendable {
  private let value = OSAllocatedUnfairLock(initialState: 0)
  var count: Int { value.withLock { $0 } }
  func increment() { value.withLock { $0 += 1 } }
}
