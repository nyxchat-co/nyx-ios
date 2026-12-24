import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxPay

@Suite(.timeLimit(.minutes(1)))
struct FamilySlotsTests {
  private static let ok = ScriptedRoute.Step.respond(200, #"{"slots":1}"#)

  private let wallet: PayTestDatabase
  private let route: ScriptedRoute
  private let credential = OSAllocatedUnfairLock<PayCredential?>(
    initialState: PayCredential(kind: "apple", value: "JWS"))
  private let preferences = InMemoryAutoDownloadPreferences()
  private let counter = OSAllocatedUnfairLock(initialState: 0)

  init() throws {
    wallet = try PayTestDatabase()
    route = ScriptedRoute([])
  }

  private func slots(
    _ steps: [ScriptedRoute.Step],
    slotCount: @escaping @Sendable (PayHttpRequest) -> ScriptedRoute.Step = { _ in .fail }
  ) -> (FamilySlots, ScriptedRoute) {
    let route = ScriptedRoute(steps, slotCount: slotCount)
    let slots = FamilySlots(
      store: wallet.store, transport: PayIssueTransport(routes: { [route] }),
      familyCredential: { [credential] in credential.withLock { $0 } }, preferences: preferences,
      newCode: { [counter] in
        let number = counter.withLock { value in
          value += 1
          return value - 1
        }
        return "code-\(number)"
      })
    return (slots, route)
  }

  private func sent(_ route: ScriptedRoute, _ index: Int = 0) throws -> [String: Any] {
    let body = try #require(route.requests[index].body)
    return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
  }

  @Test(
    "a new code is kept once the issuer took the set, and the body carries the apple credential and every hash"
  )
  func addKeepsAfterAcceptance() async throws {
    let (slots, route) = slots([Self.ok, Self.ok])

    #expect(await slots.add(confirmed: true) == .done(["code-0"]))
    #expect(await slots.add(confirmed: true) == .done(["code-0", "code-1"]))

    let second = try sent(route, 1)
    let credential = try #require(second["credential"] as? [String: String])
    #expect(credential == ["kind": "apple", "value": "JWS"])
    #expect(
      second["slots"] as? [String] == ["code-0", "code-1"].map(FamilySlots.hashHex))
    #expect(route.requests.allSatisfy { $0.endpoint == .familySlots })
  }

  @Test("the first code here is asked about, unless the issuer is known to hold none")
  func firstCodeIsAskedAbout() async throws {
    let (slots, route) = slots(Array(repeating: Self.ok, count: 4))
    #expect(await slots.add(confirmed: false) == .unconfirmed)
    #expect(route.requests.isEmpty)

    #expect(await slots.add(confirmed: true) == .done(["code-0"]))
    #expect(await slots.add(confirmed: false) == .done(["code-0", "code-1"]))

    // The codes were lost here, and the issuer still holds them
    try await wallet.store.dropCodes(kind: "slot")
    #expect(await slots.add(confirmed: false) == .unconfirmed)

    _ = await slots.reset()
    #expect(await slots.add(confirmed: false) == .done(["code-2"]))
  }

  @Test("the codes the issuer holds decide over what this phone remembers")
  func issuerDecides() async throws {
    let held = OSAllocatedUnfairLock(initialState: ["code-0", "of another phone"])
    let (slots, _) = slots(Array(repeating: Self.ok, count: 3)) { request in
      let known = String(decoding: request.body ?? Data(), as: UTF8.self)
      let others = held.withLock { $0 }.filter { !known.contains(FamilySlots.hashHex($0)) }
      return .respond(200, "{\"slots\":0,\"others\":\(others.count)}")
    }
    _ = await slots.add(confirmed: true)
    // An old phone, and another one made a code since
    #expect(await !slots.knowsAll())
    #expect(await slots.add(confirmed: false) == .unconfirmed)

    held.withLock { $0 = ["of another phone"] }
    #expect(
      await slots.add(confirmed: false) == .unconfirmed, "the same number, but not the same code")

    held.withLock { $0 = ["code-0"] }
    #expect(await slots.add(confirmed: false) == .done(["code-0", "code-1"]))

