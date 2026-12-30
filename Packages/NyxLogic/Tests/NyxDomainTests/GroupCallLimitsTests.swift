import Testing

@testable import NyxDomain

/// The limits of group calls that depend on each other (`docs/protocols/group-calls.md`).
@Suite("GroupCallLimits")
struct GroupCallLimitsTests {
  @Test(
    "a join has time to ask again after a request with no answer, and a ring waits less than a peek may take"
  )
  func waitsFitInside() {
    let longestWait = GroupCallLimits.joinRetryMs.max() ?? 0
    #expect(GroupCallLimits.joinRequestMs + longestWait < GroupCallLimits.joinWindowMs)
    #expect(GroupCallLimits.ringPeekWaitMs < GroupCallLimits.peekRequestMs)
  }
}
