import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore

struct SessionSubscriptionTests {
  @Test("the App Store's code sheet is asked for only while the app is unlocked")
  func codeSheetUnlockedOnly() async {
    let service = FakeSubscriptionService(
      status: SubscriptionStatus(enforced: true, tier: .free))

    await SessionSubscription(service: { service }, isLocked: { true }).redeemStoreCode()
    #expect(service.calls.isEmpty)

    await SessionSubscription(service: { service }, isLocked: { false }).redeemStoreCode()
    #expect(service.calls == ["redeemStoreCode"])
  }
}
