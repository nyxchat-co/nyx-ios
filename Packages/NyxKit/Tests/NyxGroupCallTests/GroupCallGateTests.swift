import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxGroupCall
@testable import NyxNetwork

final class ScriptedFunding: PayFunding {
  private let answer: PayFundResult
  private let marks = OSAllocatedUnfairLock(initialState: [PayMark]())
  var asked: [PayMark] { marks.withLock { $0 } }

  init(_ answer: PayFundResult) { self.answer = answer }

  func fund(required: [PayMark], optional: [PayMark]) async -> PayFundResult {
    marks.withLock { $0 += required }
    return answer
  }
}

final class ScriptedControl: WhistleControl {
  private struct State {
    var results: [ControlResult]
    var asked: [(did: String, type: String, members: JSONObject, id: String?)] = []
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ results: [ControlResult]) {
    state = OSAllocatedUnfairLock(initialState: State(results: results))
  }

  var asked: [(did: String, type: String, members: JSONObject, id: String?)] {
    state.withLock { $0.asked }
  }

  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    let result = state.withLock { state in
      state.asked.append((whistleDid, type, members, id))
      return state.results.isEmpty ? ControlResult.acked : state.results.removeFirst()
    }
    return ControlReply(result: result, connectionId: 1)
  }

  func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}

struct ScriptedRoute: GroupCallJoinRoute {
  let reply: Result<GroupCallJoinReply, GroupCallJoinRouteError>
  let hits: OSAllocatedUnfairLock<Int>
  var keys = OSAllocatedUnfairLock(initialState: [String]())
  var released = OSAllocatedUnfairLock(initialState: [String]())
  /// How long the mediator takes to answer.
  var delay: Duration = .zero
  var cancelled = OSAllocatedUnfairLock(initialState: false)
  /// The answers of the peeks in turn, then `reply` for every one after.
  var peeks = OSAllocatedUnfairLock(initialState: [GroupCallJoinReply]())

  func post(_ body: Data, path: String, isolation: String) async throws -> GroupCallJoinReply {
    if path == ClearnetGroupCallJoin.peekPath,
      let answer = peeks.withLock({ $0.isEmpty ? nil : $0.removeFirst() })
    {
      return answer
    }
    hits.withLock { $0 += 1 }
    keys.withLock { $0.append(isolation) }
    do {
      try await Task.sleep(for: delay)
    } catch {
      cancelled.withLock { $0 = true }
      throw error
    }
    return try reply.get()
  }

  func release(_ isolation: String) { released.withLock { $0.append(isolation) } }
}

/// A gate whose mediator answers from scripts: `control` for the open, the routes for the join.
func scriptedGate(
  control: ScriptedControl, funding: (any PayFunding)? = nil,
  isMailbox: @escaping @Sendable (String) async throws -> Bool, linkComesUp: Bool = true,
  clearnet: ScriptedRoute, onion: ScriptedRoute, peekBudget: Duration = .seconds(3),
  writer: FakeConnectionWriter = FakeConnectionWriter(),
  packer: FakeFramePacker = FakeFramePacker(),
  correlator: ControlCorrelator = connected()
) -> GroupCallGate {
  let dids = FakeMediatorDidRepository()
  dids.did = "did:peer:2.EzSocket"
  let client = MediatorControlClient(
    correlator: correlator, writer: { writer }, packer: packer,
    mediatorDidRepository: dids, lockDeadlineCheck: FakeLockDeadlineCheck(),
    mediatorDID: "did:peer:2.EzMediator")
  return GroupCallGate(
    client: client, mailboxControl: control, isMailbox: isMailbox,
    bringUpMailbox: { _ in linkComesUp }, funding: funding, clearnet: clearnet, onion: onion,
    peekBudget: peekBudget)
}

/// The correlator of a connection that lists `gcall/1`.
private func connected() -> ControlCorrelator {
  let correlator = ControlCorrelator()
  authenticate(correlator)
  return correlator
}

private func authenticate(_ correlator: ControlCorrelator) {
  correlator.onAuthenticated(
    connectionID: 1,
    session: MediatorSession(nonce: "nxOV5L-Q5IU1RQVVwZqaVg", features: [.gcall]))
}

