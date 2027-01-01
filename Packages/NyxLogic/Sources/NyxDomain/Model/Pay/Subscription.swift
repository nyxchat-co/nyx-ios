import Foundation

/// What the person bought. An activation code is a code from nyxchat.co rather than a store purchase; a
/// family member holds a code the payer of a family plan made; lifetime, from a code of ours or of
/// the App Store, never ends.
public enum SubscriptionPlan: String, Sendable, Hashable, CaseIterable {
  case monthly
  case yearly
  case family
  case familyMember
  case activation
  case lifetime

  /// Whether the App Store sells and manages the plan; the others are codes.
  public var isFromStore: Bool {
    switch self {
    case .monthly, .yearly, .family: true
    case .familyMember, .activation, .lifetime: false
    }
  }
}

public enum SubscriptionTier: Sendable, Hashable {
  /// Nothing is paid for: the person receives, and replies to subscribers.
  case free
  case active
  /// The issuer said the subscription is over.
  case ended
}

/// The state of the subscription as the screens show it. It never decides whether a message is
/// sent: the mediator's mark alone does.
public struct SubscriptionStatus: Sendable, Hashable {
  /// The mediator refuses unmarked forwards. While it does not, no paywall, banner or row shows.
  public let enforced: Bool
  public let tier: SubscriptionTier
  /// The plan held. The tokens of the month outlive a purchase: until they go, it is the plan
  /// last bought.
  public let plan: SubscriptionPlan?
  /// Whether the store renews the plan; nil for an activation code or no plan.
  public let autoRenews: Bool?
  public let tokensLeft: Int
  /// A verified keys document of the current month is held, so a purchase can be turned into
  /// tokens at once.
  public let canBuy: Bool
  /// This is a linked device: the main device holds the subscription and the codes.
  public let isLinked: Bool
  /// The store account bought a plan before, so buying one now renews it.
  public let boughtBefore: Bool
  /// The store account holds no plan, so it may start one even while tokens are left. Never on a
  /// linked device: the main device buys.
  public let canSubscribe: Bool
  /// The month's tokens were issued to this install; a purchase is in a moment before they are.
  public let hasBatch: Bool
  /// How a store plan bills; nil for a code or no plan.
  public let billing: SubscriptionBilling?
  /// The renewal or end date of the plan, when one is known.
  public let date: SubscriptionDate?
  /// The store could not take the payment (grace or billing retry): a problem to mend in the App Store.
  public let paymentIssue: Bool
  /// How many family codes the payer made; nil unless this is the payer of a family plan.
  public let familyCodes: Int?
  /// Set while the issuer signs no more batches for this month: the day they work again. Nil when
  /// nothing held pays on that day.
  public var monthUsedUpUntil: Date?
  /// The issuer's answer that it signs no more for this month is remembered, whether or not a line
  /// is told of it.
  public let isMonthRemembered: Bool
  /// Lifetime is held beside a store plan that still renews: the person pays for what they have
  /// for good.
  public let lifetimeBeside: Bool

  public init(
    enforced: Bool, tier: SubscriptionTier, plan: SubscriptionPlan? = nil,
    autoRenews: Bool? = nil, tokensLeft: Int = 0, canBuy: Bool = false, isLinked: Bool = false,
    boughtBefore: Bool = false, canSubscribe: Bool = false, hasBatch: Bool = false,
    billing: SubscriptionBilling? = nil, date: SubscriptionDate? = nil,
    paymentIssue: Bool = false, familyCodes: Int? = nil, monthUsedUpUntil: Date? = nil,
    isMonthRemembered: Bool = false, lifetimeBeside: Bool = false
  ) {
    self.lifetimeBeside = lifetimeBeside
    self.monthUsedUpUntil = monthUsedUpUntil
    self.isMonthRemembered = isMonthRemembered
    self.billing = billing
    self.date = date
    self.paymentIssue = paymentIssue
    self.familyCodes = familyCodes
    self.isLinked = isLinked
    self.boughtBefore = boughtBefore
    self.canSubscribe = canSubscribe
    self.hasBatch = hasBatch
    self.enforced = enforced
    self.tier = tier
    self.plan = plan
    self.autoRenews = autoRenews
    self.tokensLeft = tokensLeft
    self.canBuy = canBuy
  }

  /// A feature that needs a subscription opens the paywall here.
  public var isGated: Bool { enforced && tier != .active }

