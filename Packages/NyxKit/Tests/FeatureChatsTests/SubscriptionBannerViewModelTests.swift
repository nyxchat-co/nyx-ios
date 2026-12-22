import NyxDomain
import Testing

@testable import FeatureChats

@Suite(.timeLimit(.minutes(1)))
struct SubscriptionBannerViewModelTests {
  static let cases: [(enforced: Bool, tier: SubscriptionTier, shown: Bool)] = [
    (true, .ended, true), (false, .ended, false), (true, .free, false), (true, .active, false),
  ]

  @Test("the banner shows only while enforced and ended", arguments: cases)
  @MainActor
  func shownOnlyWhenEnforcedAndEnded(
    _ scenario: (enforced: Bool, tier: SubscriptionTier, shown: Bool)
  ) async {
    let status = SubscriptionStatus(enforced: scenario.enforced, tier: scenario.tier)
    let model = SubscriptionBannerViewModel(status: { status })

    await model.refresh()

    #expect(model.isShown == scenario.shown)
  }

  @Test("a closed banner stays away")
  @MainActor
  func dismissed() async {
    let model = SubscriptionBannerViewModel(
      status: { SubscriptionStatus(enforced: true, tier: .ended) })
    await model.refresh()

    model.onDismissed()
    await model.refresh()

    #expect(!model.isShown)
  }
}
