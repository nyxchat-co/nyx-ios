import Foundation
import NyxCallProtocol
import NyxDomain
import NyxGroupCall
import Testing
import os

@testable import NyxAppCore

/// Which call a join and a start of a group come to.
@MainActor
struct GroupCallRequestTests {
  @Test("of two joins that wait for the microphone, the later one goes on")
  func laterJoinGoesOn() async throws {
    let harness = try ContainerHarness()
    let (question, reply) = AsyncStream.makeStream(of: Void.self)
    let (asked, asks) = AsyncStream.makeStream(of: Void.self)
    let service = GroupCallsService(
      manager: harness.container.groupCallManager, store: { StubGroupCalls() }, offered: { true },
      nowMs: { 0 },
      microphone: {
        asks.yield()
        for await _ in question { break }
        return true
      })
    var questions = asked.makeAsyncIterator()

    let first = Task { await service.join(callId: "a", warned: true, from: .strip) }
    await questions.next()
    let second = Task { await service.join(callId: "b", warned: true, from: .strip) }
    await questions.next()
    reply.finish()

    #expect(await first.value == .replaced)
    // The manager was asked for it, and knows no such call
    #expect(await second.value == .failed(.gone))
  }

  @Test("a hang-up while the microphone is asked for ends the join")
  func hangUpBeforeTheJoin() async throws {
    let (question, reply) = AsyncStream.makeStream(of: Void.self)
    let (asked, asks) = AsyncStream.makeStream(of: Void.self)
    let service = GroupCallsService(
      manager: try ContainerHarness().container.groupCallManager, store: { StubGroupCalls() },
      offered: { true }, nowMs: { 0 },
      microphone: {
        asks.yield()
        for await _ in question { break }
        return true
      })
    let join = Task { await service.join(callId: "a", warned: true, from: .strip) }
    for await _ in asked { break }

    await service.hangUp()
    reply.finish()

    #expect(await join.value == .replaced)
  }

  @Test(
    "a start joins an older call whose room does not answer only if its ring was answered here",
    arguments: [true, false])
  func answeredCallIsJoined(answered: Bool) async throws {
    let harness = try ContainerHarness()
    let now = GroupCallLimits.stripUnansweredMs + 5_000
    let service = GroupCallsService(
      manager: harness.container.groupCallManager,
      store: { StubGroupCalls(calls: [GroupCallStripTests.call("c")]) }, offered: { true },
      nowMs: { now }, answeredAt: { answered && $0 == "c" ? now - 60_000 : nil })

    #expect(await service.openCall(groupId: "g") == (answered ? "c" : nil))
  }

  @Test(
    "a hidden call is joined again only if this device answered its ring after it was hidden",
    arguments: [(Int64(3_000), true), (4_500, false), (.max, false)])
  func answeredAfterHidden(hiddenAt: Int64, joins: Bool) async throws {
    let harness = try ContainerHarness()
    let hidden = GroupCallHiddenCalls()
    hidden.hide("c", at: hiddenAt)
    hidden.hide("c", at: 2_000)
    let service = GroupCallsService(
      manager: harness.container.groupCallManager,
      store: { StubGroupCalls(calls: [GroupCallStripTests.call("c")]) }, offered: { true },
      nowMs: { 5_000 }, answeredAt: { _ in 4_000 }, hidden: hidden)

    #expect(await service.openCall(groupId: "g") == (joins ? "c" : nil))
  }