  /// A send or a call refused for want of a token opens the paywall: the person is gated, or this
  /// month's activations are used up, which the paywall says.
  public var answersRefusal: Bool { isGated || (enforced && monthUsedUpUntil != nil) }

  /// Plans are drawn only for a main device that is enforced and holds nothing: no plan, no code,
  /// no tokens, nothing that ended.
  public var wantsOffer: Bool { enforced && tier == .free && plan == nil && !isLinked }

  /// This account is known to be free: nothing is held, no code, nothing running, and payment is
  /// enforced. It says nothing of anyone else, and a linked device never knows, since the main
  /// device holds the purchase.
  public var isKnownFree: Bool {
    enforced && !isLinked && tier != .active && (plan == nil || tier == .ended)
  }

  /// The purchase ended and the tokens it brought still work until the month does.
  public var endedWithinMonth: Bool { canSubscribe && tier == .active && plan?.isFromStore == true }

  /// The store holds a plan of ours that renews: it may be swapped for another one.
  public var canChangePlan: Bool {
    tier == .active && !isLinked && plan?.isFromStore == true && autoRenews == true
  }

  /// Lifetime is held: the plan is paid for good, so nothing offers a purchase.
  public var isLifetime: Bool { plan == .lifetime && tier == .active }

  /// The count matters to nobody until it runs low, and says nothing before the month's tokens
  /// are in.
  public var showsTokensLeft: Bool { tier != .free && hasBatch && tokensLeft < 100 }

  /// The status from what the store, the wallet and the issuer say.
  public static func resolve(
    enforced: Bool, lapsed: Bool, plan: SubscriptionPlan?, hasActivation: Bool,
    hasFamilyCode: Bool = false, hasLifetime: Bool = false, hasBatch: Bool = false,
    hadBatch: Bool = false,
    autoRenews: Bool?, tokensLeft: Int, canBuy: Bool, isLinked: Bool = false,
    lastBought: SubscriptionPlan? = nil, billing: SubscriptionBilling? = nil,
    storeExpiresAt: Date? = nil, paidThrough: Date? = nil, paymentIssue: Bool = false,
    familyCodes: Int? = nil, monthUsedUp: Bool = false, storeLifetimeBeside: Bool = false,
    now: Date = Date()
  ) -> SubscriptionStatus {
    // A linked device holds no store plan of its own: the main device's batch covers it
    let plan = isLinked ? nil : plan
    let held: SubscriptionPlan? =
      hasActivation && hasLifetime
      ? .lifetime : hasFamilyCode ? .familyMember : (hasActivation ? .activation : nil)
    // Paid for, with nothing of this month to show: the issuer gave this month's share already
    let holds = plan != nil || hasFamilyCode || hasActivation
    let usedUp = monthUsedUp && holds && !lapsed && !isLinked && !hasBatch && tokensLeft == 0
    let next = Self.nextMonth(after: now)
    let tier: SubscriptionTier =
      if lapsed {
        .ended
      } else if plan != nil || hasBatch || tokensLeft > 0 {
        .active
      } else if isLinked {
        .free
      } else if hadBatch && !usedUp {
        .ended
      } else {
        .free
      }
    let spending = hasBatch || tokensLeft > 0 ? lastBought ?? .monthly : nil
    let shown = plan ?? held ?? spending
    let date =
      isLinked
      ? nil
      : SubscriptionDates.date(
        plan: shown, tier: tier, autoRenews: autoRenews, entitled: plan != nil,
        hasBatch: hasBatch, lastPaid: storeExpiresAt, paidThrough: paidThrough, now: now)
    // The line promises a day, so something held has to pay on it
    let isTold =
      usedUp
      && Self.paysOn(
        next, plan: plan, autoRenews: autoRenews, storeExpiresAt: storeExpiresAt,
        hasFamilyCode: hasFamilyCode, hasActivation: hasActivation, hasLifetime: hasLifetime,
        paidThrough: paidThrough, now: now)
    return SubscriptionStatus(
      enforced: enforced, tier: tier, plan: shown,
      autoRenews: isLinked ? nil : autoRenews, tokensLeft: tokensLeft, canBuy: canBuy,
      isLinked: isLinked,
      boughtBefore: lastBought != nil, canSubscribe: plan == nil && !isLinked,
      hasBatch: hasBatch, billing: plan?.isFromStore == true ? billing : nil, date: date,
      paymentIssue: plan != nil && paymentIssue,
      familyCodes: plan == .family ? familyCodes : nil,
      monthUsedUpUntil: isTold ? next : nil, isMonthRemembered: monthUsedUp,
      // `plan` is the store's, and renews here only while it is a subscription
      lifetimeBeside: plan != nil && autoRenews == true && tier != .ended
        && (storeLifetimeBeside || (hasActivation && hasLifetime)))
  }

