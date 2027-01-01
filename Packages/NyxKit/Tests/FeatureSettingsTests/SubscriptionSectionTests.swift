import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureSettings

@MainActor
struct SubscriptionSectionTests {
  private let tapped = Recorder<String>()

  private func section(_ status: SubscriptionStatus) -> SubscriptionSection {
    var actions = SettingsActions()
    actions.onRedeemStoreCodeClick = { [tapped] in tapped.append("store") }
    return SubscriptionSection(status: status, redeemTitle: nil, actions: actions)
  }

  @Test("the App Store code row is there for a main device without Lifetime")
  func storeCodeRow() throws {
    let free = SubscriptionStatus(enforced: true, tier: .free)
    try section(free).inspect().find(button: L10n.string(.subscriptionRedeemStoreCode)).tap()
    #expect(tapped.values == ["store"])

    for status in [
      SubscriptionStatus(enforced: true, tier: .free, isLinked: true),
      SubscriptionStatus(enforced: true, tier: .active, plan: .lifetime),
    ] {
      #expect(throws: (any Error).self) {
        try section(status).inspect().find(button: L10n.string(.subscriptionRedeemStoreCode))
      }
    }
  }

  @Test("a plan that renews beside Lifetime says to cancel it in the App Store")
  func stillRenewsLine() throws {
    let text = L10n.string(.subscriptionLifetimeStillRenews)
    let plan = SubscriptionStatus(enforced: true, tier: .active, plan: .yearly, autoRenews: true)
    let beside = SubscriptionStatus(
      enforced: true, tier: .active, plan: .yearly, autoRenews: true, lifetimeBeside: true)

    _ = try section(beside).inspect().find(text: text)
    #expect(throws: (any Error).self) { try section(plan).inspect().find(text: text) }
  }
}