  struct Look: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// The live calls of the group by id, with their age and what a peek of their room answers.
    let live: [(id: String, ageMs: Int64)]
    var answer: String?
    let finds: String?
  }

  nonisolated static let looks: [Look] = [
    Look(testDescription: "none", live: [], finds: nil),
    Look(
      testDescription: "N2 from Y, 7 s old, peek unknown", live: [("c", 0), ("n2", 7_000)],
      finds: "n2"),
    Look(
      testDescription: "N2 with n = 1", live: [("c", 0), ("n2", 600_000)], answer: #"{"n":1}"#,
      finds: "n2"),
    Look(
      testDescription: "N2 with n = 0, 40 s old", live: [("c", 0), ("n2", 40_000)],
      answer: #"{"n":0}"#, finds: nil),
    Look(testDescription: "only the call just left", live: [("c", 0)], finds: nil),
  ]

  @Test(
    "the look before a new call finds one of the group that is on, never the one just left",
    arguments: looks)
  func looksForACall(row: Look) async throws {
    let now: Int64 = 1_000_000
    let calls = row.live.map { GroupCallStripTests.call($0.id, startedAt: now - $0.ageMs) }
    let service = GroupCallsService(
      manager: try Self.manager(answering: row.answer), store: { StubGroupCalls(calls: calls) },
      offered: { true }, nowMs: { now })

    #expect(await service.callToJoin(groupId: "g", except: "c") == row.finds)
  }

  @Test(
    "a linked device's call button joins the call that is on, and starts none",
    arguments: [true, false])
  func linkedCallButton(isOn: Bool) async throws {
    let calls = isOn ? [GroupCallStripTests.call("c")] : []
    let service = GroupCallsService(
      manager: try Self.manager(answering: #"{"n":1}"#, calls: calls, linked: true),
      store: { StubGroupCalls(calls: calls) }, offered: { true }, nowMs: { 60_000 })

    let entry = await service.start(groupId: "g", video: false, warned: false)

    // The store of this manager has no row to join, so a join that reaches it ends as gone
    #expect(entry == .failed(isOn ? .gone : .mainDeviceOnly))
  }

  @Test(
    "the strip of an empty room goes although the circuit it began with gives no answer",
    .timeLimit(.minutes(1)))
  func stripOnADeadCircuit() async throws {
    let call = GroupCallStripTests.call("c")
    let service = GroupCallsService(
      manager: try Self.manager(answering: #"{"n":0}"#, deadCircuits: 1),
      store: { StubGroupCalls(calls: [call]) }, offered: { true }, nowMs: { 60_000 })

    var shown: [String?] = []
    for await next in service.observeJoinable(groupId: "g") {
      shown.append(next?.callId)
      if next == nil { break }
    }

    #expect(shown == ["c", nil])
  }

  /// A manager that is only asked to peek, and is answered `body`, or not at all. The first
  /// `deadCircuits` circuits answer nothing.
  private static func manager(
    answering body: String?, deadCircuits: Int = 0, calls: [GroupCall] = [], linked: Bool = false
  ) throws -> GroupCallManager {
    let route = FixedRoute(body: body, deadCircuits: deadCircuits)
    return GroupCallManager(
      gate: GroupCallGate(
        client: try ContainerHarness().container.mediatorControlClient, clearnet: route,
        onion: route),
      store: StubGroupCalls(calls: calls), outbox: NoOutbox(), context: { _ in nil },
      members: { _ in AsyncStream { $0.finish() } }, makeMedia: { LiveKitGroupCallMedia() },
      makeChannel: { _ in NoChannel() }, system: NoSystem(), seats: RootSeats(),
      isOnMailbox: { _ in false }, firstWriteHeld: { _ in false }, keepPairsHeld: {},
      releasePairs: {}, isLinked: { linked }, introduce: { _ in },
      leavesTor: { true }, isLocked: { false })
  }
}

private struct FixedRoute: GroupCallJoinRoute {
  let body: String?
  let deadCircuits: Int
  private let circuits = OSAllocatedUnfairLock(initialState: [String]())

  init(body: String?, deadCircuits: Int) {
    self.body = body
    self.deadCircuits = deadCircuits
  }

  func post(_ request: Data, path: String, host: Int, isolation: String) async throws
    -> GroupCallJoinReply
  {
    let place = circuits.withLock { circuits in
      if !circuits.contains(isolation) { circuits.append(isolation) }
      return circuits.firstIndex(of: isolation) ?? 0
    }
    guard let body, place >= deadCircuits else { throw GroupCallJoinRouteError.badResponse }
    return GroupCallJoinReply(status: 200, body: Data(body.utf8))
  }
  func release(_ isolation: String) {}
}

struct NoOutbox: GroupCallOutbox {
  func oweGroupCallStart(_ start: GroupCallStartBody) async throws {}
  func oweGroupCallEnd(groupId: String, callId: String) async throws {}
  func flushGroupCalls() async {}
}

private struct NoChannel: GroupCallKeyChannel {
  func seal(_ plaintext: Data, for seatDid: String) async -> Data? { nil }
  func open(
    _ ciphertext: Data, from seatDid: String, accept: @escaping @Sendable (Data) -> Bool
  ) async -> Data? { nil }
}

/// Every member sits under its root, as on an account of one device.
struct RootSeats: GroupCallSeats {
  func ours(root: String) async -> String? { root }
  func of(roots: [String]) async -> [String: String] {
    Dictionary(uniqueKeysWithValues: roots.map { ($0, $0) })
  }
  func siblings(root: String, ours: String) async -> Set<String> { [] }
  func changes(ours: String) -> AsyncStream<[String: Data]> { AsyncStream { $0.finish() } }
}

struct NoSystem: GroupCallSystem {
  func reportStarted(uuid: UUID, hasVideo: Bool) async {}
  func reportConnected(uuid: UUID) async {}
  func reportEnded(uuid: UUID, failed: Bool) async {}
  func isOn(uuid: UUID) async -> Bool { false }
}

private struct StubGroupCalls: GroupCallStore {
  var calls: [GroupCall] = []

  func insertIfAbsent(_ call: GroupCall) async throws -> Bool { false }
  func call(callId: String) async throws -> GroupCall? { nil }
  func live(groupId: String) async throws -> [GroupCall] { calls }
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> {
    AsyncStream { $0.yield(calls) }
  }
  func markJoined(callId: String, at: Int64) async throws {}
  func end(callId: String, at: Int64) async throws -> Bool { false }
  func expire(startedBefore before: Int64, at: Int64) async throws {}
}

/// Whether the chat shows "Group call in progress", and when it asks again: the room says, not
/// the start.
struct GroupCallStripTests {
  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// The peeks in turn, each with the ms since the start at that peek.
    let answers: [(GroupCallPeek, Int64)]
    let steps: [GroupCallStrip.Step]
  }

  static let rows: [Row] = [
    Row(
      testDescription: "people in the room", answers: [(GroupCallPeek(count: 2), 0)],
      steps: [.peekAgain(afterMs: 4_000)]),
    Row(
      testDescription: "one empty answer hides, past the first 15 s",
      answers: [(GroupCallPeek(count: 0), 20_000)], steps: [.hide]),
    Row(
      testDescription: "an empty answer in the first 15 s keeps the strip",
      answers: [(GroupCallPeek(count: 0), 5_000)], steps: [.peekAgain(afterMs: 4_000)]),
    Row(
      testDescription: "unknown waits out Retry-After, and hides 2 minutes after the last count",
      answers: [
        (GroupCallPeek(count: 1), 0), (GroupCallPeek(count: nil, retryAfterMs: 60_000), 4_000),
        (GroupCallPeek(count: nil, retryAfterMs: 60_000), 64_000),
      ],
      steps: [.peekAgain(afterMs: 4_000), .peekAgain(afterMs: 60_000), .hideAfter(ms: 56_000)]),
    Row(
      testDescription: "unknown from the start, fresh",
      answers: [(GroupCallPeek(count: nil), 118_000)],
      steps: [.hideAfter(ms: 2_000)]),
    Row(
      testDescription: "unknown from the start, old",
      answers: [(GroupCallPeek(count: nil), 120_000)],
      steps: [.hide]),
  ]

  @Test("the strip follows the room's peeks", arguments: rows)
  func follows(row: Row) {
    var strip = GroupCallStrip(startedAt: 0)
    let steps = row.answers.map { answer, at in
      strip.next(answer, nowMs: at, periodMs: GroupCallStrip.peekMinMs)
    }
    #expect(steps == row.steps)
  }

  static func call(_ id: String, startedAt: Int64 = 0, ended: Bool = false) -> GroupCall {
    GroupCall(
      callId: id, groupId: "g", starterDid: "did:peer:2.s",
      secret: ended ? nil : GroupCallSecret(bytes: Data(repeating: 1, count: 32))!, video: false,
      startedAt: startedAt, endedAt: ended ? 1 : nil, own: false)
  }

  @Test(
    "a start joins a call the strip has not shown yet only while someone may be in it",
    arguments: [
      (GroupCallPeek(count: 2), Int64(600_000), true),
      (GroupCallPeek(count: 0), Int64(5_000), true),
      (GroupCallPeek(count: 0), GroupCallLimits.stripGraceMs + 5_000, false),
      (GroupCallPeek(count: nil), Int64(30_000), true),
      (GroupCallPeek(count: nil), GroupCallLimits.stripUnansweredMs + 5_000, false),
    ])
  func joinsInstead(answer: GroupCallPeek, age: Int64, joins: Bool) {
    #expect(GroupCallStrip.joinsInstead(Self.call("c"), answer: answer, nowMs: age) == joins)
  }

  @Test(
    "the strip and a start take the open calls by lowest id, without the hidden ones",
    arguments: [
      ([call("d", startedAt: 10), call("a", ended: true), call("b")], [], 20, ["b", "d"]),
      ([call("d", startedAt: 10), call("b")], ["b"], 20, ["d"]),
      ([call("a", ended: true)], [], 20, []),
      ([call("b")], [], GroupCallLimits.roomLifetimeMs + 1, []),
    ] as [([GroupCall], Set<String>, Int64, [String])])
  func openCalls(calls: [GroupCall], hidden: Set<String>, now: Int64, ids: [String]) {
    #expect(
      GroupCallsService.openCalls(of: calls, hidden: hidden, nowMs: now).map(\.callId) == ids)
  }

  @Test("a pass in the call counts as an answer that found someone")
  func inCallRefreshes() {
    var strip = GroupCallStrip(startedAt: 0)

    strip.inCall(nowMs: 600_000)

    #expect(
      strip.next(GroupCallPeek(count: nil), nowMs: 640_000, periodMs: GroupCallStrip.peekMinMs)
        == .peekAgain(afterMs: GroupCallStrip.peekMinMs))
  }

  @Test(
    "a call this device left with others stays against unknown answers only, and one empty answer hides it",
    arguments: [
      // (left ago, answer, shown by the strip, joined by a start)
      (Int64(60_000), GroupCallPeek(count: nil), true, true),
      (60_000, GroupCallPeek(count: 0), false, false),
      (60_000, GroupCallPeek(count: 2), true, true),
      (GroupCallLimits.rejoinWindowMs, GroupCallPeek(count: nil), false, false),
      (GroupCallLimits.rejoinWindowMs, GroupCallPeek(count: 2), true, true),
      (-1, GroupCallPeek(count: nil), false, false),
      (-1, GroupCallPeek(count: 0), false, false),
    ])
  func leftWithOthers(ago: Int64, answer: GroupCallPeek, shown: Bool, joins: Bool) {
    // -1 stands for a call this device did not leave with others
    let now: Int64 = 600_000
    let leftAt: Int64? = ago < 0 ? nil : now - ago
    var strip = GroupCallStrip(startedAt: 0)
    // The call started long ago, so a call that was not left hides on an answer that is not a count
    let step = strip.next(answer, nowMs: now, periodMs: GroupCallStrip.peekMinMs, leftAt: leftAt)

    #expect((step != .hide) == shown)
    #expect(
      GroupCallStrip.joinsInstead(Self.call("c"), answer: answer, nowMs: now, leftAt: leftAt)
        == joins)
  }

  @Test("an end frame takes a call out of what the strip and a start follow, left or not")
  func endHidesLeftCall() {
    let ended = Self.call("c", ended: true)

    #expect(GroupCallsService.openCalls(of: [ended], hidden: [], nowMs: 600_000).isEmpty)
  }
}
