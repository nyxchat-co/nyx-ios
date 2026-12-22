import Foundation
import Testing
import os

@testable import NyxAppCore

/// The follower of what decides the main socket: the session's opening dials or skips it, and every
/// later change of the demand asks the socket to follow.
@Suite(.timeLimit(.minutes(1)))
struct MainSocketDemandTests {
  private let asked = OSAllocatedUnfairLock(initialState: 0)

  private func demand(
    signal: [[Int]], modes: [Bool]
  ) -> MainSocketDemand {
    let asked = asked
    return MainSocketDemand(
      signal: {
        AsyncThrowingStream { continuation in
          for value in signal { continuation.yield(value) }
          continuation.finish()
        }
      },
      modes: {
        AsyncStream { continuation in
          for value in modes { continuation.yield(value) }
          continuation.finish()
        }
      },
      changed: { asked.withLock { $0 += 1 } })
  }

  @Test("a change of the counts asks once, and the starting value and a repeat ask nothing")
  func countsAsk() async {
    await demand(signal: [[2, 1], [2, 1], [1, 1], [1, 0]], modes: []).run()

    #expect(asked.withLock { $0 } == 2)
  }

  @Test("a change of the mode asks, and the mode it starts in does not")
  func modeAsks() async {
    await demand(signal: [], modes: [true, false, true]).run()

    #expect(asked.withLock { $0 } == 2)
  }
}
