import Foundation
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `IncomingSyncHandler`: which peer messages it shows to the stale-list check, and when.
@Suite(.timeLimit(.minutes(1)))
struct IncomingSyncHandlerTests {
  private final class Checks: SyncFramesRepository {
    let seen = OSAllocatedUnfairLock(initialState: [Bool]())
    func applySync(messageJson: String) async throws {}
    func checkStaleList(messageJson: String, newCall: Bool) async throws {
      seen.withLock { $0.append(newCall) }
    }
  }

  @Test("a call start is checked once it is applied, with whether its call is new")
  func callStartWaits() async throws {
    let checks = Checks()
    let handler = IncomingSyncHandler(repository: checks)
    let start = #"{"type":"\#(DIDCommType.gcallStart.rawValue)"}"#

    try await handler.handleMessage(start)
    #expect(checks.seen.withLock { $0 } == [])
    try await handler.callStart(start, newCall: true)
    try await handler.handleMessage(#"{"type":"\#(DIDCommType.basicMessage.rawValue)"}"#)

    #expect(checks.seen.withLock { $0 } == [true, false])
  }
}
