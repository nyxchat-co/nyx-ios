import Foundation
import NyxDomain
import NyxFoundation
import StoreKit
import UIKit

/// The products of Nyx in the App Store: the plans it sells, one subscription group "Nyx", and
/// Lifetime, which is only given, with an offer code.
enum StoreProducts {
  static let monthly = "com.nyx.nyxchat.monthly"
  static let yearly = "com.nyx.nyxchat.yearly"
  static let family = "com.nyx.nyxchat.family"
  static let lifetime = "com.nyx.nyxchat.lifetime"
  /// The plans on sale, in the order the paywall lists them.
  static let all = [yearly, monthly, family]
  /// Every product that pays.
  static let entitling = all + [lifetime]

  static func plan(of productId: String) -> SubscriptionPlan? {
    switch productId {
    case monthly: .monthly
    case yearly: .yearly
    case family: .family
    case lifetime: .lifetime
    default: nil
    }
  }
}

/// A transaction as the credential and the status read it, without StoreKit's types.
struct StoreEntry: Sendable, Equatable {
  let productId: String
  /// The signed transaction of the App Store; nil when StoreKit could not verify it.
  let jws: String?
  let revoked: Bool
  let expiresAt: Date?
}

enum StoreCredentials {
  /// The credentials of the account, from `current` and, when nothing there is ours and live, from
  /// the `latest` transaction of every product that pays.
  static func of(current: [StoreEntry], latest: @Sendable (String) async -> StoreEntry?) async
    -> [PayCredential]
  {
    var ended: [StoreEntry] = []
    if !current.contains(where: { StoreProducts.plan(of: $0.productId) != nil && !$0.revoked }) {
      for id in StoreProducts.entitling {
        if let entry = await latest(id) { ended.append(entry) }
      }
    }
    return of(current: current, latest: ended)
  }

  /// The credentials of `current` (the entitlements StoreKit lists) that are verified, ours and not
  /// revoked, the one that ends last first. When there are none, the latest transaction of each
  /// product, marked stale: the issuer then says `not_entitled` for an expired or refunded
  /// purchase, which ends the subscription for the banner, unless a code is there to be asked.
  static func of(current: [StoreEntry], latest: [StoreEntry]) -> [PayCredential] {
    let live = current.filter { StoreProducts.plan(of: $0.productId) != nil && !$0.revoked }
      .sorted { ($0.expiresAt ?? .distantFuture) > ($1.expiresAt ?? .distantFuture) }
    let stale = live.isEmpty
    let source = stale ? latest.filter { StoreProducts.plan(of: $0.productId) != nil } : live
    return source.compactMap { entry in
      entry.jws.map { PayCredential(kind: "apple", value: $0, stale: stale) }
    }
  }
}

