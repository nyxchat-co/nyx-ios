import Foundation
import NyxDomain
import NyxL10n

/// The texts of the subscription screens, which the screens and the tests share.
enum SubscriptionCopy {
  static func planName(_ plan: SubscriptionPlan?) -> String {
    switch plan {
    // A code that never ends reads as the plan it buys
    case .monthly, .yearly, .activation, .lifetime: L10n.string(.subscriptionPlanSolo)
    case .family, .familyMember: L10n.string(.subscriptionPlanFamily)
    case nil: L10n.string(.subscriptionPlanFree)
    }
  }

  /// The plan row: a status that ended reads Free, whatever was held before.
  static func plan(_ status: SubscriptionStatus) -> String {
    planName(status.tier == .ended ? nil : status.plan)
  }

  static func billing(_ billing: SubscriptionBilling) -> String {
    L10n.string(billing == .monthly ? .subscriptionBillingMonthly : .subscriptionBillingYearly)
  }

  static func dateLabel(_ kind: SubscriptionDate.Kind) -> String {
    switch kind {
    case .renewsOn: L10n.string(.subscriptionRenewsOn)
    case .endsOn: L10n.string(.subscriptionEndsOn)
    case .validUntil: L10n.string(.subscriptionValidUntil)
    case .endedOn: L10n.string(.subscriptionEndedOn)
    }
  }

  /// The UTC calendar day in the locale's medium style, whatever zone the phone is in.
  static func day(_ date: Date, locale: Locale) -> String {
    date.formatted(
      Date.FormatStyle(
        date: .abbreviated, time: .omitted, locale: locale, calendar: locale.calendar,
        timeZone: .gmt))
  }

  static func daysLeft(_ days: Int?) -> String? {
    days.map { L10n.plural(.subscriptionDaysLeft, count: $0) }
  }

  /// The line while this month's activations are used up; nil when they are not.
  static func monthUsedUp(_ status: SubscriptionStatus, locale: Locale) -> String? {
    status.monthUsedUpUntil.map {
      L10n.string(.subscriptionMonthUsedUp, day($0, locale: locale))
    }
  }

  /// "2 of 4"
  static func familyCodes(_ count: Int) -> String {
    L10n.string(.subscriptionFamilyCodesCount, count, FamilyPlan.maxCodes)
  }

  /// Why the paywall opened.
  static func reason(_ reason: PaywallReason) -> String {
    switch reason {
    case .setup, .arrival: L10n.string(.paywallReasonArrival)
    case .group: L10n.string(.paywallReasonGroup)
    case .call: L10n.string(.paywallReasonCall)
    case .contact: L10n.string(.paywallReasonContact)
    case .linked: L10n.string(.paywallReasonLinked)
    case .settings: L10n.string(.paywallReasonSettings)
    case .change: L10n.string(.paywallReasonChange)
    }
  }

  /// "Personal  €24.99 / year": the price is the store's own text.
  static func offerLabel(_ offer: SubscriptionOffer) -> String {
    let name =
      offer.plan == .family ? L10n.string(.paywallPlanFamily) : planName(offer.plan)
    let price: L10nKey = offer.plan == .monthly ? .paywallPriceMonth : .paywallPriceYear
    return name + "  " + L10n.string(price, offer.displayPrice)
  }

  /// The buy button: the free month when the selected plan has one, a renewal for who bought before.
  static func buyLabel(trial: Bool, boughtBefore: Bool) -> String {
    if trial { return L10n.string(.paywallStartTrial) }
    return L10n.string(boughtBefore ? .subscriptionRenew : .paywallSubscribe)
  }

  static func notice(_ notice: SubscriptionNotice) -> String {
    switch notice {
    case .unavailable: L10n.string(.subscriptionUnavailable)
    case .pending: L10n.string(.paywallPending)
    case .failed: L10n.string(.subscriptionFailed)
    case .changesLater: L10n.string(.paywallChangesLater)
    case .nothingToRestore: L10n.string(.subscriptionNothingToRestore, "App Store")
    }
  }

  /// What the issuer said to a typed code; nil when nothing was typed.
  static func redeemNotice(_ result: RedeemResult) -> String? {
    switch result {
    case .empty: nil
    case .accepted: L10n.string(.redeemAccepted)
    case .alreadyIssued: L10n.string(.redeemAlreadyIssued)
    case .notYet: L10n.string(.redeemNotYet)
    case .refused: L10n.string(.redeemRefused)
    case .unknown: L10n.string(.redeemUnknown)
    }
  }
}