/// The mediator side of a group call: the pay-gated open on the DID's own socket, and the
/// anonymous join that picks its route by level.
@Suite(.timeLimit(.minutes(1)))
struct GroupCallGateTests {
  private static let mailbox = "did:peer:2.EzMailbox"
  private static let grantBody = """
    {"sfu":"wss://sfu.example","token":"jwt","ice_transport_policy":"relay","ttl_s":600,\
    "ice_servers":[{"urls":["turns:turn.example:443?transport=tcp"],"username":"1:ab",\
    "credential":"c"}]}
    """

  private let secret = GroupCallSecret.random()
  private let clearnetHits = OSAllocatedUnfairLock(initialState: 0)
  private let onionHits = OSAllocatedUnfairLock(initialState: 0)
  private let onionKeys = OSAllocatedUnfairLock(initialState: [String]())
  private let onionReleased = OSAllocatedUnfairLock(initialState: [String]())

  private func gate(
    control: ScriptedControl = ScriptedControl([]), funding: (any PayFunding)? = nil,
    linkComesUp: Bool = true,
    clearnet: Result<GroupCallJoinReply, GroupCallJoinRouteError> = .success(
      GroupCallJoinReply(status: 200, body: Data(grantBody.utf8)))
  ) -> GroupCallGate {
    scriptedGate(
      control: control, funding: funding, isMailbox: { $0 == Self.mailbox },
      linkComesUp: linkComesUp, clearnet: ScriptedRoute(reply: clearnet, hits: clearnetHits),
      onion: onion)
  }

  private var onion: ScriptedRoute {
    ScriptedRoute(
      reply: .success(GroupCallJoinReply(status: 404, body: Data())), hits: onionHits,
      keys: onionKeys, released: onionReleased)
  }

