import Foundation
import NyxCallProtocol
import NyxDomain
import NyxGroupCall
import Testing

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

  @Test(
    "a start joins an older call whose room does not answer only if its ring was answered here",
    arguments: [true, false])
  func answeredCallIsJoined(answered: Bool) async throws {
    let harness = try ContainerHarness()
    let now = GroupCallStrip.unansweredMs + 5_000
    let service = GroupCallsService(
      manager: harness.container.groupCallManager,
      store: { StubGroupCalls(calls: [GroupCallStripTests.call("c")]) }, offered: { true },
      nowMs: { now }, answeredAt: { answered && $0 == "c" ? now - 60_000 : nil })

    #expect(await service.openCall(groupId: "g") == (answered ? "c" : nil))
  }
}

private struct StubGroupCalls: GroupCallStore {
  var calls: [GroupCall] = []

  func insertIfAbsent(_ call: GroupCall) async throws -> Bool { false }
  func call(callId: String) async throws -> GroupCall? { nil }
  func live(groupId: String) async throws -> [GroupCall] { calls }
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> { AsyncStream { $0.finish() } }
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
      (GroupCallPeek(count: 0), GroupCallStrip.graceMs + 5_000, false),
      (GroupCallPeek(count: nil), Int64(30_000), true),
      (GroupCallPeek(count: nil), GroupCallStrip.unansweredMs + 5_000, false),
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
      (GroupCallManager.rejoinWindowMs, GroupCallPeek(count: nil), false, false),
      (GroupCallManager.rejoinWindowMs, GroupCallPeek(count: 2), true, true),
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