extension StoreCredentials {
  /// The credential of the family plan in `current`: the verified, unrevoked family entry, the one
  /// that ends last when there are several. It proves to the issuer who may make family codes.
  static func family(current: [StoreEntry]) -> PayCredential? {
    current.filter { $0.productId == StoreProducts.family && !$0.revoked && $0.jws != nil }
      .max { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
      .flatMap(\.jws).map { PayCredential(kind: "apple", value: $0) }
  }
}

enum StoreEntitlements {
  /// What the account is shown to hold, of the plan it holds in `subscription` and of Lifetime.
  /// A plan that may still renew is the one shown, and one that does is said to have Lifetime
  /// beside it, so that the person can cancel what they pay for nothing. A family plan is shown
  /// until it ends, as its codes are managed there. Otherwise Lifetime is shown.
  static func shown(subscription: StoreEntitlement?, holdsLifetime: Bool) -> StoreEntitlement? {
    guard holdsLifetime else { return subscription }
    // A renewal state that could not be verified is no cancellation
    guard var held = subscription, held.autoRenews != false || held.plan == .family else {
      return StoreEntitlement(plan: .lifetime, autoRenews: nil)
    }
    held.lifetimeBeside = held.autoRenews == true
    return held
  }
}

/// What the subscription needs of the App Store; the seam of the service's tests, as StoreKit's own
/// test sessions do not reach the unit test process (it has no app to host the products).
protocol StoreBilling: Sendable {
  func offers() async -> [SubscriptionOffer]
  func purchase(productId: String, afterPurchase: @escaping @Sendable () async -> Void) async
    -> SubscriptionPurchaseResult
  /// Whether the App Store was reached.
  func sync() async -> Bool
  func showManageSubscriptions() async
  /// Shows the App Store's sheet that takes an offer code; what it gives arrives as a transaction.
  func showOfferCodeRedemption() async
  func credentials() async -> [PayCredential]
  /// The credential of the family plan the account holds, nil without one.
  func familyCredential() async -> PayCredential?
  /// Whether the family plan was bought since `start` by an account that never had a plan.
  func boughtFirstFamily(since start: Date) async -> Bool
  func entitlement() async -> StoreEntitlement?
  /// The plan the account bought last, held or ended; nil when it never bought one.
  func lastBought() async -> SubscriptionPlan?
  func listen(onTransaction: @escaping @Sendable () async -> Void) -> Task<Void, Never>
}

/// The App Store side of the subscription: what is sold, the purchase, the entitlements.
///
/// It reads and writes no wallet and no preferences, so it works before the PIN is typed; whoever
/// reacts to a purchase is the session's `PaySubscriptionService`. It never sets
/// `appAccountToken`, and the signed transaction goes to the issuer only: it is not logged or kept.
public actor StoreKitBilling: StoreBilling {
  private var products: [String: Product] = [:]
  private let log: NyxLog

  public init(log: NyxLog = NyxLog(.pay)) {
    self.log = log
  }

  /// The plans with the store's own price text, in the paywall's order. Empty when the store is
  /// out of reach.
  func offers() async -> [SubscriptionOffer] {
    guard AppStore.canMakePayments, let loaded = await load() else { return [] }
    var offers: [SubscriptionOffer] = []
    for id in StoreProducts.all {
      guard let product = loaded[id], let plan = StoreProducts.plan(of: id) else { continue }
      offers.append(
        SubscriptionOffer(
          id: id, plan: plan, displayPrice: product.displayPrice,
          trialEligible: await Self.trialEligible(product)))
    }
    return offers
  }

  /// A purchase with no options: nothing ties it to the person.
  func purchase(productId: String, afterPurchase: @escaping @Sendable () async -> Void) async
    -> SubscriptionPurchaseResult
  {
    guard let product = await load()?[productId] else { return .failed }
    do {
      switch try await OwnSystemUIPresence.shared.during({ try await product.purchase() }) {
      case .success(.verified(let transaction)):
        // The transaction is finished at once and the issuer asked in the background, so the
        // sheet does not wait for the network
        await transaction.finish()
        Task.detached { await afterPurchase() }
        return .purchased
      case .success(.unverified):
        return .failed
      case .pending:
        return .pending
      case .userCancelled:
        return .cancelled
      @unknown default:
        return .failed
      }
    } catch {
      log.warning("A purchase failed (\(errorTypeName(error)))")
      return .failed
    }
  }

  func sync() async -> Bool {
    do {
      try await OwnSystemUIPresence.shared.during { try await AppStore.sync() }
      return true
    } catch {
      log.warning("The App Store did not sync (\(errorTypeName(error)))")
      return false
    }
  }

  @MainActor
  func showManageSubscriptions() async {
    guard let scene = Self.activeScene else { return }
    try? await OwnSystemUIPresence.shared.during {
      try await AppStore.showManageSubscriptions(in: scene)
    }
  }

  @MainActor
  func showOfferCodeRedemption() async {
    guard let scene = Self.activeScene else { return }
    try? await OwnSystemUIPresence.shared.during {
      try await AppStore.presentOfferCodeRedeemSheet(in: scene)
    }
  }

  @MainActor
  private static var activeScene: UIWindowScene? {
    UIApplication.shared.connectedScenes
      .first { $0.activationState == .foregroundActive } as? UIWindowScene
  }

  /// The credentials for the issuer, best first.
  func credentials() async -> [PayCredential] {
    var current: [StoreEntry] = []
    for await result in Transaction.currentEntitlements {
      current.append(Self.entry(result))
    }
    return await StoreCredentials.of(current: current) { id in
      await Transaction.latest(for: id).map(Self.entry)
    }
  }

  func lastBought() async -> SubscriptionPlan? {
    var last: Transaction?
    for id in StoreProducts.all {
      guard case .verified(let transaction) = await Transaction.latest(for: id) else { continue }
      if transaction.purchaseDate > last?.purchaseDate ?? .distantPast { last = transaction }
    }
    return last.flatMap { StoreProducts.plan(of: $0.productID) }
  }

  func familyCredential() async -> PayCredential? {
    var current: [StoreEntry] = []
    for await result in Transaction.currentEntitlements {
      current.append(Self.entry(result))
    }
    return StoreCredentials.family(current: current)
  }

  /// A renewal and a plan bought again keep the id of the account's first transaction. A purchase
  /// of a plan that is already held gives back the transaction held, which is older than `start`.
  func boughtFirstFamily(since start: Date) async -> Bool {
    guard case .verified(let transaction) = await Transaction.latest(for: StoreProducts.family)
    else { return false }
    return transaction.id == transaction.originalID && transaction.purchaseDate >= start
  }

  /// The plan the App Store account is entitled to now, with its renewal state.
  func entitlement() async -> StoreEntitlement? {
    var best: (transaction: Transaction, plan: SubscriptionPlan)?
    var holdsLifetime = false
    for await result in Transaction.currentEntitlements {
      guard case .verified(let transaction) = result, transaction.revocationDate == nil,
        let plan = StoreProducts.plan(of: transaction.productID)
      else { continue }
      if plan == .lifetime {
        holdsLifetime = true
        continue
      }
      if let held = best,
        (held.transaction.expirationDate ?? .distantFuture)
          >= (transaction.expirationDate ?? .distantFuture)
      {
        continue
      }
      best = (transaction, plan)
    }
    guard let best else {
      return StoreEntitlements.shown(subscription: nil, holdsLifetime: holdsLifetime)
    }
    var autoRenews: Bool?
    var paymentIssue = false
    if let status = await best.transaction.subscriptionStatus {
      if case .verified(let renewal) = status.renewalInfo { autoRenews = renewal.willAutoRenew }
      paymentIssue = status.state == .inGracePeriod || status.state == .inBillingRetryPeriod
    }
    let unit =
      best.plan == .family
      ? await load()?[best.transaction.productID]?.subscription?.subscriptionPeriod.unit : nil
    return StoreEntitlements.shown(
      subscription: StoreEntitlement(
        plan: best.plan, autoRenews: autoRenews, expiresAt: best.transaction.expirationDate,
        paymentIssue: paymentIssue, billing: Self.billing(of: best.plan, unit: unit)),
      holdsLifetime: holdsLifetime)
  }

  /// Calls `onTransaction` for every verified transaction the App Store delivers outside a
  /// purchase of this run (a renewal, an approved Ask to Buy, a purchase on another device): it
  /// finishes the transaction, then calls `onTransaction` in a task of its own, so a slow issuer
  /// never holds the next update. The loop ends with the task.
  nonisolated func listen(onTransaction: @escaping @Sendable () async -> Void) -> Task<Void, Never>
  {
    Task.detached {
      for await result in Transaction.updates {
        guard case .verified(let transaction) = result else { continue }
        await transaction.finish()
        Task.detached { await onTransaction() }
      }
    }
  }

  private func load() async -> [String: Product]? {
    if !products.isEmpty { return products }
    do {
      let loaded = try await Product.products(for: StoreProducts.all)
      products = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
      return products.isEmpty ? nil : products
    } catch {
      log.warning("The products were not loaded (\(errorTypeName(error)))")
      return nil
    }
  }

  /// The plan names its period; the family plan takes it from the product.
  private static func billing(of plan: SubscriptionPlan, unit: Product.SubscriptionPeriod.Unit?)
    -> SubscriptionBilling?
  {
    switch plan {
    case .monthly: .monthly
    case .yearly: .yearly
    case .family: unit == .year ? .yearly : (unit == .month ? .monthly : nil)
    case .familyMember, .activation, .lifetime: nil
    }
  }

  private static func entry(_ result: VerificationResult<Transaction>) -> StoreEntry {
    switch result {
    case .verified(let transaction):
      StoreEntry(
        productId: transaction.productID, jws: result.jwsRepresentation,
        revoked: transaction.revocationDate != nil, expiresAt: transaction.expirationDate)
    case .unverified(let transaction, _):
      StoreEntry(
        productId: transaction.productID, jws: nil, revoked: transaction.revocationDate != nil,
        expiresAt: transaction.expirationDate)
    }
  }

  /// The store lists a free-trial offer and says the account may take it.
  private static func trialEligible(_ product: Product) async -> Bool {
    guard let info = product.subscription, info.introductoryOffer?.paymentMode == .freeTrial
    else { return false }
    return await info.isEligibleForIntroOffer
  }
}

/// What the App Store account is entitled to now.
struct StoreEntitlement: Sendable, Equatable {
  let plan: SubscriptionPlan
  let autoRenews: Bool?
  /// When the paid period ends, from the transaction.
  let expiresAt: Date?
  /// The store is in a grace or billing retry period: the payment did not go through.
  let paymentIssue: Bool
  let billing: SubscriptionBilling?
  /// Lifetime is held beside this plan, which still renews.
  var lifetimeBeside: Bool

  init(
    plan: SubscriptionPlan, autoRenews: Bool?, expiresAt: Date? = nil, paymentIssue: Bool = false,
    billing: SubscriptionBilling? = nil, lifetimeBeside: Bool = false
  ) {
    self.lifetimeBeside = lifetimeBeside
    self.plan = plan
    self.autoRenews = autoRenews
    self.expiresAt = expiresAt
    self.paymentIssue = paymentIssue
    self.billing = billing
  }
}

/// The App Store entitlement of the account, for the issuer. It has a credential only for a
/// transaction StoreKit verified.
public struct StoreKitEntitlementSource: EntitlementSource {
  private let billing: StoreKitBilling

  public init(billing: StoreKitBilling) {
    self.billing = billing
  }

  public func credentials() async throws -> [PayCredential] {
    await billing.credentials()
  }
}
