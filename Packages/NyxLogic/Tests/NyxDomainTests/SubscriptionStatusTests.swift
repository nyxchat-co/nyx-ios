import Foundation
import Testing

@testable import NyxDomain

struct SubscriptionStatusTests {
  private func resolve(
    enforced: Bool = true, lapsed: Bool = false, plan: SubscriptionPlan? = nil,
    hasActivation: Bool = false, hasBatch: Bool = false, tokensLeft: Int = 0,
    hadBatch: Bool = false, isLinked: Bool = false, lastBought: SubscriptionPlan? = nil,
    hasLifetime: Bool = false
  ) -> SubscriptionStatus {
    SubscriptionStatus.resolve(
      enforced: enforced, lapsed: lapsed, plan: plan, hasActivation: hasActivation,
      hasLifetime: hasLifetime, hasBatch: hasBatch, hadBatch: hadBatch, autoRenews: nil,
      tokensLeft: tokensLeft, canBuy: true,
      isLinked: isLinked,
      lastBought: lastBought)
  }

  /// What a phone holds in a month whose activations are used up.
  struct UsedUp: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var monthUsedUp = true
    var lapsed = false
    var plan: SubscriptionPlan?
    var tokens = 0
    var hadBatch = false
    var isLinked = false
    var hasActivation = true
    var autoRenews: Bool?
    var storeEnds: String?
    var codeEnds: String?
    let tier: SubscriptionTier
    let isTold: Bool
  }

  @Test(
    "a month whose activations are used up says when they work again, and ends nothing",
    arguments: [
      UsedUp(testDescription: "a code on a new install", tier: .free, isTold: true),
      UsedUp(testDescription: "a code, an old batch", hadBatch: true, tier: .free, isTold: true),
      UsedUp(testDescription: "a store plan", plan: .yearly, tier: .active, isTold: true),
      UsedUp(testDescription: "lapsed", lapsed: true, tier: .ended, isTold: false),
      UsedUp(testDescription: "tokens left", tokens: 3, tier: .active, isTold: false),
      UsedUp(testDescription: "a linked device", isLinked: true, tier: .free, isTold: false),
      UsedUp(
        testDescription: "not used up", monthUsedUp: false, hadBatch: true, tier: .ended,
        isTold: false),
      UsedUp(
        testDescription: "no credential left", hadBatch: true, hasActivation: false,
        tier: .ended, isTold: false),
      UsedUp(
        testDescription: "a plan that ends this month", plan: .yearly, hasActivation: false,
        autoRenews: false, storeEnds: "2026-12-28", tier: .active, isTold: false),
      UsedUp(
        testDescription: "a plan that ends on the first", plan: .yearly, hasActivation: false,
        autoRenews: false, storeEnds: "2027-01-01", tier: .active, isTold: false),
      UsedUp(
        testDescription: "cancelled, paid into next year", plan: .yearly, hasActivation: false,
        autoRenews: false, storeEnds: "2027-05-01", tier: .active, isTold: true),
      UsedUp(
        testDescription: "a code paid to the first", codeEnds: "2027-01-01", tier: .free,
        isTold: false),
      UsedUp(testDescription: "paid past it", codeEnds: "2027-01-02", tier: .free, isTold: true),
      UsedUp(testDescription: "an old day", codeEnds: "2026-12-01", tier: .free, isTold: true),
    ])
  func usedUp(_ row: UsedUp) {
    let status = SubscriptionStatus.resolve(
      enforced: true, lapsed: row.lapsed, plan: row.plan, hasActivation: row.hasActivation,
      hadBatch: row.hadBatch, autoRenews: row.autoRenews, tokensLeft: row.tokens, canBuy: true,
      isLinked: row.isLinked, storeExpiresAt: row.storeEnds.map { day($0) },
      paidThrough: row.codeEnds.map { day($0) }, monthUsedUp: row.monthUsedUp,
      now: Date(timeIntervalSince1970: 1_797_336_000))

    #expect(status.tier == row.tier)
    #expect(status.monthUsedUpUntil == (row.isTold ? day("2027-01-01") : nil))
  }

  @Test(
    "a send refused for want of a token opens the paywall when gated or used up",
    arguments: [
      (SubscriptionStatus(enforced: true, tier: .free), true),
      (SubscriptionStatus(enforced: true, tier: .active, plan: .yearly), false),
      (
        SubscriptionStatus(
          enforced: true, tier: .active, plan: .yearly,
          monthUsedUpUntil: Date(timeIntervalSince1970: 1_798_761_600)), true
      ),
      (SubscriptionStatus(enforced: false, tier: .free), false),
    ])
  func answersRefusal(status: SubscriptionStatus, opens: Bool) {
    #expect(status.answersRefusal == opens)
  }

  @Test(
    "the tier follows what is paid for",
    arguments: [
      (SubscriptionTier.free, false, nil as SubscriptionPlan?, false, 0),
      (.active, false, .monthly, false, 0),
      (.active, false, nil, false, 12),
      (.ended, true, .yearly, true, 5),
    ])
  func tier(
    expected: SubscriptionTier, lapsed: Bool, plan: SubscriptionPlan?, activation: Bool, tokens: Int
  ) {
    let status = resolve(lapsed: lapsed, plan: plan, hasActivation: activation, tokensLeft: tokens)

    #expect(status.tier == expected)
  }

  @Test(
    "a code is active with this month's batch, ended with an older one only, free before the first",
    arguments: [
      (SubscriptionTier.active, true, true), (.ended, false, true), (.free, false, false),
    ])
  func codeTier(expected: SubscriptionTier, hasBatch: Bool, hadBatch: Bool) {
    let status = resolve(hasActivation: true, hasBatch: hasBatch, hadBatch: hadBatch)

    #expect(status.tier == expected)
  }

  @Test(
    "the free note of the code screen shows only for an account known to be free",
    arguments: [
      (SubscriptionStatus(enforced: true, tier: .free), true),
      (SubscriptionStatus(enforced: true, tier: .ended, plan: .monthly), true),
      (SubscriptionStatus(enforced: true, tier: .active, plan: .monthly), false),
      (SubscriptionStatus(enforced: true, tier: .free, plan: .activation), false),
      (SubscriptionStatus(enforced: true, tier: .active, tokensLeft: 40, hasBatch: true), false),
      (
        SubscriptionStatus(enforced: true, tier: .active, plan: .yearly, canSubscribe: false),
        false
      ),
      (SubscriptionStatus(enforced: false, tier: .free), false),
      (SubscriptionStatus(enforced: true, tier: .free, isLinked: true), false),
    ])
  func knownFree(status: SubscriptionStatus, shown: Bool) {
    #expect(status.isKnownFree == shown)
  }

  @Test("a store plan or tokens left stay active with no batch kept")
  func planBeatsBatch() {
    #expect(resolve(plan: .monthly).tier == .active)
    #expect(resolve(hasActivation: true, tokensLeft: 3).tier == .active)
  }

  @Test("an activation code without a store plan reads as an activation code")
  func activationPlan() {
    #expect(resolve(hasActivation: true).plan == .activation)
    #expect(resolve(plan: .family, hasActivation: true).plan == .family)
  }

  @Test("a lifetime code shows Lifetime with no date; lapsed it is Free; a store plan wins")
  func lifetime() {
    let held = resolve(hasActivation: true, hasBatch: true, hasLifetime: true)
    #expect(held.plan == .lifetime)
    #expect(held.isLifetime)
    #expect(held.date == nil)

    let lapsed = resolve(lapsed: true, hasActivation: true, hasLifetime: true)
    #expect(!lapsed.isLifetime)

    #expect(resolve(plan: .yearly, hasActivation: true, hasLifetime: true).plan == .yearly)
    #expect(
      resolve(hasActivation: true, hasBatch: true, lastBought: .family, hasLifetime: true)
        .boughtBefore)
  }

  @Test("Lifetime from the App Store never ends, has no date and sells nothing")
  func storeLifetime() {
    let held = resolve(plan: .lifetime, hasBatch: true)

    #expect(held.isLifetime)
    #expect(held.date == nil)
    #expect(!held.canSubscribe)
    #expect(!held.lifetimeBeside)
  }

  @Test(
    "Lifetime is said beside a store plan only while that one renews",
    arguments: [
      Beside("from the App Store", fromStore: true, shown: true),
      Beside("from a code of ours", fromCode: true, shown: true),
      Beside("no Lifetime", shown: false),
      Beside("cancelled", fromStore: true, autoRenews: false, shown: false),
      Beside("no store plan", fromCode: true, plan: nil, shown: false),
      Beside("the issuer found nobody entitled", fromStore: true, lapsed: true, shown: false),
      Beside("a linked device", fromStore: true, isLinked: true, shown: false),
    ])
  func lifetimeBeside(_ row: Beside) {
    let status = SubscriptionStatus.resolve(
      enforced: true, lapsed: row.lapsed, plan: row.plan, hasActivation: row.fromCode,
      hasLifetime: row.fromCode, autoRenews: row.autoRenews, tokensLeft: 0, canBuy: true,
      isLinked: row.isLinked, storeLifetimeBeside: row.fromStore)

    #expect(status.lifetimeBeside == row.shown)
  }

  /// A store plan with or without Lifetime held beside it.
  struct Beside: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let fromStore: Bool
    let fromCode: Bool
    let plan: SubscriptionPlan?
    let autoRenews: Bool
    let lapsed: Bool
    let isLinked: Bool
    let shown: Bool

    init(
      _ testDescription: String, fromStore: Bool = false, fromCode: Bool = false,
      plan: SubscriptionPlan? = .yearly, autoRenews: Bool = true, lapsed: Bool = false,
      isLinked: Bool = false, shown: Bool
    ) {
      self.testDescription = testDescription
      self.fromStore = fromStore
      self.fromCode = fromCode
      self.plan = plan
      self.autoRenews = autoRenews
      self.lapsed = lapsed
      self.isLinked = isLinked
      self.shown = shown
    }
  }

  @Test("the tokens left after a purchase ended keep its plan, which can be bought again")
  func endedWithinMonth() {
    let ended = resolve(tokensLeft: 5, lastBought: .family)
    #expect(ended.plan == .family)
    #expect(ended.endedWithinMonth)
    #expect(ended.canSubscribe)

    #expect(resolve(lastBought: .family).plan == nil)
    #expect(!resolve(plan: .yearly, tokensLeft: 5).endedWithinMonth)
    #expect(!resolve(hasActivation: true, tokensLeft: 5).endedWithinMonth)
  }

  @Test("a linked device with the tokens it was given has nothing that ended and nothing to buy")
  func linked() {
    let linked = resolve(tokensLeft: 5, isLinked: true)
    #expect(linked.tier == .active)
    #expect(!linked.endedWithinMonth)
    #expect(!linked.canSubscribe)
  }

  @Test("a linked device waiting for its tokens is free, never ended, and ignores the store")
  func linkedWaiting() {
    let waiting = resolve(plan: .yearly, hadBatch: true, isLinked: true)
    #expect(waiting.tier == .free)
    #expect(waiting.plan == nil)
    #expect(!waiting.wantsOffer)
  }

  @Test("a feature opens the paywall for the free and the ended, not for the active")
  func gated() {
    #expect(resolve().isGated)
    #expect(resolve(lapsed: true).isGated)
    #expect(!resolve(plan: .yearly).isGated)
    #expect(!resolve(enforced: false, lapsed: true).isGated)
  }

  @Test(
    "plans are offered only to an enforced main device holding nothing",
    arguments: [
      (true, false, false, false, false, true),
      (false, false, false, false, false, false),
      (true, true, false, false, false, false),
      (true, false, true, false, false, false),
      (true, false, false, true, false, false),
      (true, false, false, false, true, false),
    ])
  func wantsOffer(
    enforced: Bool, lapsed: Bool, hasPlan: Bool, hasCode: Bool, linked: Bool, offered: Bool
  ) {
    let status = resolve(
      enforced: enforced, lapsed: lapsed, plan: hasPlan ? .yearly : nil, hasActivation: hasCode,
      isLinked: linked)

    #expect(status.wantsOffer == offered)
  }

  @Test(
    "the chat starts left show only when they run low",
    arguments: [(SubscriptionTier.active, 100, false), (.active, 99, true), (.free, 0, false)])
  func tokensLeft(tier: SubscriptionTier, left: Int, shown: Bool) {
    let status = SubscriptionStatus(
      enforced: true, tier: tier, tokensLeft: left, hasBatch: true)
    #expect(status.showsTokensLeft == shown)
    let bought = SubscriptionStatus(enforced: true, tier: tier, tokensLeft: 0)
    #expect(!bought.showsTokensLeft, "bought, tokens on their way")
  }

  // 2026-12-15 12:00 UTC
  private static let now = Date(timeIntervalSince1970: 1_797_336_000)

  private func day(_ text: String) -> Date { SubscriptionDates.parse(text)! }

  private func dated(
    lapsed: Bool = false, plan: SubscriptionPlan? = nil, hasActivation: Bool = false,
    hasBatch: Bool = false, autoRenews: Bool? = nil, expires: String? = nil,
    paidThrough: String? = nil, tokensLeft: Int = 0, lastBought: SubscriptionPlan? = nil,
    isLinked: Bool = false
  ) -> SubscriptionDate? {
    SubscriptionStatus.resolve(
      enforced: true, lapsed: lapsed, plan: plan, hasActivation: hasActivation,
      hasBatch: hasBatch, hadBatch: hasBatch, autoRenews: autoRenews, tokensLeft: tokensLeft,
      canBuy: true, isLinked: isLinked, lastBought: lastBought,
      storeExpiresAt: expires.map { day($0).addingTimeInterval(13 * 3600) },
      paidThrough: paidThrough.map(day), now: Self.now
    ).date
  }

  @Test("a renewing store plan shows its renewal day, counted within a month")
  func renewing() {
    let near = dated(plan: .yearly, autoRenews: true, expires: "2026-12-20")
    let far = dated(plan: .yearly, autoRenews: true, expires: "2027-06-20")

    #expect(near == SubscriptionDate(kind: .renewsOn, day: day("2026-12-20"), daysLeft: 5))
    #expect(far == SubscriptionDate(kind: .renewsOn, day: day("2027-06-20")))
  }

  @Test(
    "a store plan that will not renew ends on the later of its last day and the month end",
    arguments: [
      ("2026-12-20", false, "2026-12-20", 5), ("2026-12-20", true, "2026-12-31", 16),
      ("2026-12-10", true, "2026-12-31", 16), ("2027-03-01", true, "2027-03-01", nil),
    ])
  func nonRenewing(expires: String, hasBatch: Bool, ends: String, left: Int?) {
    let date = dated(plan: .monthly, hasBatch: hasBatch, autoRenews: false, expires: expires)

    #expect(date == SubscriptionDate(kind: .endsOn, day: day(ends), daysLeft: left))
  }

  @Test("a store plan that ended with tokens left ends on the last day of the month")
  func endedWithTokens() {
    let date = dated(hasBatch: true, tokensLeft: 5, lastBought: .yearly)

    #expect(date == SubscriptionDate(kind: .endsOn, day: day("2026-12-31"), daysLeft: 16))
  }

  @Test(
    "an activation code is valid until the day before the issuer's paid-through day",
    arguments: [
      ("2027-01-01", false, "2026-12-31", 16), ("2026-12-20", true, "2026-12-31", 16),
      ("2027-06-01", false, "2027-05-31", nil),
    ])
  func activation(paidThrough: String, hasBatch: Bool, until: String, left: Int?) {
    let date = dated(hasActivation: true, hasBatch: hasBatch, paidThrough: paidThrough)

    #expect(date == SubscriptionDate(kind: .validUntil, day: day(until), daysLeft: left))
  }

  @Test("a code the issuer never dated is valid until the month end only with this month's batch")
  func activationUndated() {
    #expect(dated(hasActivation: true) == nil)
    #expect(dated(hasActivation: true, hasBatch: true)?.day == day("2026-12-31"))
  }

  @Test("an ended subscription says when it ended if it is known")
  func ended() {
    #expect(
      dated(lapsed: true, hasActivation: true, paidThrough: "2026-12-01")
        == SubscriptionDate(kind: .endedOn, day: day("2026-11-30")))
    #expect(dated(lapsed: true) == nil)
    #expect(dated(lapsed: true, hasActivation: true, paidThrough: "2027-01-01") == nil)
  }

  @Test("a linked device shows no date")
  func noDate() {
    #expect(dated(hasBatch: true, tokensLeft: 5, isLinked: true) == nil)
    #expect(dated(plan: .yearly, autoRenews: true, expires: "2027-01-01", isLinked: true) == nil)
  }

  @Test("a day is read only as a real YYYY-MM-DD")
  func parse() {
    #expect(SubscriptionDates.text(day("2028-02-29")) == "2028-02-29")
    #expect(SubscriptionDates.parse("2027-02-29") == nil)
    #expect(SubscriptionDates.parse("2027-2-9") == nil)
  }

  @Test("billing, a payment problem and the family code count belong to a store plan only")
  func storeFacts() {
    let status = SubscriptionStatus.resolve(
      enforced: true, lapsed: false, plan: .family, hasActivation: false, autoRenews: true,
      tokensLeft: 0, canBuy: true, billing: .yearly, paymentIssue: true, familyCodes: 2)

    #expect(status.billing == .yearly)
    #expect(status.paymentIssue)
    #expect(status.familyCodes == 2)

    let code = SubscriptionStatus.resolve(
      enforced: true, lapsed: false, plan: nil, hasActivation: true, hasBatch: true,
      autoRenews: nil, tokensLeft: 3, canBuy: true, billing: .yearly, paymentIssue: true,
      familyCodes: 2)
    #expect(code.billing == nil)
    #expect(!code.paymentIssue)
    #expect(code.familyCodes == nil)
  }
}