    // Lost here, and nothing to cancel
    try await wallet.store.dropCodes(kind: "slot")
    held.withLock { $0 = [] }
    #expect(await slots.add(confirmed: false) == .done(["code-2"]))
  }

  @Test("a count that does not come leaves the decision to what this phone remembers")
  func silentCount() async {
    let slots = FamilySlots(
      store: wallet.store, transport: PayIssueTransport(routes: { [SilentRoute()] }),
      familyCredential: { PayCredential(kind: "apple", value: "JWS") }, preferences: preferences,
      countWait: .milliseconds(1))
    slots.boughtFirst()

    #expect(await slots.knowsAll())
  }

  private struct SilentRoute: PayRoute {
    func send(_ request: PayHttpRequest) async throws -> PayHttpResponse {
      try await Task.sleep(for: .seconds(600))
      throw CancellationError()
    }
  }

  @Test("a restored list is not known to be whole until the issuer took a set from here")
  func restoredList() async throws {
    let (slots, route) = slots([Self.ok, Self.ok])
    try await wallet.store.addCode("restored", kind: "slot")
    slots.boughtFirst()

    #expect(await !slots.knowsAll())
    #expect(await slots.add(confirmed: false) == .unconfirmed)
    #expect(route.requests.isEmpty)

    _ = await slots.remove("restored")
    #expect(await slots.knowsAll())
    #expect(await slots.add(confirmed: false) == .done(["code-0"]))

    // A restore over a list the issuer took
    try await wallet.store.dropCodes(kind: "slot")
    try await wallet.store.addCode("from an older backup", kind: "slot")
    #expect(await !slots.knowsAll())
  }

  @Test("the hash is the lowercase hex of the SHA-256 of the code")
  func hashVector() {
    #expect(
      FamilySlots.hashHex("abc")
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  @Test("a made code is 22 characters of base64url")
  func randomCode() {
    let code = FamilySlots.randomCode()

    #expect(code.count == 22)
    #expect(code.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    #expect(FamilySlots.randomCode() != code)
  }

  @Test(
    "a set the issuer did not take keeps no code",
    arguments: [
      (ScriptedRoute.Step.respond(400, #"{"error":"bad_request"}"#), SlotsResult.rejected),
      (.fail, .failed),
      (.respond(403, #"{"error":"not_entitled"}"#), .noFamilyPurchase),
    ])
  func refusedKeepsNothing(step: ScriptedRoute.Step, result: SlotsResult) async throws {
    let (slots, _) = slots([step])

    #expect(await slots.add(confirmed: true) == result)
    #expect(try await wallet.store.slotCodes().isEmpty)
  }

  @Test("a refused removal keeps the code listed")
  func refusedRemovalKeepsTheCode() async throws {
    let (slots, _) = slots([Self.ok, .respond(400, #"{"error":"bad_request"}"#)])
    _ = await slots.add(confirmed: true)

    #expect(await slots.remove("code-0") == .rejected)

    #expect(await slots.list() == ["code-0"])
  }

  @Test("a reset sends an empty set, then drops the rows")
  func resetDropsRows() async throws {
    let (slots, route) = slots([Self.ok, Self.ok, Self.ok])
    _ = await slots.add(confirmed: true)
    _ = await slots.add(confirmed: true)

    #expect(await slots.reset() == .done([]))

    #expect(try sent(route, 2)["slots"] as? [String] == [])
    #expect(await slots.list().isEmpty)
  }

  @Test("a reset the issuer did not take keeps the rows")
  func failedResetKeepsRows() async throws {
    let (slots, _) = slots([Self.ok, .respond(400, #"{"error":"bad_request"}"#)])
    _ = await slots.add(confirmed: true)

    #expect(await slots.reset() == .rejected)

    #expect(await slots.list() == ["code-0"])
  }

  @Test("a reset drops only the slot rows, not a code redeemed here")
  func resetKeepsRedeemedCodes() async throws {
    try await wallet.store.addCode("FAM-1", kind: "family")
    let (slots, _) = slots([Self.ok, Self.ok])
    _ = await slots.add(confirmed: true)

    _ = await slots.reset()

    #expect(try await wallet.store.codes() == [PayCredential(kind: "family", value: "FAM-1")])
  }

  @Test("the fifth code is refused before anything is sent")
  func fifthRefused() async {
    let (slots, route) = slots(Array(repeating: Self.ok, count: 4))
    for _ in 0..<FamilyPlan.maxCodes { _ = await slots.add(confirmed: true) }

    #expect(await slots.add(confirmed: true) == .full)
    #expect(route.requests.count == FamilyPlan.maxCodes)
  }

  @Test("removing a code sends the set without it")
  func removeSendsTheRest() async throws {
    let (slots, route) = slots([Self.ok, Self.ok, Self.ok])
    _ = await slots.add(confirmed: true)
    _ = await slots.add(confirmed: true)

    #expect(await slots.remove("code-0") == .done(["code-1"]))

    #expect(try sent(route, 2)["slots"] as? [String] == [FamilySlots.hashHex("code-1")])
    #expect(await slots.list() == ["code-1"])
  }

  @Test("with no family entitlement nothing is sent")
  func noEntitlement() async {
    credential.withLock { $0 = nil }
    let (slots, route) = slots([Self.ok])

    #expect(await slots.add(confirmed: true) == .noFamilyPurchase)
    #expect(route.requests.isEmpty)
  }
}
