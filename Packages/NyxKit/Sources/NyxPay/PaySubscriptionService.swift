import Foundation
import NyxDomain
import NyxPersistence
import os

/// The subscription of the person: the App Store for what is sold and bought, the engine for the
/// issuer, the wallet for what is left.
///
/// One lives in each unlocked session, so nothing here reads the wallet before the PIN. It starts
/// listening for App Store transactions when it is made and stops when it goes.
public final class PaySubscriptionService: SubscriptionService {
  private let billing: any StoreBilling
  private let store: PayStore
  private let engine: PayEngine
  private let keys: PayKeysProvider
  private let paidThrough: PayPaidThrough
  private let family: FamilySlots?
  private let nowMillis: @Sendable () -> Int64
  private let listener: Task<Void, Never>
  private let signal: SubscriptionSignal

  init(
    billing: any StoreBilling, store: PayStore, engine: PayEngine, keys: PayKeysProvider,
    paidThrough: PayPaidThrough, family: FamilySlots? = nil,
    nowMillis: @escaping @Sendable () -> Int64
  ) {
    self.paidThrough = paidThrough
    self.family = family
    self.billing = billing
    self.store = store
    self.engine = engine
    self.keys = keys
    self.nowMillis = nowMillis
    let signal = SubscriptionSignal()
    self.signal = signal
    listener = billing.listen { [engine] in
      await engine.resume()
      signal.send()
    }
  }

  deinit {
    listener.cancel()
  }

  public func status() async -> SubscriptionStatus {
    let epoch = PayEpoch(unixMillis: nowMillis())
    let entitlement = await billing.entitlement()
    let codes = ((try? await store.codes()) ?? []).map(\.kind)
    let familyCodes = entitlement?.plan == .family ? await family?.list().count : nil
    return SubscriptionStatus.resolve(
      enforced: engine.isEnforced, lapsed: engine.isLapsed, plan: entitlement?.plan,
      hasActivation: codes.contains(PayCodeKind.activation.rawValue),
      hasFamilyCode: codes.contains(PayCodeKind.family.rawValue),
      hasLifetime: paidThrough.lifetimeOwner() != nil,
      hasBatch: ((try? await store.epochsWithBatch()) ?? []).contains(epoch.id),
      hadBatch: (try? await store.hasEverHeldBatch()) ?? false,
      autoRenews: entitlement?.autoRenews,
      tokensLeft: (try? await store.freshCount(epoch: epoch.id)) ?? 0,
      canBuy: await keys.holds(epoch: epoch.id), isLinked: await engine.isLinked,
      lastBought: await billing.lastBought(), billing: entitlement?.billing,
      storeExpiresAt: entitlement?.expiresAt,
      paidThrough: paidThrough.day(kind: PayCodeKind.activation.rawValue).flatMap(
        SubscriptionDates.parse),
      paymentIssue: entitlement?.paymentIssue ?? false,
      familyCodes: familyCodes,
      monthUsedUp: paidThrough.isUsedUp(epoch.id),
      now: Date(timeIntervalSince1970: Double(nowMillis()) / 1000))
  }

  public func changes() -> AsyncStream<Void> { signal.stream() }

  public func prepare() async {
    _ = try? await keys.document(forEpoch: PayEpoch(unixMillis: nowMillis()).id)
  }

  public func offers() async -> [SubscriptionOffer] {
    await billing.offers()
  }

  public func purchase(offerId: String) async -> SubscriptionPurchaseResult {
    let start = Date(timeIntervalSince1970: Double(nowMillis()) / 1000)
    let result = await billing.purchase(productId: offerId) { [engine, signal] in
      await engine.resume()
      signal.send()
    }
    if result == .purchased, await billing.boughtFirstFamily(since: start) { family?.boughtFirst() }
    return result
  }

  public func restore() async -> SubscriptionRestoreResult {
    let reached = await billing.sync()
    // The issuer may take minutes over Tor: the screen is told by the signal, not held for it
    Task { [engine, signal] in
      await engine.resume()
      signal.send()
    }
    if await billing.entitlement() != nil { return .restored }
    return reached ? .nothing : .unreachable
  }

  public func manage() async {
    await billing.showManageSubscriptions()
  }

  public func redeem(code: String, kind: PayCodeKind) async -> RedeemResult {
    let result = await engine.redeem(code: code, kind: kind)
    // The screen that took the code stays open, and the month now reads as used up
    if result == .alreadyIssued { signal.send() }
    return result
  }
}

/// Tells every screen that follows the subscription to read it again.
final class SubscriptionSignal: Sendable {
  private let readers = OSAllocatedUnfairLock(
    initialState: [UUID: AsyncStream<Void>.Continuation]())

  func stream() -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    readers.withLock { $0[id] = continuation }
    continuation.onTermination = { [weak self] _ in
      _ = self?.readers.withLock { $0.removeValue(forKey: id) }
    }
    return stream
  }

  func send() {
    for reader in readers.withLock({ Array($0.values) }) { reader.yield() }
  }
}
