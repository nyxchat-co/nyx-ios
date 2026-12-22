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

  @Test(
    "a start is late at 10 s and not before",
    arguments: [(9_999, false), (10_000, true)] as [(Int64, Bool)])
  func late(age: Int64, late: Bool) {
    #expect(GroupCallRingWatch.isLate(receivedAt: 100_000, now: 100_000 + age) == late)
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

  @Test("a late start whose room is empty does not ring, and one with people in it does")
  func lateStart() async {
    let empty = PeekScript([GroupCallPeek(count: 0)])
    let (silent, silentStream) = model(now: 112_000, peeks: empty)
    silentStream.yield(incoming(receivedAt: 100_000))
    silentStream.finish()
    await silent.observe()
    #expect(silent.offer == nil)
    #expect(empty.count == 1)

    let busy = PeekScript([GroupCallPeek(count: 2)], then: GroupCallPeek(count: 2))
    let (rings, ringsStream) = model(now: 112_000, peeks: busy)
    ringsStream.yield(incoming(receivedAt: 100_000))
    ringsStream.finish()
    await rings.observe()
    #expect(rings.offer != nil)
    rings.dismiss()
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

    #expect(model.asksIpWarning == asks)
    model.cancelIpWarning()
  }

  @Test("a fresh start rings without a peek first")
  func freshStartRingsAtOnce() async {
    let peeks = PeekScript([GroupCallPeek(count: 0)])
    let (fresh, stream) = model(now: 105_000, peeks: peeks)
    stream.yield(incoming(receivedAt: 100_000))
    stream.finish()
    await fresh.observe()

    #expect(fresh.offer != nil)
    #expect(peeks.count == 0)
    fresh.dismiss()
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
