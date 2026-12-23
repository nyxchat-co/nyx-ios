import NyxDomain
import Testing

@testable import FeatureChats

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PlansBackBannerViewModelTests {
  private static let yearly = SubscriptionOffer(
    id: "y", plan: .yearly, displayPrice: "€24.99", trialEligible: true)

  private final class Flag {
    var missed: Bool
    init(_ missed: Bool) { self.missed = missed }
  }

  private func model(
    _ flag: Flag, status: SubscriptionStatus, offers: [SubscriptionOffer] = [Self.yearly]
  ) -> PlansBackBannerViewModel {
    PlansBackBannerViewModel(
      isMissed: { flag.missed }, clearMissed: { flag.missed = false },
      status: { status }, offers: { offers })
  }

  @Test(
    "the banner shows once the store has plans, only for a free main device that missed it",
    arguments: [
      (true, SubscriptionStatus(enforced: true, tier: .free), true, true),
      (false, SubscriptionStatus(enforced: true, tier: .free), true, false),
      (true, SubscriptionStatus(enforced: true, tier: .free), false, false),
      (true, SubscriptionStatus(enforced: true, tier: .free, isLinked: true), true, false),
      (true, SubscriptionStatus(enforced: true, tier: .active, plan: .yearly), true, false),
    ])
  func shows(missed: Bool, status: SubscriptionStatus, plans: Bool, shown: Bool) async {
    let model = model(Flag(missed), status: status, offers: plans ? [Self.yearly] : [])

    await model.refresh()

    #expect(model.isShown == shown)
  }

  @Test("a tap or the close ends the banner for good", arguments: [false, true])
  func endsForGood(tapped: Bool) async {
    let flag = Flag(true)
    let model = model(flag, status: SubscriptionStatus(enforced: true, tier: .free))
    await model.refresh()

    if tapped { model.onOpened() } else { model.onDismissed() }
    await model.refresh()

    #expect(!model.isShown)
    #expect(!flag.missed)
  }

  @Test("holding a plan ends the banner for good")
  func heldPlanEnds() async {
    let flag = Flag(true)
    let model = model(
      flag, status: SubscriptionStatus(enforced: true, tier: .active, plan: .yearly))

    await model.refresh()

    #expect(!flag.missed)
  }
}
