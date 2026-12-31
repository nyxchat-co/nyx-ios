import Foundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

@Suite(.timeLimit(.minutes(1)))
struct ChatTurnsTests {
  let clock = TestClock()

  private func turns() -> ChatTurns {
    ChatTurns(clock: clock, randomUnit: { 0.5 })
  }

  /// A turn that records its name and answers `outcome`.
  @discardableResult
  private func take(
    _ turns: ChatTurns, _ ran: OSAllocatedUnfairLock<[String]>, _ name: String,
    _ outcome: ChatTurns.Outcome
  ) -> Task<Void, Never> {
    turns.take {
      ran.withLock { $0.append(name) }
      return outcome
    }
  }

  @Test("should draw every return between bounds that double up to five and ten minutes")
  func returnsAreDrawn() {
    let low = ChatTurns(clock: clock, randomUnit: { 0 })
    let high = ChatTurns(clock: clock, randomUnit: { 1 })

    #expect(low.comeBack(after: 1) == .seconds(30))
    #expect(high.comeBack(after: 1) == .seconds(120))
    #expect(low.comeBack(after: 2) == .seconds(60))
    #expect(high.comeBack(after: 3) == .seconds(480))
    #expect(low.comeBack(after: 20) == .seconds(300))
    #expect(high.comeBack(after: 20) == .seconds(600))
  }

  @Test("should rest the whole line after a turn that did not get through, longer each time")
  func restsAfterFailure() async throws {
    // Given - a turn that got nowhere, and two behind it
    let turns = turns()
    let ran = OSAllocatedUnfairLock(initialState: [String]())
    take(turns, ran, "a", .stalled)
    take(turns, ran, "b", .stalled)
    take(turns, ran, "c", .moved)
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(30))
    #expect(await waitUntil { ran.withLock { $0 } == ["a"] })

    // When - a gap passes, but not the rest of 75 s
    #expect(await clock.waitForSleepers(2))
    clock.advance(by: .seconds(74))
    try await Task.sleep(for: .milliseconds(60))

    // Then
    #expect(ran.withLock { $0 } == ["a"])
    clock.advance(by: .seconds(1))
    #expect(await waitUntil { ran.withLock { $0 } == ["a", "b"] })

    // And the second in a row rests 150 s
    #expect(await clock.waitForSleepers(2))
    clock.advance(by: .seconds(149))
    try await Task.sleep(for: .milliseconds(60))
    #expect(ran.withLock { $0 } == ["a", "b"])
    clock.advance(by: .seconds(1))
    #expect(await waitUntil { ran.withLock { $0 } == ["a", "b", "c"] })

    // And one that moved ends it: the next waits a gap alone
    take(turns, ran, "d", .moved)
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(30))
    #expect(await waitUntil { ran.withLock { $0 }.count == 4 })
  }

  @Test("should keep a gap owed while a turn waits, and one a turn given up did not wait out")
  func gapStaysOwed() async throws {
    // Given - a turn sleeping its first gap
    let turns = turns()
    let ran = OSAllocatedUnfairLock(initialState: [String]())
    let first = take(turns, ran, "a", .moved)
    #expect(await clock.waitForSleepers(1))

    // When - it is given up, as when the app leaves
    first.cancel()
    await first.value

    // Then - the next still waits a whole gap
    take(turns, ran, "b", .moved)
    #expect(await clock.waitForSleepers(1))
    #expect(ran.withLock { $0 }.isEmpty)

    // When - another is owed while it sleeps
    turns.owe()
    clock.advance(by: .seconds(30))
    #expect(await clock.waitForSleepers(1))

    // Then - it waits that one too
    #expect(ran.withLock { $0 }.isEmpty)
    clock.advance(by: .seconds(30))
    #expect(await waitUntil { ran.withLock { $0 } == ["b"] })
  }
}
