import NyxDomain
import os

/// A `SubscriptionService` that answers from what a test sets, and records what was asked.
public final class FakeSubscriptionService: SubscriptionService {
  public struct State: Sendable {
    public var status: SubscriptionStatus
    public var offers: [SubscriptionOffer] = []
    public var purchaseResult: SubscriptionPurchaseResult = .purchased
    /// What the status becomes after a restore.
    public var restoredStatus: SubscriptionStatus?
    public var restoreResult = SubscriptionRestoreResult.restored
    public var redeemResult = RedeemResult.accepted
    /// What the status becomes after the App Store's code sheet.
    public var storeCodeStatus: SubscriptionStatus?
    public var calls: [String] = []
    public var offersAsked = 0
  }

  private let box: OSAllocatedUnfairLock<State>

  public init(status: SubscriptionStatus, offers: [SubscriptionOffer] = []) {
    box = OSAllocatedUnfairLock(initialState: State(status: status, offers: offers))
  }

  public func update(_ change: @Sendable (inout State) -> Void) { box.withLock { change(&$0) } }
  public var calls: [String] { box.withLock { $0.calls } }
  public var offersAsked: Int { box.withLock { $0.offersAsked } }

  public func status() async -> SubscriptionStatus { box.withLock { $0.status } }
  /// A test's own stream; none changes anything until it yields.
  public let (changesStream, change) = AsyncStream<Void>.makeStream()
  public func changes() -> AsyncStream<Void> { changesStream }
  public func prepare() async { box.withLock { $0.calls.append("prepare") } }
  public func offers() async -> [SubscriptionOffer] {
    box.withLock {
      $0.offersAsked += 1
      return $0.offers
    }
  }

  public func purchase(offerId: String) async -> SubscriptionPurchaseResult {
    box.withLock {
      $0.calls.append("purchase:\(offerId)")
      return $0.purchaseResult
    }
  }

  public func restore() async -> SubscriptionRestoreResult {
    box.withLock {
      $0.calls.append("restore")
      if let restored = $0.restoredStatus { $0.status = restored }
      return $0.restoreResult
    }
  }

  public func manage() async { box.withLock { $0.calls.append("manage") } }
  public func redeemStoreCode() async {
    box.withLock {
      $0.calls.append("redeemStoreCode")
      if let redeemed = $0.storeCodeStatus { $0.status = redeemed }
    }
  }

  public func redeem(code: String, kind: PayCodeKind) async -> RedeemResult {
    box.withLock {
      $0.calls.append("redeem:\(kind.rawValue):\(code)")
      return $0.redeemResult
    }
  }
}
