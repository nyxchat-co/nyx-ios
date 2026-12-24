import Foundation
import NyxDomain
import NyxNetwork
import NyxOnion
import NyxProtocol
import NyxTestSupport
import NyxTor
import Testing
import os

@testable import NyxPay

struct PayIssueTransportTests {
  static let request = PayHttpRequest(endpoint: .issue, body: nil)

  @Test("the first route that reaches the issuer ends the walk, whatever the issuer says")
  func firstAnswerWins() async throws {
    let first = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#)])
    let second = ScriptedRoute([])

    let reply = try await PayIssueTransport(routes: { [first, second] }).issue(Self.request)

    #expect(reply == .notEntitled)
    #expect(second.requests.isEmpty)
  }

  @Test("a route that fails or answers with a proxy's page hands over to the next")
  func fallsThrough() async throws {
    let broken = ScriptedRoute([.fail])
    let proxy = ScriptedRoute([.respond(502, "<html>")])
    let good = ScriptedRoute([.respond(200, #"{"response":"AAEC"}"#)])

    let reply = try await PayIssueTransport(routes: { [broken, proxy, good] }).issue(Self.request)

    #expect(reply == .issued(Data([0, 1, 2]), paidThrough: nil))
  }

  private struct HangingRoute: PayRoute {
    func send(_ request: PayHttpRequest) async throws -> PayHttpResponse {
      try await Task.sleep(for: .seconds(600))
      return PayHttpResponse(status: 200, body: Data())
    }
  }

  @Test("the keys document comes from the next route when the first is slow")
  func keysDoNotWaitForASlowRoute() async throws {
    let second = ScriptedRoute([.respond(200, "keys")])
    let keys = try await PayIssueTransport(routes: { [HangingRoute(), second] })
      .keys(head: .milliseconds(10))
    #expect(keys == Data("keys".utf8))

    let none = try await PayIssueTransport(
      routes: { [ScriptedRoute([.respond(502, "")]), ScriptedRoute([.fail])] }
    ).keys(head: .milliseconds(1))
    #expect(none == nil)
  }

  @Test("the family slots go to the issuer by POST on both routes")
  func familySlotsPaths() {
    #expect(TorPayRoute.path(of: .familySlots) == "/pay/v1/family/slots")
    #expect(PayHttpRequest(endpoint: .familySlots, body: nil).method == "POST")
    #expect(
      ClearnetPayRoute.url(
        of: .familySlots, mediatorOrigin: "https://m.example", issuerOrigin: "https://i.example")?
        .absoluteString == "https://i.example/v1/family/slots")
    #expect(
      ClearnetPayRoute.url(of: .familySlots, mediatorOrigin: "https://m.example", issuerOrigin: nil)
        == nil)
  }

  @Test(
    "the issuer's answer to the slots is mapped, and anything else tries the next route",
    arguments: [
      (200, "{}", SlotsReply.ok), (403, #"{"error":"not_entitled"}"#, .notEntitled),
      (400, #"{"error":"bad_request"}"#, .rejected), (400, "<html>", .unreachable),
      (403, #"{"error":"rate_limited"}"#, .unreachable), (502, "{}", .unreachable),
      (429, "{}", .unreachable),
    ])
  func familySlotsReply(status: Int, body: String, reply: SlotsReply) async throws {
    let first = ScriptedRoute([.respond(status, body)])
    let second = ScriptedRoute([.fail])

    let answer = try await PayIssueTransport(routes: { [first, second] }).familySlots(Data())

    #expect(answer == reply)
    #expect(second.requests.isEmpty == (reply != .unreachable))
  }

  @Test("the slot count is asked with the hashes this phone knows, on both routes")
  func slotCountRequest() throws {
    #expect(TorPayRoute.path(of: .familySlotCount) == "/pay/v1/family/slots/count")
    #expect(PayHttpRequest(endpoint: .familySlotCount, body: nil).method == "POST")
    #expect(
      ClearnetPayRoute.url(
        of: .familySlotCount, mediatorOrigin: nil, issuerOrigin: "https://i.example")?
        .absoluteString == "https://i.example/v1/family/slots/count")
    let body = try FamilySlots.body(
      credential: PayCredential(kind: "apple", value: "JWS"), codes: ["abc"])
    #expect(
      String(decoding: body, as: UTF8.self)
        == #"{"credential":{"kind":"apple","value":"JWS"},"slots":["ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"]}"#
    )
  }

  @Test(
    "only a 200 with the others is a slot count, and only a dead route tries the next",
    arguments: [
      (ScriptedRoute.Step.respond(200, #"{"slots":3,"others":2}"#), Int?.some(2)),
      (.respond(404, ""), nil),
      (.respond(400, #"{"error":"bad_request"}"#), nil),
      (.respond(403, #"{"error":"not_entitled"}"#), nil),
      (.respond(429, #"{"error":"rate_limited"}"#), nil),
      (.respond(503, #"{"error":"unavailable"}"#), nil), (.respond(200, "<html>"), nil),
      (.respond(200, #"{"slots":3}"#), nil),
      (.fail, 1),
    ])
  func slotCountReply(step: ScriptedRoute.Step, count: Int?) async throws {
    let routes = [
      ScriptedRoute([], slotCount: { _ in step }),
      ScriptedRoute([], slotCount: { _ in .respond(200, #"{"slots":1,"others":1}"#) }),
    ]

    #expect(try await PayIssueTransport(routes: { routes }).otherFamilySlots(Data()) == count)
  }

  @Test("no route is unavailable")
  func noRoute() async throws {
    let reply = try await PayIssueTransport(routes: { [ScriptedRoute([.fail])] }).issue(
      Self.request)

    #expect(reply == .unavailable)
  }

  @Test("the pay route starts Tor once, with the person's bridge choice and its own hold")
  func startsTorWithTheChoice() async throws {
    let tor = FakePayTor()
    let choice = TorBridgeChoice()
    let route = TorPayRoute(
      tor: tor, torHttp: TorHttp(ports: NoPorts(), onionHosts: .none), choice: { choice },
      onionHost: "x.onion", memory: nil)

    await #expect(throws: (any Error).self) { try await route.send(Self.request) }

    #expect(tor.starts == [choice])
    #expect(tor.releases == 1)
  }
}

struct TorPayRouteWaitTests {
  private let preferences = InMemoryAutoDownloadPreferences()
  private static let keptMark = [TorFailureMemory.key: "999"]

  private func route(wait: Duration, torOnly: Bool = false, now: Int64 = 1000) -> TorPayRoute {
    TorPayRoute(
      tor: FakePayTor(comesUp: false), torHttp: TorHttp(ports: NoPorts(), onionHosts: .none),
      choice: { TorBridgeChoice() }, onionHost: "x.onion",
      memory: TorFailureMemory(
        preferences: preferences, gate: ClearnetGate(torRoute: { torOnly }), nowMillis: { now }),
      firstWait: .milliseconds(10), readyWait: wait)
  }

  private func fails(_ route: TorPayRoute, _ endpoint: PayEndpoint = .issue) async {
    await #expect(throws: PayRouteError.torNotReady) {
      try await route.send(PayHttpRequest(endpoint: endpoint, body: nil))
    }
  }

  @Test(
    "a Tor that did not come up is noted once the first wait is over, and the next request does not wait",
    .timeLimit(.minutes(1)))
  func remembersAFailedTor() async throws {
    await fails(route(wait: .milliseconds(20)), .keys)
    #expect(preferences.values.isEmpty)

    let short = Task { [route = route(wait: .seconds(600))] in
      try await route.send(PayHttpRequest(endpoint: .issue, body: nil))
    }
    while preferences.values.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    short.cancel()
    _ = try? await short.value

    await fails(route(wait: .seconds(600), now: 2000))
    #expect(preferences.values == [TorFailureMemory.key: "1000"])

    // A day later Tor gets its full wait again, and the note is of that failure
    let later = 1000 + TorFailureMemory.keepMillis
    await fails(route(wait: .milliseconds(20), now: later))
    #expect(preferences.values == [TorFailureMemory.key: String(later)])
  }

  @Test("with every chat over Tor the wait stays whole and nothing goes to the plain network")
  func neverHurriesAtTheTorLevels() async throws {
    preferences.values = Self.keptMark
    let plain = ClearnetPayRoute(
      session: .shared, gate: ClearnetGate(torRoute: { true }),
      mediator: MediatorOriginConfig(origin: "https://m.invalid"),
      issuerOrigin: "https://i.invalid")
    let start = ContinuousClock.now

    await fails(route(wait: .milliseconds(200), torOnly: true))

    #expect(ContinuousClock.now - start >= .milliseconds(200))
    #expect(preferences.values == Self.keptMark)
    await #expect(throws: ClearnetRefusedError.self) {
      try await plain.send(PayHttpRequest(endpoint: .issue, body: nil))
    }
  }
}

/// A Tor controller that records what the pay route asks of it.
final class FakePayTor: PayTor {
  private let state = OSAllocatedUnfairLock(
    initialState: (starts: [TorBridgeChoice](), releases: 0))

  private let comesUp: Bool

  init(comesUp: Bool = true) { self.comesUp = comesUp }

  var starts: [TorBridgeChoice] { state.withLock { $0.starts } }
  var releases: Int { state.withLock { $0.releases } }
  var status: TorStatus { .ready }

  func statusUpdates() -> AsyncStream<TorStatus> {
    AsyncStream { [comesUp] continuation in
      guard comesUp else { return }
      continuation.yield(.ready)
      continuation.finish()
    }
  }

  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  {
    let choice = try await choice()
    state.withLock { $0.starts.append(choice) }
    return .ready
  }

  func release(_ hold: TorHold) async { state.withLock { $0.releases += 1 } }
}

/// Ports that never open: the route under test fails at the connection, after Tor's handling.
struct NoPorts: TorPorts {
  func openPort(isolationKey: String) async throws -> TorPort { throw TorNotRunningError() }
  func closePort(isolationKey: String) {}
  func isCurrent(_ port: TorPort) -> Bool { false }
  func socksLogin(_ port: TorPort) throws -> TorSocksLogin { throw TorNotRunningError() }
}