  @Test(
    "a peek is a count only from a whole answer; anything else is unknown, with its wait",
    arguments: [
      (GroupCallJoinReply(status: 200, body: Data(#"{"n":2}"#.utf8)), GroupCallPeek(count: 2)),
      (GroupCallJoinReply(status: 200, body: Data(#"{"n":-1}"#.utf8)), GroupCallPeek(count: nil)),
      (GroupCallJoinReply(status: 404, body: Data()), GroupCallPeek(count: nil)),
      (
        GroupCallJoinReply(status: 404, body: Data(#"{"error":"not_found"}"#.utf8)),
        GroupCallPeek(count: nil, notFound: true)
      ),
      (
        GroupCallJoinReply(status: 503, body: Data(#"{"error":"not_found"}"#.utf8)),
        GroupCallPeek(count: nil)
      ),
      (
        GroupCallJoinReply(status: 503, body: Data(), retryAfter: 30),
        GroupCallPeek(count: nil, retryAfterMs: 30_000)
      ),
      (GroupCallJoinReply(status: 429, body: Data()), GroupCallPeek(count: nil)),
    ])
  func peekAnswers(reply: GroupCallJoinReply, peek: GroupCallPeek) async {
    #expect(await gate(clearnet: .success(reply)).peek(secret: secret, viaTor: false) == peek)
    #expect(clearnetHits.withLock { $0 } == 1)
    #expect(onionHits.withLock { $0 } == 0)
  }

  @Test("an open names the room and its verifier on the DID's own socket, and never the secret")
  func openLeavesOnTheMailboxLink() async throws {
    let control = ScriptedControl([.acked])

    let result = await gate(control: control).open(secret: secret, ourDid: Self.mailbox)

    #expect(result == .opened)
    let members = try #require(control.asked.first?.members)
    #expect(control.asked.first?.type == GroupCallControl.typeOpen)
    #expect(members.optString("room") == secret.room)
    #expect(members.optString("room_auth") == secret.roomAuth)
    #expect(!(members.serialized() ?? "").contains(secret.encoded))
  }

  @Test("an open for a group DID of the main account is sent from the socket's own DID")
  func openOnTheMainSocketIsFromTheSocketDid() async throws {
    let packer = FakeFramePacker()
    let writer = FakeConnectionWriter()
    writer.answer { _ in false }
    let gate = scriptedGate(
      control: ScriptedControl([]), isMailbox: { _ in false },
      clearnet: ScriptedRoute(reply: .failure(.badResponse), hits: clearnetHits), onion: onion,
      writer: writer, packer: packer)

    _ = await gate.open(secret: secret, ourDid: "did:peer:2.EzGroup")

    #expect(packer.calls.map(\.from) == ["did:peer:2.EzSocket"])
    let body = try #require(packer.plaintexts.first?.optJSONObject("body"))
    #expect(body.optString("did") == "did:peer:2.EzGroup")
  }

  @Test(
    "an open made while the phone still connects goes out once the connection lists group calls")
  func openWaitsForTheConnection() async {
    let correlator = ControlCorrelator()
    let packer = FakeFramePacker()
    let writer = FakeConnectionWriter()
    writer.answer { _ in false }
    let gate = scriptedGate(
      control: ScriptedControl([]), isMailbox: { _ in false },
      clearnet: ScriptedRoute(reply: .failure(.badResponse), hits: clearnetHits), onion: onion,
      writer: writer, packer: packer, correlator: correlator)

    let opening = Task { await gate.open(secret: secret, ourDid: "did:peer:2.EzGroup") }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(packer.calls.isEmpty)
    authenticate(correlator)
    _ = await opening.value

    #expect(packer.calls.count == 1)
  }

  @Test("an open from a mailbox whose link does not come up is not sent, on no socket")
  func openWithTheLinkDownSendsNothing() async {
    let control = ScriptedControl([.acked])

    let result = await gate(control: control, linkComesUp: false)
      .open(secret: secret, ourDid: Self.mailbox)

    #expect(result == .notSupported)
    #expect(control.asked.isEmpty)
  }

  @Test("a refusal for want of a room mark is paid for once and sent again under a new id")
  func paymentRequiredIsPaid() async throws {
    let control = ScriptedControl([.nacked(code: .paymentRequired, retryAfterSeconds: nil), .acked])
    let funding = ScriptedFunding(.funded)

    let result = await gate(control: control, funding: funding)
      .open(secret: secret, ourDid: Self.mailbox)

    #expect(result == .opened)
    #expect(funding.asked == [PayMark(did: Self.mailbox, kind: .room)])
    #expect(control.asked.count == 2)
    #expect(control.asked[0].id != control.asked[1].id)
  }

  @Test("no token in the wallet means a subscription is needed, and nothing is sent twice")
  func noTokenNeedsASubscription() async {
    let control = ScriptedControl([.nacked(code: .paymentRequired, retryAfterSeconds: nil)])

    let result = await gate(control: control, funding: ScriptedFunding(.noToken))
      .open(secret: secret, ourDid: Self.mailbox)

    #expect(result == .needsSubscription)
    #expect(control.asked.count == 1)
  }

  @Test("a rate limit and a lost answer are told apart from a refusal")
  func otherAnswers() async {
    let limited = ScriptedControl([.nacked(code: .rateLimited, retryAfterSeconds: 60)])
    let forbidden = ScriptedControl([.nacked(code: .forbidden, retryAfterSeconds: nil)])
    let replayed = ScriptedControl([.nacked(code: .replayed, retryAfterSeconds: nil)])

    #expect(await gate(control: limited).open(secret: secret, ourDid: Self.mailbox) == .rateLimited)
    #expect(
      await gate(control: forbidden).open(secret: secret, ourDid: Self.mailbox) == .notSupported)
    #expect(await gate(control: replayed).open(secret: secret, ourDid: Self.mailbox) == .opened)
  }

  @Test("a room on the root's DID is refused to a linked device before anything is funded")
  func linkedDeviceCannotOpen() async {
    // The root's queue belongs to the main device's account, so the mediator answers `forbidden`
    let funding = ScriptedFunding(.funded)
    let forbidden = ScriptedControl([.nacked(code: .forbidden, retryAfterSeconds: nil)])

    let result = await gate(control: forbidden, funding: funding)
      .open(secret: secret, ourDid: Self.mailbox)

    #expect(result == .notSupported)
    #expect(funding.asked.isEmpty)
  }

  @Test("a join reads the grant, and takes the onion route only when told to")
  func joinRoutes() async throws {
    let calls = gate()

    let clear = await calls.join(secret: secret, pid: "p", viaTor: false)
    let tor = await calls.join(secret: secret, pid: "p", viaTor: true)

    guard case .granted(let grant) = clear else {
      Issue.record("not granted")
      return
    }
    #expect(grant.token == "jwt")
    #expect(grant.sfuURL == "wss://sfu.example")
    #expect(tor == .gone)
    #expect(clearnetHits.withLock { $0 } == 1)
    #expect(onionHits.withLock { $0 } == 1)
  }

  @Test(
    "a 404 is gone, a 429 is a rate limit, anything else but a grant is unavailable, and a failed route is too"
  )
  func joinAnswers() async {
    func answer(_ status: Int) async -> GroupCallJoinResult {
      await gate(
        clearnet: .success(GroupCallJoinReply(status: status, body: Data("{}".utf8)))
      ).join(secret: secret, pid: "p", viaTor: false)
    }

    #expect(await answer(404) == .gone)
    #expect(await answer(429) == .rateLimited)
    #expect(await answer(503) == .unavailable)
    #expect(await answer(200) == .unavailable)
    let failed = await gate(clearnet: .failure(.torNotReady))
      .join(secret: secret, pid: "p", viaTor: false)
    #expect(failed == .unavailable)
  }

  @Test(
    "the onion join and peek of a room share its own circuit, which no other room and no blob call has"
  )
  func onionCircuitPerRoom() async {
    let calls = gate()
    let other = GroupCallSecret.random()

    _ = await calls.join(secret: secret, pid: "p", viaTor: true)
    _ = await calls.peek(secret: secret, viaTor: true)
    _ = await calls.peek(secret: other, viaTor: true)

    #expect(
      onionKeys.withLock { $0 } == [
        "nyx-gcall-" + secret.room, "nyx-gcall-" + secret.room, "nyx-gcall-" + other.room,
      ])
    #expect(!onionKeys.withLock { $0 }.contains("nyx-main-blob"))
    #expect(secret.room != other.room)
  }

  @Test(
    "the circuit of a room closes when its last holder gives it back",
    arguments: [
      (1, 1, true), (2, 1, false), (2, 2, true), (0, 1, true),
    ])
  func circuitIsReleased(holds: Int, releases: Int, closed: Bool) {
    let calls = gate()
    for _ in 0..<holds { calls.hold(secret: secret) }
    for _ in 0..<releases { calls.release(secret: secret) }

    #expect(onionReleased.withLock { $0 }.contains("nyx-gcall-" + secret.room) == closed)
  }

  @Test("a peek holds the circuit only while it runs, and a held one stays open after it")
  func peekHoldsTheCircuit() async {
    let calls = gate()
    _ = await calls.peek(secret: secret, viaTor: true)
    #expect(onionReleased.withLock { $0 } == ["nyx-gcall-" + secret.room])

    let other = GroupCallSecret.random()
    calls.hold(secret: other)
    _ = await calls.peek(secret: other, viaTor: true)
    #expect(!onionReleased.withLock { $0 }.contains("nyx-gcall-" + other.room))
  }

  @Test("a peek that outlasts its budget is cancelled and unknown")
  func peekBudget() async {
    var slow = onion
    slow.delay = .seconds(30)
    let calls = scriptedGate(
      control: ScriptedControl([]), isMailbox: { _ in false },
      clearnet: ScriptedRoute(reply: .failure(.badResponse), hits: clearnetHits), onion: slow,
      peekBudget: .milliseconds(50))

    #expect(await calls.peek(secret: secret, viaTor: true) == GroupCallPeek(count: nil))
    #expect(slow.cancelled.withLock { $0 })
  }

  @Test("the join body carries the room, the join token and the pid, and nothing else")
  func joinBody() throws {
    let body = try JSONObject(
      parsing: String(decoding: GroupCallControl.joinBody(secret: secret, pid: "p"), as: UTF8.self))

    #expect(Set(body.keys) == ["room", "auth", "pid"])
    #expect(body.optString("auth") == secret.joinAuth)
  }

  @Test("a refusal that a mark did not lift is no missing subscription")
  func refusedAfterPaying() async {
    let refused = ControlResult.nacked(code: .paymentRequired, retryAfterSeconds: nil)

    let result = await gate(
      control: ScriptedControl([refused, refused]), funding: ScriptedFunding(.funded)
    ).open(secret: secret, ourDid: Self.mailbox)

    #expect(result == .unavailable)
  }
}
