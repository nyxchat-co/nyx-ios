import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxPay

/// The engine over a real wallet, a scripted issuer route and a scripted `fund` sender: when it
/// asks for a batch and how long it waits first, what each answer of the issuer comes to, and the
/// renewal of the marks at the month's turn.
@Suite(.timeLimit(.minutes(1)))
struct PayEngineTests {
  static let december = Int64(1_796_860_800_000)
  static let afterNextOpens = Int64(1_798_243_200_000)
  static let renewalWait = Int64(3_600_000)
  static let issued = ScriptedRoute.Step.respond(200, #"{"response":"AAEC"}"#)
  static let tooEarly = ScriptedRoute.Step.respond(425, #"{"error":"too_early"}"#)
  static let mark = PayMark(did: "did:peer:2.EzPeer", kind: .in)

  struct Scenario: Sendable, CustomTestStringConvertible {
    let name: String
    let hadBatch: Bool
    let steps: [ScriptedRoute.Step]
    let firstWaitMillis: Int64
    let tokens: Int
    let pending: Int
    let lapsed: Bool
    var testDescription: String { name }
  }

  static let scenarios = [
    Scenario(
      name: "a first activation asks at once", hadBatch: false, steps: [issued],
      firstWaitMillis: 0, tokens: 2, pending: 0, lapsed: false),
    Scenario(
      name: "a renewal asks at once for a month that has started", hadBatch: true, steps: [issued],
      firstWaitMillis: 0, tokens: 2, pending: 0, lapsed: false),
    Scenario(
      name: "already_issued forgets the request", hadBatch: false,
      steps: [.respond(409, #"{"error":"already_issued"}"#)], firstWaitMillis: 0, tokens: 0,
      pending: 0, lapsed: false),
    Scenario(
      name: "rate_limited asks again after a minute", hadBatch: false,
      steps: [.respond(429, #"{"error":"rate_limited"}"#), issued], firstWaitMillis: 0,
      tokens: 2, pending: 0, lapsed: false),
    Scenario(
      name: "too_early keeps the request and sets no lapse", hadBatch: false,
      steps: [tooEarly], firstWaitMillis: 0, tokens: 0, pending: 1, lapsed: false),
    Scenario(
      name: "not_entitled sets the lapse flag and keeps the request", hadBatch: false,
      steps: [.respond(403, #"{"error":"not_entitled"}"#)], firstWaitMillis: 0, tokens: 0,
      pending: 1, lapsed: true),
  ]

  let wallet: PayTestDatabase
  let sleeps = SleepLog()
  let preferences = InMemoryAutoDownloadPreferences()

  init() throws {
    wallet = try PayTestDatabase()
  }

  private func engine(
    route: ScriptedRoute, sender: ScriptedFundSender = ScriptedFundSender([]),
    now: Int64 = december, jitter: (@Sendable (ClosedRange<Int64>) -> Int64)? = nil,
    routing: PayMailboxRouting? = nil, renewal: PayMailboxRenewal? = nil,
    chats: [PayActiveChat] = [PayActiveChat(own: mark.did, peers: [])], hasSession: Bool = true,
    sleep: (@Sendable (Duration) async throws -> Void)? = nil,
    batch: Int = 2, clock: (@Sendable () -> Int64)? = nil, hasKeys: Bool = true
  ) -> (PayEngine, PayLapse) {
    let clock = clock ?? { now }
    let lapse = PayLapse(preferences: preferences)
    let issuer = PayIssuer(
      store: wallet.store,
      keys: FixedKeys(document: hasKeys ? payKeysDocument(epochs: ["2026-12", "2027-01"]) : nil),
      blinding: FakeBlinding(batch: batch), transport: PayIssueTransport(routes: { [route] }),
      sources: [FixedCredentials(PayCredential(kind: "code", value: "CODE-1"))],
      preferences: preferences, nowMillis: clock)
    let funder = PayFunder(
      store: wallet.store, client: sender, routing: routing,
      currentEpoch: { PayEpoch(unixMillis: clock()) })
    let session = MediatorSession(
      nonce: "n", features: [.pay],
      pay: .init(enforce: true, epoch: "2026-12", nextFrom: "2026-12-25"))
    let engine = PayEngine(
      store: wallet.store, issuer: issuer, session: { hasSession ? session : nil }, lapse: lapse,
      funder: funder,
      preferences: preferences, nowMillis: clock,
      sleep: sleep ?? { [sleeps] in await sleeps.record($0) },
      jitter: jitter ?? { _ in Self.renewalWait }, renewal: renewal, chats: { _ in chats })
    return (engine, lapse)
  }

  private func holdOldBatch() async throws {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2026-11", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2026-11", tokens: [payToken(9)])
  }

  @Test("the engine's pass for each answer of the issuer", arguments: scenarios)
  func pass(_ scenario: Scenario) async throws {
    if scenario.hadBatch { try await holdOldBatch() }
    let route = ScriptedRoute(scenario.steps)
    let (engine, lapse) = engine(route: route)

    await engine.sessionOpened()

    #expect(await sleeps.values.first == .milliseconds(scenario.firstWaitMillis))
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == scenario.tokens)
    #expect(try await wallet.store.pending().count == scenario.pending)
    #expect(lapse.isLapsed == scenario.lapsed)
    if scenario.name.hasPrefix("rate_limited") {
      #expect(await sleeps.values.contains(.seconds(60)))
    }
  }

  @Test("a held epoch is waited out for 6 to 12 hours in the next pass")
  func tooEarlyHoldsTheEpoch() async throws {
    let route = ScriptedRoute([Self.tooEarly, Self.issued])
    let (engine, lapse) = engine(route: route)

    await engine.sessionOpened()
    await engine.sessionOpened()

    let held = Int64(6 * 3_600_000) + Self.renewalWait
    #expect(await sleeps.values == [.milliseconds(0), .milliseconds(held)])
    #expect(!lapse.isLapsed)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  @Test("immediate asks for a held epoch without waiting")
  func immediateSkipsTheHold() async throws {
    let route = ScriptedRoute([Self.tooEarly, Self.issued])
    let (engine, _) = engine(route: route)
    await engine.sessionOpened()

    await engine.sessionOpened(immediate: true)

    #expect(await sleeps.values == [.milliseconds(0)])
    #expect(route.requests.count == 2)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  @Test("an accepted batch, then too_early for the next month, lapses nothing")
  func nextMonthTooEarly() async throws {
    let route = ScriptedRoute([Self.issued, Self.tooEarly])
    let (engine, lapse) = engine(route: route, now: Self.afterNextOpens)

    await engine.sessionOpened()

    #expect(!lapse.isLapsed)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
    #expect(try await wallet.store.pending().map(\.epoch) == ["2027-01"])
  }

  @Test("next month refused early: no lapse, never asked or waited for again before it starts")
  func nextMonthNotEntitled() async throws {
    let notEntitled = ScriptedRoute.Step.respond(403, #"{"error":"not_entitled"}"#)
    let route = ScriptedRoute([Self.issued, notEntitled])
    let (engine, lapse) = engine(route: route, now: Self.afterNextOpens)

    await engine.sessionOpened()
    await engine.sessionOpened()
    await engine.sessionOpened()

    #expect(!lapse.isLapsed)
    #expect(route.requests.count == 2)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
    #expect(await sleeps.values.allSatisfy { $0 <= .milliseconds(Self.renewalWait) })
  }

  @Test("the early batch of the next month waits, one whose month has started does not")
  func spreadIsForTheEarlyBatch() async throws {
    try await holdOldBatch()
    let (early, _) = engine(
      route: ScriptedRoute([Self.issued, Self.tooEarly]), now: Self.afterNextOpens)
    await early.sessionOpened()
    #expect(await sleeps.values.prefix(2) == [.milliseconds(0), .milliseconds(Self.renewalWait)])

    // What was drawn for January is not waited for once January is here
    let wait = PayNotBefore(preferences: preferences)
      .waitMillis(key: "2027-01", delayMillis: 0, now: Self.afterNextOpens)
    #expect(wait > 0, "the too_early hold stays")
    PayNotBefore(preferences: preferences).clear(key: "2027-01")
    _ = PayNotBefore(preferences: preferences).waitMillis(key: "2027-01", delayMillis: 9, now: 0)
    #expect(
      PayNotBefore(preferences: preferences).waitMillis(key: "2027-01", delayMillis: 0, now: 0) == 0
    )
  }

  @Test("a batch marks the chats an hour or more after it arrives")
  func batchThenMarks() async throws {
    let now = OSAllocatedUnfairLock(initialState: Self.december)
    let sender = ScriptedFundSender([.answers([.ok, .ok])])
    let (engine, _) = engine(
      route: ScriptedRoute([Self.issued]), sender: sender, jitter: { $0.lowerBound },
      chats: [PayActiveChat(own: "own", peers: ["peer"])],
      sleep: { duration in now.withLock { $0 += duration.wholeMilliseconds } },
      batch: 40, clock: { now.withLock { $0 } })

    await engine.resume()
    await waitUntil { sender.sent.count == 1 }

    #expect(sender.sent.map { $0.map(\.did) } == [["own", "peer"]])
    #expect(now.withLock { $0 } - Self.december == PayMarkHold.shortest)
  }

  @Test("a code redeemed during a pass leaves one batch")
  func redeemDuringPass() async throws {
    let route = ScriptedRoute([Self.issued, .respond(409, #"{"error":"already_issued"}"#)])
    let (engine, _) = engine(route: route)

    async let pass: Void = engine.sessionOpened()
    async let redeemed = engine.redeem(code: "CODE-1", kind: .activation)
    _ = await (pass, redeemed)

    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  @Test("a code typed while a pass waits out a rate limit is not held up by it")
  func redeemDuringRateLimitWait() async throws {
    let limited = ScriptedRoute.Step.respond(429, #"{"error":"rate_limited"}"#)
    let route = ScriptedRoute([limited, Self.issued])
    let gate = SleepGate()
    let (engine, _) = engine(route: route, sleep: { _ in await gate.sleep() })

    let pass = Task { await engine.sessionOpened(immediate: true) }
    await gate.waitUntilSleeping()
    let result = await engine.redeem(code: "CODE-1", kind: .activation)
    await gate.open()
    await pass.value

    #expect(result == .accepted)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  @Test("a rate limit is waited out twice, then the pass gives up for the session")
  func rateLimitGivesUp() async throws {
    let limited = ScriptedRoute.Step.respond(429, #"{"error":"rate_limited"}"#)
    let route = ScriptedRoute([limited, limited, limited, Self.issued])
    let (engine, _) = engine(route: route)

    await engine.sessionOpened(immediate: true)

    #expect(route.requests.count == 3)
    #expect(await sleeps.values == [.seconds(60), .seconds(60)])
  }

  @Test("a lapsed wallet asks for nothing until a code is redeemed")
  func lapsedStops() async throws {
    let route = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#), Self.issued])
    let (engine, _) = engine(route: route)
    await engine.sessionOpened()
    await engine.sessionOpened()
    #expect(route.requests.count == 1)

    #expect(await engine.redeem(code: "NEW-CODE", kind: .activation) == .accepted)

    #expect(route.requests.count == 2)
    #expect(!engine.isLapsed)
  }

  struct Redeeming: Sendable, CustomTestStringConvertible {
    let name: String
    let kind: PayCodeKind
    let typed: String
    let steps: [ScriptedRoute.Step]
    let lapsedBefore: Bool
    let result: RedeemResult
    let kept: Bool
    let lapsedAfter: Bool
    var testDescription: String { name }
  }

  static let redeemings = [
    Redeeming(
      name: "an accepted family code clears the lapse", kind: .family, typed: " FAM-1 ",
      steps: [issued], lapsedBefore: true, result: .accepted, kept: true, lapsedAfter: false),
    Redeeming(
      name: "an accepted activation code is kept", kind: .activation, typed: "ACTIVATION",
      steps: [issued], lapsedBefore: false, result: .accepted, kept: true, lapsedAfter: false),
    Redeeming(
      name: "a refused code is dropped and a lapse stays", kind: .family, typed: "FAM-1",
      steps: [.respond(403, #"{"error":"not_entitled"}"#)], lapsedBefore: true,
      result: .refused, kept: false, lapsedAfter: true),
    Redeeming(
      name: "a refused code leaves a clear flag clear", kind: .family, typed: "FAM-1",
      steps: [.respond(403, #"{"error":"not_entitled"}"#)], lapsedBefore: false,
      result: .refused, kept: false, lapsedAfter: false),
    Redeeming(
      name: "too_early keeps the code and clears the lapse", kind: .family, typed: "FAM-1",
      steps: [tooEarly], lapsedBefore: true, result: .notYet, kept: true, lapsedAfter: false),
    Redeeming(
      name: "already_issued keeps the code and says so", kind: .family, typed: "FAM-1",
      steps: [.respond(409, #"{"error":"already_issued"}"#)], lapsedBefore: false,
      result: .alreadyIssued, kept: true, lapsedAfter: false),
    Redeeming(
      name: "already_issued is paid for, so it lifts a lapse", kind: .family, typed: "FAM-1",
      steps: [.respond(409, #"{"error":"already_issued"}"#)], lapsedBefore: true,
      result: .alreadyIssued, kept: true, lapsedAfter: false),
    Redeeming(
      name: "an unreachable issuer keeps the code", kind: .family, typed: "FAM-1",
      steps: [.fail], lapsedBefore: false, result: .unknown, kept: true, lapsedAfter: false),
    Redeeming(
      name: "an unreachable issuer lifts a lapse, so the kept code is tried again", kind: .family,
      typed: "FAM-1", steps: [.fail], lapsedBefore: true, result: .unknown, kept: true,
      lapsedAfter: false),
    Redeeming(
      name: "nothing typed is nothing", kind: .family, typed: "   ", steps: [],
      lapsedBefore: false, result: .empty, kept: false, lapsedAfter: false),
  ]

  @Test("what a typed code comes to", arguments: redeemings)
  func redeem(_ scenario: Redeeming) async throws {
    let route = ScriptedRoute(scenario.steps)
    let (engine, lapse) = engine(route: route)
    lapse.set(scenario.lapsedBefore)

    #expect(await engine.redeem(code: scenario.typed, kind: scenario.kind) == scenario.result)

    let code = scenario.typed.trimmingCharacters(in: .whitespaces)
    let kept = try await wallet.store.codes().contains {
      $0.kind == scenario.kind.rawValue && $0.value == code
    }
    #expect(kept == scenario.kept)
    #expect(lapse.isLapsed == scenario.lapsedAfter)
    if let first = route.requests.first {
      let body = try #require(first.body)
      let fields = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
      #expect(
        fields["credential"] as? [String: String]
          == ["kind": scenario.kind.rawValue, "value": code])
    }
  }

  @Test("a code typed with no session is kept for the next one")
  func redeemWithoutSession() async throws {
    let (engine, _) = engine(route: ScriptedRoute([]), hasSession: false)

    #expect(await engine.redeem(code: "FAM-1", kind: .family) == .unknown)
    #expect(try await wallet.store.codes() == [PayCredential(kind: "family", value: "FAM-1")])
  }

  @Test("the enforce flag of the session is kept for the screens, even while lapsed")
  func enforceFlagIsKept() async throws {
    let route = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#)])
    let (engine, _) = engine(route: route)
    #expect(engine.isEnforced)

    await engine.sessionOpened()
    await engine.sessionOpened()

    #expect(engine.isEnforced)
    #expect(engine.isLapsed)
  }

  @Test("resume clears the lapse and asks again, as a purchase or a restore does")
  func resumeClearsLapse() async throws {
    let route = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#), Self.issued])
    let (engine, _) = engine(route: route)
    await engine.sessionOpened()
    #expect(engine.isLapsed)

    await engine.resume()

    #expect(!engine.isLapsed)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  @Test("resume asks for a renewal's batch at once and leaves the funding to the next session")
  func resumeDoesNotWait() async throws {
    try await holdOldBatch()
    let (engine, _) = engine(
      route: ScriptedRoute([Self.issued]), now: Self.afterNextOpens, jitter: { $0.upperBound })

    await engine.resume()

    #expect(await sleeps.values.allSatisfy { $0 <= .milliseconds(PayEngine.monthCheck) })
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  @Test("with no session resume lifts the lapse, so the next session asks again")
  func resumeWithoutSessionLiftsLapse() async throws {
    let route = ScriptedRoute([.respond(403, #"{"error":"not_entitled"}"#)])
    let (engine, lapse) = engine(route: route)
    await engine.sessionOpened()
    #expect(lapse.isLapsed)
    let (locked, lockedLapse) = self.engine(route: route, hasSession: false)

    await locked.resume()

    #expect(!lockedLapse.isLapsed)
    #expect(route.requests.count == 1)
  }

  @Test("a request that got no answer is sent again with the same bytes")
  func repostIsTheSame() async throws {
    let route = ScriptedRoute([.fail, Self.issued])
    let (engine, _) = engine(route: route)

    await engine.sessionOpened()
    await engine.sessionOpened()

    #expect(route.requests.count == 2)
    #expect(route.requests[0].body == route.requests[1].body)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }

  @Test("from the day the next month opens, the marks of this month are put on it after a wait")
  func renewalFunding() async throws {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2026-12", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2026-12", tokens: [payToken(1)])
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2027-01", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2027-01", tokens: [payToken(2)])
    try await wallet.store.recordFunded([Self.mark], epoch: "2026-12", on: .main)
    let sender = ScriptedFundSender([.answers([.ok])])
    let (engine, _) = engine(route: ScriptedRoute([]), sender: sender, now: Self.afterNextOpens)

    await engine.sessionOpened()

    #expect(sender.sent.count == 1)
    #expect(try await wallet.store.isFunded(Self.mark, epoch: "2027-01"))
    #expect(await sleeps.values == [.milliseconds(Self.renewalWait)])
  }

  @Test("the renewal wait is drawn once per month: a reconnect waits out what is left")
  func renewalWaitSurvivesReconnect() async throws {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2026-12", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2026-12", tokens: [payToken(1)])
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2027-01", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2027-01", tokens: [payToken(2)])
    try await wallet.store.recordFunded([Self.mark], epoch: "2026-12", on: .main)
    let sender = ScriptedFundSender([.unanswered, .answers([.ok])])
    let draws = OSAllocatedUnfairLock(initialState: Int64(0))
    let (engine, _) = engine(
      route: ScriptedRoute([]), sender: sender, now: Self.afterNextOpens,
      jitter: { _ in
        draws.withLock {
          $0 += 1
          return Self.renewalWait + $0
        }
      })

    await engine.sessionOpened()
    await engine.sessionOpened()

    #expect(await sleeps.values.count == 2)
    #expect(await sleeps.values[0] == sleeps.values[1])
  }

  @Test("before the next month opens nothing is renewed")
  func noRenewalEarly() async throws {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2026-12", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2026-12", tokens: [payToken(1)])
    try await wallet.store.recordFunded([Self.mark], epoch: "2026-12", on: .main)
    let sender = ScriptedFundSender([.answers([.ok])])
    let (engine, _) = engine(route: ScriptedRoute([]), sender: sender)

    await engine.sessionOpened()

    #expect(sender.sent.isEmpty)
  }

  // MARK: Marks on a mailbox's socket

  static let mailbox = "did:peer:2.EzMailbox"
  static let mailboxPeer = "did:peer:2.EzMailboxPeer"
  static let monthEnd = Int64(1_798_761_600_000)

  /// The mailbox rows' due times and which links are up, as the engine reads and writes them.
  private final class Mailboxes: Sendable {
    private let state = OSAllocatedUnfairLock(
      initialState: (due: Int64?.some(0), ups: [Bool](), writes: [Int64]()))

    init(due: Int64? = 0, ups: [Bool] = [true]) {
      state.withLock {
        $0.due = due
        $0.ups = ups
      }
    }

    var writes: [Int64] { state.withLock { $0.writes } }

    func renewal() -> PayMailboxRenewal {
      PayMailboxRenewal(
        isUp: { [self] _ in
          state.withLock { $0.ups.count > 1 ? $0.ups.removeFirst() : ($0.ups.first ?? false) }
        },
        dueAt: { [self] _ in state.withLock { $0.due } },
        setDue: { [self] _, at in
          state.withLock {
            $0.due = at
            $0.writes.append(at)
          }
        })
    }
  }

  private func mailboxEngine(
    mailboxes: Mailboxes, now: Int64 = afterNextOpens,
    jitter: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { $0.upperBound }
  ) async throws -> (PayEngine, ScriptedFundSender, ScriptedFundSender) {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2026-12", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2026-12", tokens: [payToken(1)])
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2027-01", state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: "2027-01", tokens: [payToken(2), payToken(3)])
    try await wallet.store.recordFunded(
      [PayMark(did: Self.mailboxPeer, kind: .in)], epoch: "2026-12", on: .mailbox(Self.mailbox))
    return mailboxEngine(over: mailboxes, now: now, jitter: jitter)
  }

  private func mailboxEngine(
    over mailboxes: Mailboxes, now: Int64, jitter: @escaping @Sendable (ClosedRange<Int64>) -> Int64
  ) -> (PayEngine, ScriptedFundSender, ScriptedFundSender) {
    let main = ScriptedFundSender([])
    let socket = ScriptedFundSender([.answers([.ok])])
    let routing = PayMailboxRouting(
      socket: { _ in .unknown }, client: { _ in socket })
    let (engine, _) = engine(
      route: ScriptedRoute([]), sender: main, now: now, jitter: jitter, routing: routing,
      renewal: mailboxes.renewal(),
      chats: [PayActiveChat(own: Self.mailbox, peers: [Self.mailboxPeer])])
    return (engine, main, socket)
  }

  @Test(
    "a mailbox's marks are renewed once a time drawn in the last week has passed, never waited for")
  func mailboxDueTimeIsDrawnOnceAndKept() async throws {
    let mailboxes = Mailboxes()
    let half: @Sendable (ClosedRange<Int64>) -> Int64 = {
      $0.lowerBound + ($0.upperBound - $0.lowerBound) / 2
    }
    let opens = Self.monthEnd - PayEpoch.earlyMillis
    let due = opens + (PayEpoch.earlyMillis - 1) / 2
    let (early, _, before) = try await mailboxEngine(
      mailboxes: mailboxes, now: due - 1, jitter: half)

    await early.renewMailbox(Self.mailbox)

    #expect(mailboxes.writes == [due])
    #expect(before.sent.isEmpty)

    let (late, main, after) = mailboxEngine(over: mailboxes, now: due, jitter: half)
    await late.renewMailbox(Self.mailbox)

    #expect(mailboxes.writes == [due])
    #expect(after.sent.map { $0.map(\.did) } == [[Self.mailboxPeer]])
    #expect(main.sent.isEmpty)
    #expect(await sleeps.values.isEmpty)
  }

  @Test("the session's renewal leaves the marks of a mailbox to its own due time")
  func sessionRenewalSkipsMailboxMarks() async throws {
    let (engine, main, socket) = try await mailboxEngine(mailboxes: Mailboxes())

    await engine.sessionOpened()

    #expect(main.sent.isEmpty)
    #expect(socket.sent.isEmpty)
  }

  @Test("a mailbox whose link is down is not renewed, and nothing wakes it")
  func mailboxThatIsNotUpIsLeftAlone() async throws {
    let mailboxes = Mailboxes(ups: [false])
    let (engine, _, socket) = try await mailboxEngine(mailboxes: mailboxes)

    await engine.renewMailbox(Self.mailbox)

    #expect(socket.sent.isEmpty)
    #expect(mailboxes.writes.isEmpty)
    #expect(await sleeps.values.isEmpty)
  }

  @Test("before the next month opens a mailbox's marks are not touched")
  func mailboxNotRenewedEarly() async throws {
    let mailboxes = Mailboxes()
    let (engine, _, socket) = try await mailboxEngine(mailboxes: mailboxes, now: Self.december)

    await engine.renewMailbox(Self.mailbox)

    #expect(socket.sent.isEmpty)
    #expect(mailboxes.writes.isEmpty)
  }

  @Test("a DID that is no mailbox is not renewed")
  func notAMailbox() async throws {
    let (engine, _, socket) = try await mailboxEngine(mailboxes: Mailboxes(due: nil))

    await engine.renewMailbox("did:peer:2.EzWhistle")

    #expect(socket.sent.isEmpty)
    #expect(await sleeps.values.isEmpty)
  }

  @Test("a lapse ends when the issuer says the kept code had its batches already")
  func lapseEndsWhenTheCodeIsUsedUp() async throws {
    let used = ScriptedRoute.Step.respond(409, #"{"error":"already_issued"}"#)
    let (engine, lapse) = engine(route: ScriptedRoute([used, used]))
    lapse.set(true)

    await engine.sessionOpened()

    #expect(!lapse.isLapsed)
  }

  @Test("a used up month is asked for once a day, under a key of its own")
  func usedUpAskedOnceADay() async throws {
    let used = ScriptedRoute.Step.respond(409, #"{"error":"already_issued"}"#)
    let route = ScriptedRoute([used, used, Self.issued])
    let hour = Int64(3_600_000)
    for (now, asked) in [(Self.december, 1), (Self.december + hour, 1)] {
      let (engine, _) = self.engine(route: route, now: now)
      await engine.sessionOpened()
      await engine.sessionOpened(immediate: true)
      #expect(route.requests.count == asked)
    }

    let (later, _) = self.engine(route: route, now: Self.december + 25 * hour)
    await later.sessionOpened()
    #expect(route.requests.count == 2)

    // The month's own key is free, so nothing delays its batch once the month turns
    let held = PayNotBefore(preferences: preferences)
      .waitMillis(key: "2026-12", delayMillis: 0, now: Self.december + 25 * hour)
    #expect(held == 0)
  }

  @Test("a used up month holds back no other one")
  func usedUpAsksForTheNextMonth() async throws {
    let used = ScriptedRoute.Step.respond(409, #"{"error":"already_issued"}"#)
    let (engine, _) = engine(
      route: ScriptedRoute([used, Self.issued]), now: Self.afterNextOpens)

    await engine.sessionOpened()

    #expect(try await wallet.store.freshCount(epoch: "2027-01") == 2)
  }

  @Test("a purchase or a restore forgets a used up month and asks at once")
  func resumeForgetsUsedUp() async throws {
    let route = ScriptedRoute([.respond(409, #"{"error":"already_issued"}"#), .fail])
    let (engine, _) = engine(route: route)
    await engine.sessionOpened()
    #expect(PayPaidThrough(preferences: preferences).isUsedUp("2026-12"))

    await engine.resume()

    #expect(route.requests.count == 2)
    #expect(!PayPaidThrough(preferences: preferences).isUsedUp("2026-12"))
  }

  @Test(
    "a typed code forgets a used up month only when the issuer takes it",
    arguments: [
      (ScriptedRoute.Step.respond(200, #"{"response":"AAEC"}"#), true, true, false, false),
      (.fail, true, true, true, true),
      (.respond(403, #"{"error":"not_entitled"}"#), true, true, true, true),
      // Said of this month alone
      (.respond(409, #"{"error":"already_issued"}"#), true, true, true, false),
      (.fail, false, true, true, true),
      (.fail, true, false, true, true),
    ])
  func redeemForgetsUsedUp(
    answer: ScriptedRoute.Step, hasKeys: Bool, hasSession: Bool, stays: Bool, nextStays: Bool
  ) async {
    let paidThrough = PayPaidThrough(preferences: preferences)
    paidThrough.setUsedUp(true, epoch: "2026-12")
    paidThrough.setUsedUp(true, epoch: "2027-01")
    let (engine, _) = engine(
      route: ScriptedRoute([answer]), hasSession: hasSession, hasKeys: hasKeys)

    _ = await engine.redeem(code: "FAM-1", kind: .family)

    #expect(paidThrough.isUsedUp("2026-12") == stays)
    #expect(paidThrough.isUsedUp("2027-01") == nextStays)
  }

  @Test("a lapse ends when the kept code is paid again, asked for once a day")
  func lapseEndsWhenTheCodeIsPaid() async throws {
    let refused = ScriptedRoute.Step.respond(403, #"{"error":"not_entitled"}"#)
    let route = ScriptedRoute([refused, Self.issued])
    let hour = Int64(3_600_000)
    for (now, asked) in [(Self.december, 1), (Self.december + hour, 1)] {
      let (engine, lapse) = self.engine(route: route, now: now)
      await engine.sessionOpened()
      #expect(lapse.isLapsed)
      #expect(route.requests.count == asked)
    }

    let (engine, lapse) = self.engine(route: route, now: Self.december + 25 * hour)
    await engine.sessionOpened()

    #expect(!lapse.isLapsed)
    #expect(try await wallet.store.freshCount(epoch: "2026-12") == 2)
  }
}

actor SleepLog {
  private(set) var values: [Duration] = []

  func record(_ duration: Duration) {
    values.append(duration)
  }
}

/// A sleep that does not end until the test opens it, and tells the test when it began.
actor SleepGate {
  private var sleeping = false
  private var opened = false
  private var began: CheckedContinuation<Void, Never>?
  private var wakes: [CheckedContinuation<Void, Never>] = []

  func sleep() async {
    sleeping = true
    began?.resume()
    began = nil
    if opened { return }
    await withCheckedContinuation { wakes.append($0) }
  }

  func waitUntilSleeping() async {
    if sleeping { return }
    await withCheckedContinuation { began = $0 }
  }

  func open() {
    opened = true
    for wake in wakes { wake.resume() }
    wakes = []
  }
}
