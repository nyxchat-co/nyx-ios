import Foundation
import NyxDomain
import Testing

@testable import NyxPay

struct StoreCredentialsTests {
  private static func entry(
    _ id: String = StoreProducts.yearly, jws: String? = "JWS", revoked: Bool = false,
    expires: TimeInterval = 100
  ) -> StoreEntry {
    StoreEntry(
      productId: id, jws: jws, revoked: revoked, expiresAt: Date(timeIntervalSince1970: expires))
  }

  @Test("a verified entitlement of ours is an apple credential")
  func verified() {
    let credentials = StoreCredentials.of(current: [Self.entry()], latest: [])

    #expect(credentials == [PayCredential(kind: "apple", value: "JWS")])
  }

  @Test(
    "an unverified, foreign or revoked entitlement is no credential",
    arguments: [
      StoreCredentialsTests.entry(jws: nil),
      StoreCredentialsTests.entry("com.example.other"),
      StoreCredentialsTests.entry(revoked: true),
    ])
  func notACredential(entry: StoreEntry) {
    #expect(StoreCredentials.of(current: [entry], latest: []).isEmpty)
  }

  @Test("the entitlement that ends last comes first")
  func newestFirst() {
    let credentials = StoreCredentials.of(
      current: [
        Self.entry(StoreProducts.monthly, jws: "A", expires: 10),
        Self.entry(StoreProducts.family, jws: "B", expires: 90),
      ], latest: [])

    #expect(credentials.map(\.value) == ["B", "A"])
  }

  @Test("with nothing current, the latest transaction is a stale credential")
  func expiredFallsBackToLatest() {
    let credentials = StoreCredentials.of(
      current: [], latest: [Self.entry(jws: "OLD", revoked: true)])

    #expect(credentials == [PayCredential(kind: "apple", value: "OLD", stale: true)])
  }

  @Test("a live entitlement hides the latest transactions")
  func liveHidesLatest() {
    let credentials = StoreCredentials.of(
      current: [Self.entry(jws: "LIVE")], latest: [Self.entry(jws: "OLD")])

    #expect(credentials.map(\.value) == ["LIVE"])
    #expect(credentials.allSatisfy { !$0.stale })
  }

  @Test("the family credential is the verified, unrevoked family entry that ends last")
  func familyCredential() {
    let current = [
      Self.entry(StoreProducts.yearly, jws: "YEARLY", expires: 500),
      Self.entry(StoreProducts.family, jws: "OLD", expires: 10),
      Self.entry(StoreProducts.family, jws: "NEW", expires: 90),
    ]

    #expect(StoreCredentials.family(current: current) == PayCredential(kind: "apple", value: "NEW"))
  }

  @Test(
    "no other entry is a family credential",
    arguments: [
      StoreCredentialsTests.entry(StoreProducts.family, jws: nil),
      StoreCredentialsTests.entry(StoreProducts.family, revoked: true),
      StoreCredentialsTests.entry(StoreProducts.yearly),
      StoreCredentialsTests.entry(StoreProducts.monthly),
    ])
  func notFamily(entry: StoreEntry) {
    #expect(StoreCredentials.family(current: [entry]) == nil)
  }

  @Test("Lifetime pays and comes first, and is on no list of plans on sale")
  func lifetimeFirst() {
    let lifetime = StoreEntry(
      productId: StoreProducts.lifetime, jws: "FOREVER", revoked: false, expiresAt: nil)

    let credentials = StoreCredentials.of(current: [Self.entry(), lifetime], latest: [])

    #expect(credentials.map(\.value) == ["FOREVER", "JWS"])
    #expect(!StoreProducts.all.contains(StoreProducts.lifetime))
    #expect(StoreProducts.entitling.contains(StoreProducts.lifetime))
  }

  @Test("a refunded Lifetime is a stale credential, for the issuer to say it ended")
  func refundedLifetime() {
    let credentials = StoreCredentials.of(
      current: [], latest: [Self.entry(StoreProducts.lifetime, jws: "OLD", revoked: true)])

    #expect(credentials == [PayCredential(kind: "apple", value: "OLD", stale: true)])
  }

  @Test("a plan that renews is shown with Lifetime beside it; otherwise Lifetime is shown")
  func shownWithLifetime() {
    let renewing = StoreEntitlement(plan: .yearly, autoRenews: true)
    let cancelled = StoreEntitlement(plan: .yearly, autoRenews: false)
    let lifetime = StoreEntitlement(plan: .lifetime, autoRenews: nil)
    var beside = renewing
    beside.lifetimeBeside = true

    func shown(_ plan: StoreEntitlement?, _ holds: Bool = true) -> StoreEntitlement? {
      StoreEntitlements.shown(subscription: plan, holdsLifetime: holds)
    }
    #expect(shown(nil) == lifetime)
    #expect(shown(renewing) == beside)
    #expect(shown(cancelled) == lifetime)
    #expect(shown(cancelled, false) == cancelled)
  }

  @Test("the credential never prints its proof")
  func descriptionHidesProof() {
    #expect(!"\(PayCredential(kind: "apple", value: "SECRET-JWS"))".contains("SECRET"))
  }
}
