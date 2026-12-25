import Foundation
import NyxData
import NyxDomain
import NyxGroupCall
import Testing
import os

@testable import NyxAppCore

/// Whether a ringing group call is taken down because its room is empty, and when it asks.
struct GroupCallRingWatchTests {
  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let answer: GroupCallPeek
    let step: GroupCallRingWatch.Step
  }

  static let rows = [
    Row(
      testDescription: "an empty room stops the ring", answer: GroupCallPeek(count: 0), step: .stop),
    Row(
      testDescription: "people in the room keep it", answer: GroupCallPeek(count: 3),
      step: .peekAgain(afterMs: 5_000)),
    Row(
      testDescription: "an unknown answer keeps it", answer: GroupCallPeek(count: nil),
      step: .peekAgain(afterMs: 5_000)),
    Row(
      testDescription: "an unknown answer waits as long as the server asked",
      answer: GroupCallPeek(count: nil, retryAfterMs: 30_000), step: .peekAgain(afterMs: 30_000)),
    Row(
      testDescription: "a short Retry-After does not shorten the period",
      answer: GroupCallPeek(count: nil, retryAfterMs: 1_000), step: .peekAgain(afterMs: 5_000)),
  ]

  @Test("the watch's next step after an answer", arguments: rows)
  func steps(row: Row) {
    #expect(GroupCallRingWatch.next(after: row.answer, periodMs: 5_000) == row.step)
  }

  @Test("no peek comes sooner than 4 s or later than 6 s")
  func period() {
    for _ in 0..<500 {
      #expect((4_000...6_000).contains(GroupCallRingWatch.period()))
    }
  }
}

/// The ring model with the watch on: what it does with the answers.
@MainActor
struct GroupCallRingWatchModelTests {
  private func incoming(receivedAt: Int64) -> IncomingGroupCall {
    IncomingGroupCall(
      call: GroupCall(
        callId: "c", groupId: "g", starterDid: "did:a", secret: nil, video: false,
        startedAt: receivedAt, endedAt: nil, own: false),
      memberCount: 3, silenced: false, receivedAt: receivedAt)
  }

  private func model(
    now: Int64, peeks: PeekScript, released: PeekScript = PeekScript([])
  ) -> (GroupCallRingModel, AsyncStream<IncomingGroupCall>.Continuation) {
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let model = GroupCallRingModel(
      incoming: stream, facade: IdleFacade(), groupName: { _ in "Family" },
      isForeground: { true }, inCall: { false }, nowMs: { now },
      peek: { _ in peeks.next() }, releasePeek: { _ in released.count += 1 },
      watchPeriodMs: { 5 })
    return (model, continuation)
  }

  @Test("an empty room takes the offer down by the watch")
  func emptyRoomDismisses() async {
    let peeks = PeekScript([GroupCallPeek(count: 2), GroupCallPeek(count: 0)])
    let released = PeekScript([])
    let (model, continuation) = model(now: 100_000, peeks: peeks, released: released)
    continuation.yield(incoming(receivedAt: 100_000))
    continuation.finish()
    await model.observe()
    #expect(model.offer != nil)

    for _ in 0..<2_000 where model.offer != nil { try? await Task.sleep(for: .milliseconds(5)) }

    #expect(model.offer == nil)
    #expect(peeks.count == 2)
    for _ in 0..<200 where released.count == 0 { await Task.yield() }
    #expect(released.count == 1)
  }

  @Test("an unknown answer keeps ringing")
  func unknownKeepsRinging() async {
    let peeks = PeekScript([GroupCallPeek(count: nil)], then: GroupCallPeek(count: nil))
    let (model, continuation) = model(now: 100_000, peeks: peeks)
    continuation.yield(incoming(receivedAt: 100_000))
    continuation.finish()
    await model.observe()

    for _ in 0..<2_000 where peeks.count < 3 { try? await Task.sleep(for: .milliseconds(5)) }

    #expect(peeks.count >= 3)
    #expect(model.offer != nil)
    model.dismiss()
  }

