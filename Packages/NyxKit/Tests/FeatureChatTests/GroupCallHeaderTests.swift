import Foundation
import NyxCallProtocol
import NyxDomain
import Testing

@testable import FeatureChat

/// A group whose call is on offers one Join of that call in place of the starts.
struct GroupCallHeaderTests {
  static let live = GroupCall(
    callId: "c", groupId: "g", starterDid: "did:peer:2.s",
    secret: GroupCallSecret(bytes: Data(repeating: 1, count: 32))!, video: false, startedAt: 0,
    endedAt: nil, own: false)

  @Test(
    "the header joins the call the strip shows, and offers the starts only when none is on",
    arguments: [
      (true, false, nil, GroupCallHeader.call),
      (false, false, nil, .hidden),
      (true, true, nil, .hidden),
      (true, false, live, .join(callId: "c")),
      (false, false, live, .join(callId: "c")),
      (true, true, live, .hidden),
    ] as [(Bool, Bool, GroupCall?, GroupCallHeader)])
  func header(offered: Bool, blocked: Bool, joinable: GroupCall?, expected: GroupCallHeader) {
    #expect(GroupCallHeader.of(offered: offered, blocked: blocked, joinable: joinable) == expected)
  }
}
