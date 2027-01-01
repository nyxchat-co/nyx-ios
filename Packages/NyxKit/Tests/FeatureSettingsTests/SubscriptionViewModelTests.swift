import Foundation
import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureSettings

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SubscriptionViewModelTests {
  private nonisolated static let monthly = SubscriptionOffer(
    id: "m", plan: .monthly, displayPrice: "€2.99", trialEligible: true)
  private nonisolated static let yearly = SubscriptionOffer(
    id: "y", plan: .yearly, displayPrice: "€24.99", trialEligible: true)
  private nonisolated static let free = SubscriptionStatus(
    enforced: true, tier: .free, canBuy: true)
  private nonisolated static let active = SubscriptionStatus(
    enforced: true, tier: .active, plan: .yearly, autoRenews: true, tokensLeft: 40, canBuy: true)

  private nonisolated static let used = Date(timeIntervalSince1970: 1_798_761_600)

  @Test(
    "a store plan with the month used up keeps the paywall open and is sold nothing",
    arguments: [PaywallReason.call, .contact, .settings])
  func usedUpStorePlan(reason: PaywallReason) async {
    let status = SubscriptionStatus(
      enforced: true, tier: .active, plan: .yearly, autoRenews: true, canBuy: true,
      monthUsedUpUntil: Self.used)
    let service = FakeSubscriptionService(status: status, offers: [Self.yearly, Self.monthly])
    let viewModel = SubscriptionViewModel(service: service, reason: reason)

    viewModel.onAppear()
    await settle(viewModel)

    #expect(!viewModel.state.isDone)
    #expect(viewModel.state.offers.isEmpty)
    #expect(viewModel.state.notice == nil)
  }

  @Test(
    "a restore keeps the used up line up until the issuer answers",
    arguments: [
      (false, false, false), (true, false, true), (false, true, true),
    ])
  func restoreKeepsUsedUp(hasBatch: Bool, answered: Bool, closes: Bool) async {
    let shown = SubscriptionStatus(
      enforced: true, tier: .active, plan: .yearly, autoRenews: true, canBuy: true,
      monthUsedUpUntil: Self.used, isMonthRemembered: true)
    let service = FakeSubscriptionService(status: shown, offers: [Self.yearly])
    // The restore forgets the month; then a batch comes, or the answer for a plan that ends
    service.update {
      $0.restoredStatus = SubscriptionStatus(
        enforced: true, tier: .active, plan: .yearly, autoRenews: true, canBuy: true,
        hasBatch: hasBatch, isMonthRemembered: answered)
    }
    let viewModel = SubscriptionViewModel(service: service, reason: .call)
    viewModel.onAppear()
    await settle(viewModel)

    viewModel.onRestore()
    await settle(viewModel)

    #expect(viewModel.state.isDone == closes)
    if !closes {
      #expect(viewModel.state.status?.monthUsedUpUntil == Self.used)
      #expect(viewModel.state.offers.isEmpty)
    }
  }

  @Test("a code holder who buys a plan in a used up month gets out")
  func codeHolderBuys() async {
    let shown = SubscriptionStatus(
      enforced: true, tier: .free, plan: .activation, canBuy: true, canSubscribe: true,
      monthUsedUpUntil: Self.used, isMonthRemembered: true)
    let service = FakeSubscriptionService(status: shown, offers: [Self.yearly])
    // The plan was bought outside this screen's own button, and the month is forgotten
    service.update {
      $0.restoredStatus = SubscriptionStatus(
        enforced: true, tier: .active, plan: .yearly, autoRenews: true, canBuy: true)
    }
    let viewModel = SubscriptionViewModel(service: service, reason: .call)
    viewModel.onAppear()
    await settle(viewModel)

    viewModel.onRestore()
    await settle(viewModel)

    #expect(viewModel.state.isDone)
  }

  @Test("a code holder with the month used up may still buy")
  func usedUpCodeHolder() async {
    let status = SubscriptionStatus(
      enforced: true, tier: .free, plan: .activation, canBuy: true, canSubscribe: true,
      monthUsedUpUntil: Self.used)
    let service = FakeSubscriptionService(status: status, offers: [Self.yearly])
    let viewModel = SubscriptionViewModel(service: service, reason: .call)

    viewModel.onAppear()
    await settle(viewModel)

    #expect(!viewModel.state.isDone)
    #expect(viewModel.state.offers == [Self.yearly])
  }

  private nonisolated static let usedUpPlan = SubscriptionStatus(
    enforced: true, tier: .active, plan: .yearly, autoRenews: true, canBuy: true,
    monthUsedUpUntil: used, isMonthRemembered: true)
  /// The same plan once a restore forgot the month, with no batch and no answer yet.
  private nonisolated static let forgotten = SubscriptionStatus(
    enforced: true, tier: .active, plan: .yearly, autoRenews: true, canBuy: true)

  @Test("a screen shown again does not call the store out of reach beside the used up line")
  func keptLineOnReturn() async {
    let service = FakeSubscriptionService(status: Self.usedUpPlan)
    let viewModel = SubscriptionViewModel(service: service, reason: .call)
    viewModel.onAppear()
    await settle(viewModel)
    service.update { $0.status = Self.forgotten }

    viewModel.onDisappear()
    viewModel.onAppear()
    await settle(viewModel)
    viewModel.onLeave()

    #expect(viewModel.state.notice == nil)
    #expect(viewModel.state.status?.monthUsedUpUntil == Self.used)
  }

  @Test("asking for the plans again stops saying out of reach once the used up line is kept")
  func keptLineOnRetry() async {
    let service = FakeSubscriptionService(status: Self.free)
    // Long enough for the line to be read and then forgotten before the store is asked again
    let viewModel = SubscriptionViewModel(
      service: service, reason: .call, offersRetry: .milliseconds(300))
    viewModel.onAppear()
    await settle(viewModel)
    #expect(viewModel.state.notice == .unavailable)
    let follow = Task { await viewModel.followSubscription() }
    service.update { $0.status = Self.usedUpPlan }
    service.change.yield()
    while viewModel.state.status?.monthUsedUpUntil == nil { await Task.yield() }

    service.update { $0.status = Self.forgotten }
    let asked = service.offersAsked
    while service.offersAsked == asked { await Task.yield() }
    for _ in 0..<100 { await Task.yield() }
    viewModel.onLeave()
    follow.cancel()

    #expect(viewModel.state.notice == nil)
  }

  private func makeViewModel() -> (SubscriptionViewModel, FakeSubscriptionService) {
    let service = FakeSubscriptionService(status: Self.free, offers: [Self.yearly, Self.monthly])
    return (SubscriptionViewModel(service: service), service)
  }

  private func settle(_ viewModel: SubscriptionViewModel) async {
    while viewModel.runningJobCount > 0 { await Task.yield() }
  }

  @Test("opening prepares the keys, reads the plans and starts on the yearly one")
  func appears() async {
    let (viewModel, service) = makeViewModel()

    viewModel.onAppear()
    await settle(viewModel)

    #expect(service.calls == ["prepare"])
    #expect(viewModel.state.offers.count == 2)
    #expect(viewModel.state.selectedOfferId == "y")
    #expect(viewModel.state.isLoaded)
  }

  @Test("changing the plan lists only the others, and closes when nothing renews")
  func changesPlan() async {
    let service = FakeSubscriptionService(status: Self.active, offers: [Self.yearly, Self.monthly])
    let changing = SubscriptionViewModel(service: service, reason: .change)
    changing.onAppear()
    await settle(changing)

    #expect(changing.state.offers == [Self.monthly])
    #expect(changing.state.selectedOfferId == "m")
    #expect(!changing.state.isDone)

    let cancelled = SubscriptionStatus(
      enforced: true, tier: .active, plan: .yearly, autoRenews: false, canBuy: true)
    let ended = SubscriptionViewModel(
      service: FakeSubscriptionService(status: cancelled, offers: [Self.monthly]), reason: .change)
    ended.onAppear()
    await settle(ended)

    #expect(ended.state.isDone)
  }

  @Test("a purchase closes the screen")
  func purchased() async {
    let (viewModel, service) = makeViewModel()
    viewModel.onAppear()
    await settle(viewModel)
    viewModel.onOfferSelected("m")

    viewModel.onBuy()
    await settle(viewModel)

    #expect(service.calls.contains("purchase:m"))
    #expect(viewModel.state.isDone)
    #expect(!viewModel.state.isWorking)
  }

  @Test(
    "a purchase that waits or fails says so and stays",
    arguments: [
      (SubscriptionPurchaseResult.pending, SubscriptionNotice.pending as SubscriptionNotice?),
      (.failed, .failed),
      (.cancelled, nil),
    ])
  func notPurchased(result: SubscriptionPurchaseResult, notice: SubscriptionNotice?) async {
    let (viewModel, service) = makeViewModel()
    service.update { $0.purchaseResult = result }
    viewModel.onAppear()
    await settle(viewModel)

    viewModel.onBuy()
    await settle(viewModel)

    #expect((viewModel.state.answer ?? viewModel.state.notice) == notice)
    #expect(!viewModel.state.isDone)
  }

  @Test("a restore that finds nothing says so, one that finds a plan closes the screen")
  func restore() async {
    let (viewModel, service) = makeViewModel()
    service.update { $0.restoreResult = .nothing }
    viewModel.onAppear()
    await settle(viewModel)

    viewModel.onRestore()
    await settle(viewModel)
    #expect(viewModel.state.answer == .nothingToRestore)
    #expect(viewModel.state.notice == nil)
    #expect(!viewModel.state.isDone)

    service.update { $0.restoreResult = .unreachable }
    viewModel.onRestore()
    await settle(viewModel)
    #expect(viewModel.state.answer == .unavailable)
    viewModel.onAnswerDismissed()
    service.update { $0.restoreResult = .restored }

    service.update { $0.restoredStatus = Self.active }
    viewModel.onRestore()
    await settle(viewModel)
    #expect(viewModel.state.answer == nil)
    #expect(viewModel.state.isDone)
  }

  @Test("Lifetime redeemed from the paywall closes it")
  func redeemedStoreCode() async {
    let (viewModel, service) = makeViewModel()
    viewModel.onAppear()
    await settle(viewModel)
    service.update {
      $0.storeCodeStatus = SubscriptionStatus(enforced: true, tier: .active, plan: .lifetime)
    }

    viewModel.onRedeemStoreCode()
    await settle(viewModel)

    #expect(service.calls.contains("redeemStoreCode"))
    #expect(viewModel.state.isDone)
  }

  @Test("an approval that arrives while the paywall waits for it closes the paywall")
  func approved() async {
    let (viewModel, service) = makeViewModel()
    viewModel.onAppear()
    await settle(viewModel)
    service.update { $0.status = Self.active }

    service.change.yield()
    service.change.finish()
    await viewModel.followSubscription()

    #expect(viewModel.state.isDone)
  }

  @Test("drawing the plans marks the offer seen, a linked device draws none")
  func offersShown() async {
    var shown = 0
    let service = FakeSubscriptionService(status: Self.free, offers: [Self.yearly])
    let marking = SubscriptionViewModel(service: service, offerSeen: { shown += 1 })
    marking.onAppear()
    await settle(marking)
    #expect(shown == 1)

    shown = 0
    service.update { $0.status = SubscriptionStatus(enforced: true, tier: .free, isLinked: true) }
    let linked = SubscriptionViewModel(service: service, offerSeen: { shown += 1 })
    linked.onAppear()
    await settle(linked)
    #expect(shown == 0)
  }

  @Test("the setup step leaves unmarked for a person who holds a plan")
  func setupLeavesWhenHeld() async {
    let service = FakeSubscriptionService(status: Self.active, offers: [Self.yearly])
    var shown = 0
    let viewModel = SubscriptionViewModel(
      service: service, reason: .setup, offerSeen: { shown += 1 })

    viewModel.onAppear()
    await settle(viewModel)

    #expect(viewModel.state.isDone)
    #expect(shown == 0)
  }

  @Test("the setup step stays while the store is out of reach and draws the plans once it answers")
  func setupWaitsForTheStore() async {
    let service = FakeSubscriptionService(status: Self.free)
    var shown = 0
    let viewModel = SubscriptionViewModel(
      service: service, reason: .setup, offersRetry: .milliseconds(1), offerSeen: { shown += 1 })

    viewModel.onAppear()
    while viewModel.state.notice != .unavailable { await Task.yield() }
    #expect(!viewModel.state.isDone)
    #expect(viewModel.showsStoreUnavailable)
    #expect(shown == 0)

    service.update { $0.offers = [Self.yearly] }
    while shown == 0 { await Task.yield() }
    viewModel.onLeave()

    #expect(!viewModel.state.isDone)
    #expect(viewModel.state.notice == nil)
    #expect(!viewModel.showsStoreUnavailable)
    #expect(shown == 1)
  }

  @Test("Settings says the store is out of reach in a card, with no modal, until the plans come")
  func settingsShowsStoreCard() async {
    let service = FakeSubscriptionService(status: Self.free)
    var missed = 0
    let viewModel = SubscriptionViewModel(
      service: service, offersRetry: .milliseconds(1), storeMissed: { missed += 1 })
    viewModel.onAppear()
    while viewModel.state.notice != .unavailable { await Task.yield() }
    #expect(viewModel.showsStoreUnavailableCard)
    #expect(!viewModel.showsStoreUnavailable)
    #expect(missed == 1)

    service.update { $0.offers = [Self.yearly] }
    while viewModel.state.offers.isEmpty { await Task.yield() }
    viewModel.onLeave()

    #expect(!viewModel.showsStoreUnavailableCard)
  }

  @Test(
    "leaving the screen, or Continue, stops asking the store again", arguments: [false, true])
  func retryStopsOnLeaving(continues: Bool) async throws {
    let service = FakeSubscriptionService(status: Self.free)
    let viewModel = SubscriptionViewModel(
      service: service, reason: .setup, offersRetry: .milliseconds(1))
    viewModel.onAppear()
    while service.offersAsked < 3 { await Task.yield() }

    if continues { viewModel.onContinueFree() } else { viewModel.onDisappear() }
    try await Task.sleep(for: .milliseconds(20))
    let asked = service.offersAsked
    try await Task.sleep(for: .milliseconds(50))

    #expect(service.offersAsked == asked)
  }

  @Test("Continue with the store out of reach leaves the plans to the banner")
  func continueFreeWithoutStore() async {
    var seen = 0
    var missed = 0
    let viewModel = SubscriptionViewModel(
      service: FakeSubscriptionService(status: Self.free), reason: .setup,
      offerSeen: { seen += 1 }, storeMissed: { missed += 1 })
    viewModel.onAppear()
    await settle(viewModel)

    viewModel.onContinueFree()

    #expect(viewModel.state.notice == .unavailable)
    #expect(seen == 0)
    #expect(missed == 1)
  }

  @Test("Continue free answers the offer while the plans still load")
  func continueFreeWhileLoading() async {
    var seen = 0
    let service = FakeSubscriptionService(status: Self.free, offers: [Self.yearly])
    let viewModel = SubscriptionViewModel(
      service: service, reason: .setup, offerSeen: { seen += 1 })

    viewModel.onAppear()
    viewModel.onContinueFree()
    await settle(viewModel)

    #expect(seen == 1)
    #expect(!viewModel.state.isDone)
  }

  @Test("a tap on buy with no keys in time says so and buys nothing")
  func buyWithoutKeys() async {
    let service = FakeSubscriptionService(
      status: SubscriptionStatus(enforced: true, tier: .free, canBuy: false),
      offers: [Self.yearly])
    let viewModel = SubscriptionViewModel(service: service, keysWait: .milliseconds(5))
    viewModel.onAppear()
    while !viewModel.state.isLoaded { await Task.yield() }

    viewModel.onBuy()
    while viewModel.state.answer == nil { await Task.yield() }
    viewModel.onLeave()

    #expect(viewModel.state.answer == .failed)
    #expect(!service.calls.contains { $0.hasPrefix("purchase") })
  }

  @Test("the keys are asked for again until they are held")
  func keysRetry() async {
    let service = FakeSubscriptionService(
      status: SubscriptionStatus(enforced: true, tier: .free, canBuy: false),
      offers: [Self.yearly])
    let viewModel = SubscriptionViewModel(service: service, keysRetry: .milliseconds(5))
    viewModel.onAppear()
    while service.calls.filter({ $0 == "prepare" }).count < 3 { await Task.yield() }

    service.update { $0.status = Self.free }
    await settle(viewModel)

    #expect(viewModel.state.holdsKeys)
  }

  @Test("a purchase that waits for approval disables buying")
  func pendingDisablesBuy() async {
    let (viewModel, service) = makeViewModel()
    service.update { $0.purchaseResult = .pending }
    viewModel.onAppear()
    await settle(viewModel)

    viewModel.onBuy()
    await settle(viewModel)

    #expect(viewModel.state.isPending)
  }

  @Test("a store that tells no plans is said to be out of reach")
  func noOffers() async {
    let service = FakeSubscriptionService(status: Self.free)
    let viewModel = SubscriptionViewModel(service: service)

    viewModel.onAppear()
    await settle(viewModel)

    #expect(viewModel.state.notice == .unavailable)
  }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RedeemCodeViewModelTests {
  @Test(
    "the App Store build asks with a family code, the other with any",
    arguments: [
      (false, RedeemResult.accepted, "redeem:family: Ab-1 "),
      (true, .refused, "redeem:code: Ab-1 "),
    ])
  func redeem(takesActivation: Bool, result: RedeemResult, call: String) async {
    let service = FakeSubscriptionService(status: SubscriptionStatus(enforced: true, tier: .free))
    service.update { $0.redeemResult = result }
    let viewModel = RedeemCodeViewModel(service: service, takesActivation: takesActivation)
    viewModel.draft = " Ab-1 "

    var told: RedeemResult?
    viewModel.onRedeem { told = $0 }
    while viewModel.runningJobCount > 0 { await Task.yield() }

    #expect(told == result)
    #expect(service.calls == [call])
  }
}

struct SubscriptionCopyTests {
  @Test(
    "the plans have the names Android gives them",
    arguments: [
      (SubscriptionPlan.monthly as SubscriptionPlan?, L10nKey.subscriptionPlanSolo),
      (.yearly, .subscriptionPlanSolo), (.family, .subscriptionPlanFamily),
      (.familyMember, .subscriptionPlanFamily), (.activation, .subscriptionPlanSolo),
      (.lifetime, .subscriptionPlanSolo), (nil, .subscriptionPlanFree),
    ])
  func planName(plan: SubscriptionPlan?, expected: L10nKey) {
    #expect(SubscriptionCopy.planName(plan) == L10n.string(expected))
  }

  @Test("a used up month reads with the day it works again, and only then")
  func monthUsedUpLine() throws {
    let day = try #require(SubscriptionDates.parse("2027-01-01"))
    let locale = Locale(identifier: "en_US")
    let used = SubscriptionStatus(
      enforced: true, tier: .free, plan: .activation, canBuy: true, monthUsedUpUntil: day)

    let line = SubscriptionCopy.monthUsedUp(used, locale: locale)

    #expect(
      line
        == L10n.string(.subscriptionMonthUsedUp, SubscriptionCopy.day(day, locale: locale)))
    #expect(
      SubscriptionCopy.monthUsedUp(
        SubscriptionStatus(enforced: true, tier: .active, canBuy: true), locale: locale) == nil)
  }

  @Test("a subscription date is counted in the calendar of the locale, not the phone's")
  func dayCalendar() throws {
    let day = try #require(SubscriptionDates.parse("2027-01-01"))

    let line = SubscriptionCopy.day(day, locale: Locale(identifier: "en_US@calendar=buddhist"))

    #expect(line.contains("2570"), "\(line)")
  }

  @Test(
    "the plan row reads Free once the status has ended",
    arguments: [
      (
        SubscriptionTier.active, SubscriptionPlan.yearly as SubscriptionPlan?,
        L10nKey.subscriptionPlanSolo
      ),
      (.ended, .yearly, .subscriptionPlanFree), (.free, nil, .subscriptionPlanFree),
    ])
  func planRow(tier: SubscriptionTier, plan: SubscriptionPlan?, expected: L10nKey) {
    let status = SubscriptionStatus(enforced: true, tier: tier, plan: plan, canBuy: true)

    #expect(SubscriptionCopy.plan(status) == L10n.string(expected))
  }

  @Test(
    "the buy button names the free month first, then a renewal, then a first purchase",
    arguments: [
      (true, true, L10nKey.paywallStartTrial), (false, true, .subscriptionRenew),
      (false, false, .paywallSubscribe),
    ])
  func buyLabel(trial: Bool, boughtBefore: Bool, expected: L10nKey) {
    #expect(
      SubscriptionCopy.buyLabel(trial: trial, boughtBefore: boughtBefore) == L10n.string(expected))
  }
}
