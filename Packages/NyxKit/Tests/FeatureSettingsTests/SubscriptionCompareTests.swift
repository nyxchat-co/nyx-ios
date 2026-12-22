import NyxDomain
import Testing

@testable import FeatureSettings

struct SubscriptionCompareTests {
  @Test("the table shows for every reason but a plan change, and never on a linked device")
  func shownReasons() {
    let all: [PaywallReason] = [.setup, .arrival, .group, .call, .contact, .settings, .change]
    #expect(
      all.filter { SubscriptionCompare.isShown(reason: $0, isLinked: false) }
        == all.filter { $0 != .change })
    #expect(all.allSatisfy { !SubscriptionCompare.isShown(reason: $0, isLinked: true) })
  }
}
