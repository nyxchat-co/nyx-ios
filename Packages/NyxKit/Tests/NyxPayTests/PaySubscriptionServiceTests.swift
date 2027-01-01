import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxPay

/// The service over a scripted App Store and a real wallet.
@Suite(.timeLimit(.minutes(1)))
struct PaySubscriptionServiceTests {
  /// An App Store that answers from what a test sets.
  final class ScriptedBilling: StoreBilling {
    struct State: Sendable {
      var entitlement: StoreEntitlement?
      var purchaseResult = SubscriptionPurchaseResult.purchased
      var synced = 0
      var redemptions = 0
      var reachable = true
      var boughtFirstFamily = false
      var onTransaction: (@Sendable () async -> Void)?
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    func offers() async -> [SubscriptionOffer] {
      [SubscriptionOffer(id: "y", plan: .yearly, displayPrice: "€24.99", trialEligible: true)]
    }

    func purchase(productId: String, afterPurchase: @escaping @Sendable () async -> Void) async
      -> SubscriptionPurchaseResult
    {
      let result = state.withLock { $0.purchaseResult }
      if result == .purchased { await afterPurchase() }
      return result
    }

    func sync() async -> Bool {
      state.withLock {
        $0.synced += 1
        return $0.reachable
      }
    }
    func showManageSubscriptions() async {}
    func showOfferCodeRedemption() async { state.withLock { $0.redemptions += 1 } }
    func credentials() async -> [PayCredential] { [] }
    func familyCredential() async -> PayCredential? { nil }
    func boughtFirstFamily(since start: Date) async -> Bool {
      state.withLock { $0.boughtFirstFamily }
    }
    func entitlement() async -> StoreEntitlement? { state.withLock { $0.entitlement } }
    func lastBought() async -> SubscriptionPlan? { state.withLock { $0.entitlement?.plan } }

    func listen(onTransaction: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
      state.withLock { $0.onTransaction = onTransaction }
      return Task {}
    }
  }

