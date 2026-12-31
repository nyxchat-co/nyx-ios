import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxPay

@Suite(.timeLimit(.minutes(1)))
struct PayIssuerTests {
  static let epoch = PayEpoch(id: "2026-12")!
  static let credential = PayCredential(kind: "code", value: "CODE-1")
  static let issued = ScriptedRoute.Step.respond(200, #"{"response":"AAEC"}"#)

  let wallet: PayTestDatabase
  let preferences = InMemoryAutoDownloadPreferences()

  init() throws {
    wallet = try PayTestDatabase()
  }

  private func issuer(
    _ route: ScriptedRoute, credentials: [PayCredential] = [Self.credential],
    keys: PayKeysDocument? = payKeysDocument(epochs: ["2026-12"]), blinding: FakeBlinding = .init()
  ) -> PayIssuer {
    PayIssuer(
      store: wallet.store, keys: FixedKeys(document: keys), blinding: blinding,
      transport: PayIssueTransport(routes: { [route] }),
      sources: [FixedCredentials(values: credentials)], preferences: preferences,
      nowMillis: { 1_796_000_000_000 })
  }

  @Test("an issued batch lands in the wallet and the request is forgotten")
  func issuedBatch() async throws {
    let route = ScriptedRoute([Self.issued])

    #expect(try await issuer(route).issue(epoch: Self.epoch) == .issued)

    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
    #expect(try await wallet.store.pending().isEmpty)
  }

  @Test("the request of a lost answer is sent again with the same bytes")
  func requestIsKept() async throws {
    let route = ScriptedRoute([.fail, Self.issued])
    let issuer = issuer(route)

    #expect(try await issuer.issue(epoch: Self.epoch) == .later)
    #expect(try await wallet.store.pending().count == 1)
    #expect(try await issuer.issue(epoch: Self.epoch) == .issued)

    #expect(route.requests.count == 2)
    #expect(route.requests[0].body == route.requests[1].body)
  }

  @Test("the day of a signed reply is kept, and an earlier one never replaces a later one")
  func paidThroughIsKept() async throws {
    let later = ScriptedRoute.Step.respond(200, #"{"response":"AAEC","paid_through":"2027-02-01"}"#)
    let earlier = ScriptedRoute.Step.respond(
      200, #"{"response":"AAEC","paid_through":"2027-01-01"}"#)
    let kept = PayPaidThrough(preferences: preferences)

    _ = try await issuer(ScriptedRoute([later])).issue(epoch: Self.epoch)
    #expect(kept.day(kind: "code") == "2027-02-01")
    _ = try await issuer(ScriptedRoute([earlier])).issue(epoch: Self.epoch)
    #expect(kept.day(kind: "code") == "2027-02-01")
  }

  @Test("a signed 9999-12-31 reply sets the lifetime owner and leaves the code day alone")
  func lifetimeOwnerIsSet() async throws {
    let reply = ScriptedRoute.Step.respond(200, #"{"response":"AAEC","paid_through":"9999-12-31"}"#)
    let kept = PayPaidThrough(preferences: preferences)

    _ = try await issuer(ScriptedRoute([reply])).issue(epoch: Self.epoch)

    #expect(kept.lifetimeOwner() == FamilySlots.hashHex("CODE-1"))
    #expect(kept.day(kind: "code") == nil)
  }

  @Test("a family code answered with 9999-12-31 is no lifetime and keeps its day out")
  func familyIsNoLifetime() async throws {
    let reply = ScriptedRoute.Step.respond(200, #"{"response":"AAEC","paid_through":"9999-12-31"}"#)
    let family = PayCredential(kind: "family", value: "FAM-1")

    _ = try await issuer(ScriptedRoute([reply]), credentials: [family]).issue(epoch: Self.epoch)

    #expect(PayPaidThrough(preferences: preferences).lifetimeOwner() == nil)
  }

  @Test("a lifetime day kept by an older build reads as no day")
  func oldLifetimeDayIsNoDate() {
    let kept = PayPaidThrough(preferences: preferences)
    kept.keep("9999-12-31", kind: "code")
    #expect(kept.day(kind: "code") == nil)
  }

  @Test(
    "not_entitled clears the lifetime owner for its own code and for no other",
    arguments: [("CODE-1", nil as String?), ("CODE-2", FamilySlots.hashHex("CODE-1"))])
  func lifetimeOwnerIsCleared(asked: String, remaining: String?) async throws {
    let kept = PayPaidThrough(preferences: preferences)
    kept.setLifetimeOwner(Self.credential)
    let route = ScriptedRoute([Self.lapsedAnswer])

    _ = try await issuer(route, credentials: [PayCredential(kind: "code", value: asked)])
      .issue(epoch: Self.epoch)

    #expect(kept.lifetimeOwner() == remaining)
  }

  @Test("a reply without a day, or one that did not unblind, keeps nothing")
  func noPaidThrough() async throws {
    struct Broken: Error {}
    _ = try await issuer(ScriptedRoute([Self.issued])).issue(epoch: Self.epoch)
    let dated = ScriptedRoute([.respond(200, #"{"response":"AAEC","paid_through":"2027-02-01"}"#)])
    _ = try await issuer(dated, blinding: FakeBlinding(failsFinalize: Broken()))
      .issue(epoch: Self.epoch)

    #expect(PayPaidThrough(preferences: preferences).day(kind: "code") == nil)
  }

  @Test("the request is the issue request")
  func requestTarget() async throws {
    let route = ScriptedRoute([Self.issued])

    _ = try await issuer(route).issue(epoch: Self.epoch)

    #expect(route.requests[0].endpoint == .issue)
  }

  @Test("not_entitled lapses and keeps the request")
  func notEntitled() async throws {
    let route = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#)])

    #expect(try await issuer(route).issue(epoch: Self.epoch) == .lapsed)
  }

  @Test("rate_limited asks the caller to wait a minute and keeps the request")
  func rateLimited() async throws {
    let limited = ScriptedRoute.Step.respond(429, #"{"error":"rate_limited"}"#)
    let route = ScriptedRoute([limited, Self.issued])
    let issuer = issuer(route)

    #expect(try await issuer.issue(epoch: Self.epoch) == .retry(afterSeconds: 60))
    #expect(try await issuer.issue(epoch: Self.epoch) == .issued)
    #expect(route.requests[0].body == route.requests[1].body)
  }

  @Test(
    "already_issued and bad_request drop the request",
    arguments: [
      (
        ScriptedRoute.Step.respond(409, #"{"error":"already_issued"}"#),
        PayIssuer.Outcome.alreadyIssued
      ),
      (.respond(400, #"{"error":"bad_request"}"#), .later),
    ])
  func requestRefused(step: ScriptedRoute.Step, outcome: PayIssuer.Outcome) async throws {
    #expect(try await issuer(ScriptedRoute([step])).issue(epoch: Self.epoch) == outcome)
    #expect(try await wallet.store.pending().isEmpty)
  }

  @Test("too_early keeps the request and says not yet")
  func tooEarly() async throws {
    let route = ScriptedRoute([.respond(425, #"{"error":"too_early"}"#)])

    #expect(try await issuer(route).issue(epoch: Self.epoch) == .notYet)
    #expect(try await wallet.store.pending().count == 1)
  }

  @Test("a response that does not unblind leaves the request for the next session")
  func badResponse() async throws {
    struct Broken: Error {}
    let route = ScriptedRoute([Self.issued])

    let outcome = try await issuer(route, blinding: FakeBlinding(failsFinalize: Broken()))
      .issue(epoch: Self.epoch)

    #expect(outcome == .later)
    #expect(try await wallet.store.pending().count == 1)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 0)
  }

  @Test("no credential sends nothing")
  func noCredential() async throws {
    let route = ScriptedRoute([])

    #expect(try await issuer(route, credentials: []).issue(epoch: Self.epoch) == .noCredential)
    #expect(route.requests.isEmpty)
  }
}

extension PayIssuerTests {
  static let apple = PayCredential(kind: "apple", value: "JWS-1")

  @Test("a lapsed StoreKit credential falls through to a valid activation code")
  func lapsedStoreKitFallsThroughToActivation() async throws {
    let route = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#), Self.issued])

    let outcome = try await issuer(route, credentials: [Self.apple, Self.credential])
      .issue(epoch: Self.epoch)

    #expect(outcome == .issued)
    #expect(route.requests.count == 2)
    #expect(try Self.blinded(route.requests[0]) != Self.blinded(route.requests[1]))
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  private static func blinded(_ request: PayHttpRequest) throws -> String? {
    let fields = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
    return fields?["request"] as? String
  }

  @Test("every credential lapsed is lapsed, and the request stays")
  func everyCredentialLapsed() async throws {
    let route = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#)])

    let outcome = try await issuer(route, credentials: [Self.apple]).issue(epoch: Self.epoch)

    #expect(outcome == .lapsed)
    #expect(try await wallet.store.pending().count == 1)
  }

  @Test("a refused store credential and the code after it are sent different bytes")
  func refusedThenValid() async throws {
    let route = ScriptedRoute([.respond(400, #"{"error":"bad_request"}"#), Self.issued])

    let outcome = try await issuer(route, credentials: [Self.apple, Self.credential])
      .issue(epoch: Self.epoch)

    #expect(outcome == .issued)
    #expect(try Self.blinded(route.requests[0]) != Self.blinded(route.requests[1]))
  }

  @Test("only blinds fresh over a request that was sent under another credential")
  func onlyBlindsFresh() async throws {
    let route = ScriptedRoute([.fail, Self.issued])

    let issuer = issuer(route, credentials: [Self.apple])

    #expect(try await issuer.issue(epoch: Self.epoch) == .later)
    let outcome = try await issuer.issue(epoch: Self.epoch, only: Self.credential)

    #expect(outcome == .issued)
    #expect(try Self.blinded(route.requests[0]) != Self.blinded(route.requests[1]))
  }

  @Test("a request with no owner counts as foreign")
  func ownerlessIsForeign() async throws {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2026-12", state: Data("old".utf8), request: Data("old".utf8)))
    let route = ScriptedRoute([Self.issued])

    _ = try await issuer(route).issue(epoch: Self.epoch)

    #expect(try Self.blinded(route.requests[0]) != Base64Url.encode(Data("old".utf8)))
    #expect(try await wallet.store.pending().isEmpty)
  }

  struct Staleness: Sendable, CustomTestStringConvertible {
    let name: String
    let credentials: [PayCredential]
    let asked: [String]
    var testDescription: String { name }
  }

  static let staleness = [
    Staleness(
      name: "a stale purchase is left out beside a code",
      credentials: [PayCredential(kind: "apple", value: "OLD", stale: true), credential],
      asked: ["CODE-1"]),
    Staleness(
      name: "a stale purchase alone is asked",
      credentials: [PayCredential(kind: "apple", value: "OLD", stale: true)], asked: ["OLD"]),
    Staleness(
      name: "a live purchase is asked beside a stale one",
      credentials: [PayCredential(kind: "apple", value: "OLD", stale: true), apple],
      asked: ["JWS-1"]),
  ]

  @Test("stale credentials are asked only when alone", arguments: staleness)
  func staleCredentials(_ scenario: Staleness) async throws {
    let refused = ScriptedRoute.Step.respond(400, #"{"error":"bad_request"}"#)
    let route = ScriptedRoute(Array(repeating: refused, count: 3))

    _ = try await issuer(route, credentials: scenario.credentials).issue(epoch: Self.epoch)

    let values = try route.requests.map { request -> String? in
      let fields = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
      return (fields?["credential"] as? [String: String])?["value"]
    }
    #expect(values == scenario.asked)
  }

  static let family = PayCredential(kind: "family", value: "FAM-1")
  static let tooEarly = ScriptedRoute.Step.respond(425, #"{"error":"too_early"}"#)
  static let lapsedAnswer = ScriptedRoute.Step.respond(403, #"{"error":"not_entitled"}"#)
  static let alreadyIssuedAnswer = ScriptedRoute.Step.respond(409, #"{"error":"already_issued"}"#)

  @Test("a family code that is too early does not hide a valid activation code")
  func tooEarlyBesideActivation() async throws {
    let route = ScriptedRoute([Self.tooEarly, Self.issued])

    let outcome = try await issuer(route, credentials: [Self.family, Self.credential])
      .issue(epoch: Self.epoch)

    #expect(outcome == .issued)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  struct Precedence: Sendable, CustomTestStringConvertible {
    let name: String
    let steps: [ScriptedRoute.Step]
    let outcome: PayIssuer.Outcome
    var testDescription: String { name }
  }

  static let precedences = [
    Precedence(
      name: "too_early beats lapsed", steps: [tooEarly, lapsedAnswer], outcome: .notYet),
    Precedence(
      name: "lapsed after too_early still says not yet", steps: [lapsedAnswer, tooEarly],
      outcome: .notYet),
    // The issuer checks what is paid before it says so: that credential is paid for the month
    Precedence(
      name: "already_issued beats lapsed", steps: [alreadyIssuedAnswer, lapsedAnswer],
      outcome: .alreadyIssued),
    Precedence(
      name: "already_issued after lapsed says so", steps: [lapsedAnswer, alreadyIssuedAnswer],
      outcome: .alreadyIssued),
    Precedence(
      name: "already_issued beats a refusal",
      steps: [.respond(400, #"{"error":"bad_request"}"#), alreadyIssuedAnswer],
      outcome: .alreadyIssued),
  ]

  @Test("the answers of several credentials come to one outcome", arguments: precedences)
  func precedence(_ scenario: Precedence) async throws {
    let route = ScriptedRoute(scenario.steps)

    let outcome = try await issuer(route, credentials: [Self.family, Self.credential])
      .issue(epoch: Self.epoch)

    #expect(outcome == scenario.outcome)
  }

  @Test("a tag left by another request never lets a pending request be reused")
  func tagIsBoundToTheRequest() async throws {
    let request = Data("held".utf8)
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2026-12", state: Data("held".utf8), request: request))
    try PayRequestOwner(preferences: preferences)
      .set(Self.credential, epoch: "2026-12", request: Data("another".utf8))
    let route = ScriptedRoute([Self.issued])

    _ = try await issuer(route).issue(epoch: Self.epoch)

    #expect(try Self.blinded(route.requests[0]) != Base64Url.encode(request))
  }

  @Test("the tag is cleared once the request is settled")
  func tagIsCleared() async throws {
    _ = try await issuer(ScriptedRoute([Self.issued])).issue(epoch: Self.epoch)

    #expect(try preferences.getString("pay_pending_owner_2026-12") == "")
  }

  @Test(
    "an activation code's request that got no answer is sent again before an expired family code")
  func ownerIsAskedFirst() async throws {
    let first = ScriptedRoute([.fail])
    _ = try await issuer(first, credentials: [Self.credential]).issue(epoch: Self.epoch)
    let second = ScriptedRoute([Self.issued])

    let outcome = try await issuer(second, credentials: [Self.family, Self.credential])
      .issue(epoch: Self.epoch)

    #expect(outcome == .issued)
    #expect(second.requests.count == 1)
    #expect(try Self.blinded(second.requests[0]) == Self.blinded(first.requests[0]))
  }

  @Test("store purchases are asked before codes")
  func storeFirst() async throws {
    let refused = ScriptedRoute.Step.respond(400, #"{"error":"bad_request"}"#)
    let route = ScriptedRoute([refused, refused])

    _ = try await issuer(route, credentials: [Self.family, Self.apple]).issue(epoch: Self.epoch)

    let values = try route.requests.map { request -> String? in
      let fields = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
      return (fields?["credential"] as? [String: String])?["value"]
    }
    #expect(values == ["JWS-1", "FAM-1"])
  }
}