  /// Whether something held still pays on `day`, the first of the next month. An end that is not
  /// known counts as paying.
  private static func paysOn(
    _ day: Date, plan: SubscriptionPlan?, autoRenews: Bool?, storeExpiresAt: Date?,
    hasFamilyCode: Bool, hasActivation: Bool, hasLifetime: Bool, paidThrough: Date?, now: Date
  ) -> Bool {
    let storePays =
      plan != nil
      && !(autoRenews == false
        && storeExpiresAt.map { $0 < day.addingTimeInterval(86_400) } == true)
    // `paidThrough` is the first day not paid for; one that has passed is an earlier code's
    let codePays =
      hasActivation
      && (hasLifetime || !(paidThrough.map { $0 > now && $0 <= day } == true))
    return storePays || hasFamilyCode || codePays
  }

  /// The first day of the month after `now`, as the issuer counts months.
  private static func nextMonth(after now: Date) -> Date {
    let next = PayEpoch(unixMillis: Int64(now.timeIntervalSince1970 * 1000)).next
    return Date(timeIntervalSince1970: Double(next.startMillis) / 1000)
  }
}

/// A plan the store sells, with the store's own price text.
public struct SubscriptionOffer: Sendable, Equatable, Identifiable {
  public let id: String
  public let plan: SubscriptionPlan
  public let displayPrice: String
  /// The store says the person gets the free month.
  public let trialEligible: Bool

  public init(id: String, plan: SubscriptionPlan, displayPrice: String, trialEligible: Bool) {
    self.id = id
    self.plan = plan
    self.displayPrice = displayPrice
    self.trialEligible = trialEligible
  }
}

public enum SubscriptionPurchaseResult: Sendable, Equatable {
  case purchased
  /// The store waits for an approval (Ask to Buy): not a credential yet.
  case pending
  case cancelled
  case failed
}

/// What a code is for: an activation code from nyxchat.co, or a code a family plan's payer made. The raw
/// value is the `kind` the wallet keeps it under and the issuer is asked with.
public enum PayCodeKind: String, Sendable, Equatable {
  case activation = "code"
  case family
}

/// What came of a code the person typed.
public enum RedeemResult: Sendable, Equatable {
  /// Nothing was typed.
  case empty
  /// The issuer took the code and gave the batch.
  case accepted
  /// The issuer already gave this code's batch for the month. The code is kept.
  case alreadyIssued
  /// The issuer says the code is not paid for. It is forgotten.
  case refused
  /// The issuer cannot sign this month yet. The code is kept and asked with again on its own.
  case notYet
  /// The issuer was out of reach or answered otherwise. The code is kept for the next session.
  case unknown
}

/// What a restore found.
public enum SubscriptionRestoreResult: Sendable, Equatable {
  case restored
  /// The App Store answered and holds no plan.
  case nothing
  /// The App Store was not reached, or the sign-in was cancelled.
  case unreachable
}

/// The subscription of the person, over the App Store and the payment issuer.
public protocol SubscriptionService: Sendable {
  func status() async -> SubscriptionStatus
  /// Yields when a purchase or a renewal was taken to the issuer, and when a batch arrives or a
  /// month reads as used up, so the status may read otherwise.
  func changes() -> AsyncStream<Void>
  /// Fetches the keys document of the month, so a purchase can be turned into tokens at once;
  /// `status().canBuy` is true after it. Called when the paywall opens.
  func prepare() async
  func offers() async -> [SubscriptionOffer]
  func purchase(offerId: String) async -> SubscriptionPurchaseResult
  /// Asks the App Store to sync, then asks the issuer for the batches again.
  func restore() async -> SubscriptionRestoreResult
  /// Shows the App Store's own screen to change or cancel the plan.
  func manage() async
  /// Shows the App Store's own sheet that takes an offer code; what it gives is picked up as any
  /// purchase is.
  func redeemStoreCode() async
  /// Redeems a code of `kind`. An activation code is typed only in a build with code entry; a family code
  /// is typed in every build.
  func redeem(code: String, kind: PayCodeKind) async -> RedeemResult
}