  private static let december: Int64 = 1_796_860_800_000
  private static let issued = ScriptedRoute.Step.respond(200, #"{"response":"AAEC"}"#)

  private let wallet: PayTestDatabase
  private let preferences = InMemoryAutoDownloadPreferences()
  private let billing = ScriptedBilling()

  init() throws {
    wallet = try PayTestDatabase()
  }

  private func service(
    route: ScriptedRoute = ScriptedRoute([]), enforce: Bool = true, family: FamilySlots? = nil
  ) -> (PaySubscriptionService, PayEngine) {
    let issuer = PayIssuer(
      store: wallet.store,
      keys: FixedKeys(document: payKeysDocument(epochs: ["2026-12", "2027-01"])),
      blinding: FakeBlinding(), transport: PayIssueTransport(routes: { [route] }),
      sources: [FixedCredentials(PayCredential(kind: "apple", value: "JWS"))],
      preferences: preferences, nowMillis: { Self.december })
    let funder = PayFunder(
      store: wallet.store, client: ScriptedFundSender([]), routing: nil,
      currentEpoch: { PayEpoch(unixMillis: Self.december) })
    let session = MediatorSession(
      nonce: "n", features: [.pay],
      pay: .init(enforce: enforce, epoch: "2026-12", nextFrom: "2026-12-25"))
    let engine = PayEngine(
      store: wallet.store, issuer: issuer, session: { session },
      lapse: PayLapse(preferences: preferences),
      funder: funder, preferences: preferences, nowMillis: { Self.december }, sleep: { _ in })
    let keys = PayKeysProvider(
      store: PayKeysStore(preferences: preferences), fetch: { nil },
      nowMillis: { Self.december })
    let service = PaySubscriptionService(
      billing: billing, store: wallet.store, engine: engine, keys: keys,
      paidThrough: PayPaidThrough(preferences: preferences), family: family,
      nowMillis: { Self.december })
    return (service, engine)
  }

  @Test("a purchase asks the issuer at once and the status turns active")
  func purchaseResumes() async throws {
    let route = ScriptedRoute([Self.issued])
    let (service, _) = service(route: route)
    billing.state.withLock {
      $0.entitlement = StoreEntitlement(plan: .yearly, autoRenews: true)
    }

    let result = await service.purchase(offerId: "y")

    #expect(result == .purchased)
    #expect(route.requests.count == 1)
    let status = await service.status()
    #expect(status.tier == .active)
    #expect(status.plan == .yearly)
    #expect(status.tokensLeft == 2)
  }

  @Test("a restored Lifetime beside a renewing plan is said, and its code sheet is the store's")
  func lifetimeFromTheStore() async {
    let (service, _) = service()
    billing.state.withLock {
      $0.entitlement = StoreEntitlement(plan: .yearly, autoRenews: true, lifetimeBeside: true)
    }

    #expect(await service.restore() == .restored)
    #expect(await service.status().lifetimeBeside)

    await service.redeemStoreCode()
    #expect(billing.state.withLock { $0.redemptions } == 1)
  }

  @Test("only a first family plan bought here lets the first code be made unasked")
  func firstFamilyPurchase() async {
    let family = FamilySlots(
      store: wallet.store,
      transport: PayIssueTransport(routes: {
        [ScriptedRoute([.respond(200, #"{"slots":1}"#)])]
      }), familyCredential: { PayCredential(kind: "apple", value: "JWS") },
      preferences: InMemoryAutoDownloadPreferences(), newCode: { "code" })
    let (service, _) = service(
      route: ScriptedRoute([Self.issued, Self.issued]), family: family)

    _ = await service.purchase(offerId: "f")
    #expect(await family.add(confirmed: false) == .unconfirmed)

    billing.state.withLock { $0.boughtFirstFamily = true }
    _ = await service.purchase(offerId: "f")
    #expect(await family.add(confirmed: false) == .done(["code"]))
  }

  @Test("a purchase that waits for approval asks the issuer for nothing")
  func pendingAsksNothing() async {
    let route = ScriptedRoute([Self.issued])
    let (service, _) = service(route: route)
    billing.state.withLock { $0.purchaseResult = .pending }

    #expect(await service.purchase(offerId: "y") == .pending)
    #expect(route.requests.isEmpty)
  }

  @Test("a transaction the App Store delivers on its own calls resume")
  func updateResumes() async throws {
    let route = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#), Self.issued])
    let (service, engine) = service(route: route)
    await engine.sessionOpened()
    #expect(engine.isLapsed)

    var changes = service.changes().makeAsyncIterator()
    let deliver = try #require(billing.state.withLock { $0.onTransaction })
    await deliver()
    #expect(await changes.next() != nil)

    #expect(!engine.isLapsed)
    #expect(await service.status().tier == .active)
  }

  @Test("restore syncs the App Store, then asks the issuer again")
  func restoreSyncsThenResumes() async {
    let route = ScriptedRoute([Self.issued])
    let (service, _) = service(route: route)

    var changes = service.changes().makeAsyncIterator()

    _ = await service.restore()
    #expect(billing.state.withLock { $0.synced } == 1)

    // The answer does not wait for the issuer; the signal says when it has answered
    await changes.next()
    #expect(route.requests.count == 1)
  }

  @Test(
    "restore tells a plan found, none held, and an App Store out of reach apart",
    arguments: [
      (true, true, SubscriptionRestoreResult.restored),
      (true, false, .nothing),
      (false, false, .unreachable),
    ])
  func restoreResults(reachable: Bool, holds: Bool, expected: SubscriptionRestoreResult) async {
    let (service, _) = service(route: ScriptedRoute([Self.issued]))
    billing.state.withLock {
      $0.reachable = reachable
      $0.entitlement = holds ? StoreEntitlement(plan: .yearly, autoRenews: true) : nil
    }

    #expect(await service.restore() == expected)
  }

  @Test("a month the issuer signs no more of is told until a batch comes")
  func monthUsedUp() async {
    let route = ScriptedRoute([.respond(409, #"{"error":"already_issued"}"#), Self.issued])
    let (service, engine) = service(route: route)
    billing.state.withLock { $0.entitlement = StoreEntitlement(plan: .yearly, autoRenews: true) }

    await engine.sessionOpened()
    #expect(await service.status().monthUsedUpUntil == Date(timeIntervalSince1970: 1_798_761_600))

    #expect(await service.status().isMonthRemembered)

    await engine.resume()
    #expect(await service.status().monthUsedUpUntil == nil)
    #expect(await service.status().isMonthRemembered == false)
  }

  @Test("a batch a later session brings tells the open screens")
  func laterBatchSignals() async {
    let (service, engine) = service(route: ScriptedRoute([Self.issued]))
    var changes = service.changes().makeAsyncIterator()
    let told = OSAllocatedUnfairLock(initialState: false)
    let reader = Task {
      _ = await changes.next()
      told.withLock { $0 = true }
    }

    await engine.sessionOpened()

    for _ in 0..<1000 where !told.withLock({ $0 }) { await Task.yield() }
    #expect(told.withLock { $0 })
    reader.cancel()
  }

  @Test("a typed code answered already_issued tells the open screens")
  func usedUpCodeSignals() async {
    let route = ScriptedRoute([.respond(409, #"{"error":"already_issued"}"#)])
    let (service, _) = service(route: route)
    var changes = service.changes().makeAsyncIterator()
    let told = OSAllocatedUnfairLock(initialState: false)
    let reader = Task {
      _ = await changes.next()
      told.withLock { $0 = true }
    }

    #expect(await service.redeem(code: "FAM-1", kind: .family) == .alreadyIssued)

    for _ in 0..<1000 where !told.withLock({ $0 }) { await Task.yield() }
    #expect(told.withLock { $0 })
    reader.cancel()
  }

  @Test("payment counts as enforced until a session says otherwise")
  func enforcedFlag() async {
    let (service, engine) = service(route: ScriptedRoute([]), enforce: true)
    #expect(await service.status().enforced)

    await engine.sessionOpened()

    let status = await service.status()
    #expect(status.enforced)
    #expect(status.tier == .free)
    #expect(status.wantsOffer)
  }

  @Test("a session that says payment is off hides it")
  func notEnforced() async {
    let (service, engine) = service(route: ScriptedRoute([]), enforce: false)

    await engine.sessionOpened()

    #expect(await service.status().enforced == false)
  }

  @Test("a redeemed code makes the person an activation code holder")
  func redeem() async throws {
    let (service, _) = service(route: ScriptedRoute([Self.issued]))

    #expect(await service.redeem(code: "  Abc-123 ", kind: .activation) == .accepted)

    #expect(try await wallet.store.codes().map(\.value) == ["Abc-123"])
    #expect(await service.status().plan == .activation)
  }

  @Test("a code the issuer has not answered yet is not a subscription that ended")
  func codeWithoutBatch() async throws {
    let (service, _) = service(route: ScriptedRoute([]))
    try await wallet.store.addCode("FAM-1", kind: "family")

    #expect(await service.status().tier == .free)
  }

  @Test("a family code with a batch only for the previous month reads as ended")
  func codeWithPreviousBatch() async throws {
    let (service, _) = service(route: ScriptedRoute([]))
    try await wallet.store.addCode("FAM-1", kind: "family")
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2026-11", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2026-11", tokens: [payToken(9)])

    #expect(await service.status().tier == .ended)
  }

  @Test("a family code makes the person a family member, and a slot code alone makes nothing")
  func familyMember() async throws {
    let (service, _) = service(route: ScriptedRoute([Self.issued]))
    try await wallet.store.addCode("SLOT", kind: "slot")
    #expect(await service.status().tier == .free)
    #expect(await service.status().plan == nil)

    #expect(await service.redeem(code: "FAM-1", kind: .family) == .accepted)

    let status = await service.status()
    #expect(status.plan == .familyMember)
    #expect(status.tier == .active)
  }
}
