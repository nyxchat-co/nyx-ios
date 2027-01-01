import NyxDomain
import NyxPay

/// The subscription of the unlocked session, reached when a screen asks: the service lives with the
/// session's wallet, which does not exist before the PIN.
struct SessionSubscription: SubscriptionService {
  let service: @Sendable () -> any SubscriptionService
  let isLocked: @Sendable () -> Bool

  func status() async -> SubscriptionStatus { await service().status() }
  func changes() -> AsyncStream<Void> { service().changes() }
  func prepare() async { await service().prepare() }
  func offers() async -> [SubscriptionOffer] { await service().offers() }
  func purchase(offerId: String) async -> SubscriptionPurchaseResult {
    await service().purchase(offerId: offerId)
  }
  func restore() async -> SubscriptionRestoreResult { await service().restore() }
  func manage() async { await service().manage() }
  /// A tap that a lock overtook puts no sheet over the PIN.
  func redeemStoreCode() async {
    guard !isLocked() else { return }
    await service().redeemStoreCode()
  }
  func redeem(code: String, kind: PayCodeKind) async -> RedeemResult {
    await service().redeem(code: code, kind: kind)
  }
}

/// The family codes of the unlocked session, reached when the screen asks.
struct SessionFamilyCodes: FamilyCodesService {
  let family: @Sendable () -> FamilySlots

  func list() async -> [String] { await family().list() }
  func knowsAll() async -> Bool { await family().knowsAll() }
  func add(confirmed: Bool) async -> SlotsResult { await family().add(confirmed: confirmed) }
  func remove(_ code: String) async -> SlotsResult { await family().remove(code) }
  func reset() async -> SlotsResult { await family().reset() }
}

extension AppContainer {
  /// Who asks for the paywall, and why.
  public var paywallRequests: PaywallRequests { single { PaywallRequests() } }

  /// Opens the paywall, saying `reason`; never over the PIN of a locked app.
  @discardableResult
  public func openPaywall(_ reason: PaywallReason) -> Task<Void, Never> {
    Task {
      let reason = await paywallReason(reason)
      guard authenticationStateManager.isAuthenticated, !authenticationStateManager.isLocked
      else { return }
      paywallRequests.setPending(reason)
      navigationHandler.send(ScreenNavigation.subscription)
    }
  }

  /// What a linked device says where the main one says "one of you needs a subscription": the
  /// account's subscription is the main device's, so there is nothing to buy here.
  public func paywallReason(_ reason: PaywallReason) async -> PaywallReason {
    guard reason == .contact, (try? await session().deviceDirectory.isMain()) == false else {
      return reason
    }
    return .linked
  }

  /// What the Family codes screen reads and does.
  public var familyCodes: any FamilyCodesService {
    single { SessionFamilyCodes(family: { [unowned self] in session().pay.family }) }
  }

  /// What the paywall and the section in Settings read and do.
  public var subscription: any SubscriptionService {
    single {
      SessionSubscription(
        service: { [unowned self] in session().pay.subscription }, isLocked: isAppLocked)
    }
  }
}
