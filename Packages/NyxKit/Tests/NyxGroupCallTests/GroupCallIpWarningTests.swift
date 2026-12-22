import Testing

@testable import NyxGroupCall

/// A group call's SFU connection leaves Tor, so the IP warning is checked at the start or join and
/// again at the connect.
struct GroupCallIpWarningTests {
  struct Case: Sendable, CustomTestStringConvertible {
    let leavesTor: Bool
    let warned: Bool
    let allowed: Bool
    var testDescription: String { "leavesTor \(leavesTor), warned \(warned)" }
  }

  @Test(
    "the route may leave Tor only when it does not, or the warning was accepted",
    arguments: [
      Case(leavesTor: false, warned: false, allowed: true),
      Case(leavesTor: false, warned: true, allowed: true),
      Case(leavesTor: true, warned: true, allowed: true),
      Case(leavesTor: true, warned: false, allowed: false),
    ])
  func mayLeaveTor(_ item: Case) {
    #expect(
      GroupCallManager.mayLeaveTor(leavesTor: item.leavesTor, warned: item.warned) == item.allowed)
  }
}
