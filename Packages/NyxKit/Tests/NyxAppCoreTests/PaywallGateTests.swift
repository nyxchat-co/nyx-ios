import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore

@MainActor
struct PaywallGateTests {
  private static func service(_ tier: SubscriptionTier, enforced: Bool = true)
    -> FakeSubscriptionService
  {
    FakeSubscriptionService(
      status: SubscriptionStatus(
        enforced: enforced, tier: tier, plan: tier == .active ? .yearly : nil))
  }

  private func outcome(_ service: FakeSubscriptionService) async -> String {
    var result = ""
    await PaywallGate(subscription: service).pass(
      proceed: { result = "proceed" }, paywall: { result = "paywall" })
    return result
  }

  @Test(
    "a free person and one whose subscription ended meet the paywall at the gate",
    arguments: [SubscriptionTier.free, .ended])
  func opensPaywall(tier: SubscriptionTier) async {
    #expect(await outcome(Self.service(tier)) == "paywall")
  }

  @Test(
    "a subscriber and a mediator that does not enforce pass the gate",
    arguments: [(SubscriptionTier.active, true), (.free, false)])
  func passes(tier: SubscriptionTier, enforced: Bool) async {
    #expect(await outcome(Self.service(tier, enforced: enforced)) == "proceed")
  }

  @Test(
    "the offer opens at Home for an enforced person with plans who never saw them",
    arguments: [
      (true, SubscriptionTier.free, true, true),
      (true, .active, true, false),
      (false, .free, true, false),
      (true, .free, false, false),
    ])
  func offerOpens(enforced: Bool, tier: SubscriptionTier, plans: Bool, opens: Bool) async {
    let service = Self.service(tier, enforced: enforced)
    if plans {
      service.update {
        $0.offers = [
          SubscriptionOffer(id: "y", plan: .yearly, displayPrice: "€24.99", trialEligible: true)
        ]
      }
    }
    let offer = SetupOffer(preferences: InMemoryAutoDownloadPreferences(), subscription: service)

    #expect(await offer.shouldOpen() == opens)
  }

  @Test(
    "setup ends on the subscription step only for a person it has an offer for",
    arguments: [(SubscriptionTier.free, true), (.active, false)])
  func setupStep(tier: SubscriptionTier, opens: Bool) async {
    let offer = SetupOffer(
      preferences: InMemoryAutoDownloadPreferences(), subscription: Self.service(tier))

    #expect(await offer.isSetupStep() == opens)
  }

  @Test("an offer that was drawn once is not made again")
  func offerSeen() async {
    let service = Self.service(.free)
    service.update {
      $0.offers = [
        SubscriptionOffer(id: "y", plan: .yearly, displayPrice: "€24.99", trialEligible: true)
      ]
    }
    let offer = SetupOffer(preferences: InMemoryAutoDownloadPreferences(), subscription: service)

    offer.markSeen()

    #expect(await !offer.shouldOpen())
  }

  @Test("a person who met the store without plans gets the banner, not the offer at Home")
  func storeMissed() async {
    let service = Self.service(.free)
    service.update {
      $0.offers = [
        SubscriptionOffer(id: "y", plan: .yearly, displayPrice: "€24.99", trialEligible: true)
      ]
    }
    let offer = SetupOffer(preferences: InMemoryAutoDownloadPreferences(), subscription: service)

    offer.markMissed()

    #expect(await !offer.shouldOpen())
  }
}
