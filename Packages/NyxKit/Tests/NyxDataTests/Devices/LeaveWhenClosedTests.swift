import Foundation
import NyxDomain
import Testing
import os

@testable import NyxData

/// What a linked device does with the closing a refused AUTH is answered with. nyx-android's
/// `LeaveWhenClosedTest`.
@Suite(.timeLimit(.minutes(1)))
struct LeaveWhenClosedTests {
  @Test(
    "only the closing of the DID that was refused erases",
    arguments: [
      (FakeCloser.closing("did:peer:mine"), 1),
      (FakeCloser.closing("did:peer:other"), 0),
      (Data("no closing".utf8), 0),
    ])
  func ownClosing(closing: Data, erases: Int) async {
    let erased = OSAllocatedUnfairLock(initialState: 0)
    let refusal = LeaveWhenClosed(closer: FakeCloser()) { erased.withLock { $0 += 1 } }

    await refusal.take(did: "did:peer:mine", closing: closing)

    #expect(erased.withLock { $0 } == erases)
  }

  @Test("the next refusal erases again, after a wipe that failed and after one that was made")
  func tryAgain() async {
    struct Failed: Error {}
    let asked = OSAllocatedUnfairLock(initialState: 0)
    let refusal = LeaveWhenClosed(closer: FakeCloser()) {
      let first = asked.withLock { count in
        count += 1
        return count == 1
      }
      if first { throw Failed() }
    }
    let closing = FakeCloser.closing("did:peer:mine")

    for _ in 0..<3 { await refusal.take(did: "did:peer:mine", closing: closing) }

    #expect(asked.withLock { $0 } == 3)
  }
}