  struct StartRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let ageMs: Int64
    let count: Int?
    var answersAfter: Duration = .zero
    let rings: Bool
    let peeks: Int
  }

  nonisolated static let starts = [
    StartRow(testDescription: "a live start", ageMs: 1_999, count: 0, rings: true, peeks: 0),
    StartRow(testDescription: "an empty room", ageMs: 2_000, count: 0, rings: false, peeks: 1),
    StartRow(testDescription: "people in the room", ageMs: 2_000, count: 2, rings: true, peeks: 1),
    StartRow(testDescription: "an unknown answer", ageMs: 2_000, count: nil, rings: true, peeks: 1),
    StartRow(
      testDescription: "no answer in time", ageMs: 2_000, count: 0, answersAfter: .seconds(60),
      rings: true, peeks: 1),
  ]

  @Test(
    "a start that waited 2 s is peeked first, and rings unless its room is found empty",
    arguments: starts)
  func queuedStart(row: StartRow) async {
    let peeks = PeekScript([], then: GroupCallPeek(count: row.count))
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let model = GroupCallRingModel(
      incoming: stream, facade: IdleFacade(), groupName: { _ in "Family" },
      isForeground: { true }, inCall: { false }, nowMs: { 100_000 + row.ageMs },
      peek: { _ in
        let answer = peeks.next()
        try? await Task.sleep(for: row.answersAfter)
        return answer
      }, watchPeriodMs: { 60_000 })
    continuation.yield(incoming(receivedAt: 100_000))
    continuation.finish()

    await model.observe()

    #expect((model.offer != nil) == row.rings)
    #expect(peeks.count == row.peeks)
    model.dismiss()
  }

  @Test(
    "a call that ends, a lock and a trip to the background during the peek keep it from ringing",
    arguments: ["end", "app lock", "background"])
  func stoppedDuringThePeek(by event: String) async {
    let (ends, end) = AsyncStream.makeStream(of: String.self)
    let (locks, lock) = AsyncStream.makeStream(of: Bool.self)
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let asked = PeekScript([])
    var foreground = true
    let model = GroupCallRingModel(
      incoming: stream, facade: IdleFacade(), groupName: { _ in "Family" },
      isForeground: { foreground }, inCall: { false }, nowMs: { 102_000 }, ended: ends,
      peek: { _ in
        let answer = asked.next()
        try? await Task.sleep(for: .seconds(60))
        return answer
      }, watchPeriodMs: { 60_000 }, locked: locks)
    continuation.yield(incoming(receivedAt: 100_000))
    continuation.finish()
    let observing = Task { await model.observe() }
    for _ in 0..<2_000 where asked.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }

    switch event {
    case "end": end.yield("c")
    case "app lock": lock.yield(true)
    default: foreground = false
    }
    end.finish()
    lock.finish()
    await observing.value

    #expect(asked.count == 1)
    #expect(model.offer == nil)
  }

  @Test(
    "every way a ring ends gives back the circuit its watch held",
    arguments: ["empty room", "join", "app lock", "decline"])
  func watchHoldsAreGivenBack(end: String) async {
    let peeks = PeekScript(
      end == "empty room" ? [GroupCallPeek(count: 0)] : [], then: GroupCallPeek(count: 2))
    let held = PeekScript([])
    let released = PeekScript([])
    let (locks, lock) = AsyncStream.makeStream(of: Bool.self)
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let model = GroupCallRingModel(
      incoming: stream, facade: IdleFacade(), groupName: { _ in "Family" },
      isForeground: { true }, inCall: { false }, nowMs: { 100_000 },
      peek: { _ in peeks.next() }, holdPeek: { _ in held.count += 1 },
      releasePeek: { _ in released.count += 1 }, watchPeriodMs: { 5 }, locked: locks)
    continuation.yield(incoming(receivedAt: 100_000))
    continuation.finish()
    let observing = Task { await model.observe() }
    for _ in 0..<2_000 where held.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }

    switch end {
    case "join": _ = await model.join()
    case "app lock": lock.yield(true)
    case "decline": model.dismiss()
    default: break
    }
    for _ in 0..<2_000 where released.count == 0 || model.offer != nil {
      try? await Task.sleep(for: .milliseconds(5))
    }

    #expect(model.offer == nil)
    #expect(held.count == 1)
    #expect(released.count == 1)
    lock.finish()
    await observing.value
  }

  @Test(
    "a push's Answer that needs the IP warning asks for it here while it is fresh",
    arguments: [(Int64(100_000), true), (100_000 - GroupCallRingModel.pushWarningMs, false)])
  func pushWarning(at: Int64, asks: Bool) async {
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    continuation.finish()
    let (warnings, warning) = AsyncStream.makeStream(of: GroupCallIpWarning.self)
    warning.yield(GroupCallIpWarning(callId: "c", at: at))
    warning.finish()
    let model = GroupCallRingModel(
      incoming: stream, facade: IdleFacade(), groupName: { _ in nil }, isForeground: { true },
      inCall: { false }, nowMs: { 100_000 }, pushWarnings: warnings)

    await model.observe()

    #expect((model.ipWarningCallId == "c") == asks)
    model.cancelIpWarning()
  }
}

/// The answers of the peeks of a test in turn, then `then` for every one after.
private final class PeekScript: @unchecked Sendable {
  private let lock = NSLock()
  private var answers: [GroupCallPeek]
  private let fallback: GroupCallPeek
  private var asked = 0
  var count: Int {
    get { lock.withLock { asked } }
    set { lock.withLock { asked = newValue } }
  }

  init(_ answers: [GroupCallPeek], then fallback: GroupCallPeek = GroupCallPeek(count: nil)) {
    self.answers = answers
    self.fallback = fallback
  }

  func next() -> GroupCallPeek {
    lock.withLock {
      asked += 1
      return answers.isEmpty ? fallback : answers.removeFirst()
    }
  }
}

private struct IdleFacade: GroupCallsFacade {
  func observeState() -> AsyncStream<GroupCallState> { AsyncStream { $0.finish() } }
  func observeJoinable(groupId: String) -> AsyncStream<GroupCall?> { AsyncStream { $0.finish() } }
  func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry {
    .failed(.unavailable)
  }
  func join(callId: String, warned: Bool) async -> GroupCallEntry { .failed(.unavailable) }
  func hangUp() async {}
  func setMuted(_ muted: Bool) async {}
  func setCamera(_ on: Bool) async {}
  func flipCamera() async {}
}
