import Foundation
import NyxData
import NyxDomain
import NyxGroupCall
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

/// Whether a ringing group call is taken down because its room is empty, and when it asks.
struct GroupCallRingWatchTests {
  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var before: GroupCallPeek?
    let answer: GroupCallPeek
    let step: GroupCallRingWatch.Step
  }

  private static let notFound = GroupCallPeek(count: nil, notFound: true)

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
    Row(testDescription: "not_found", answer: notFound, step: .peekAgain(afterMs: 2_000)),
    Row(
      testDescription: "not_found, then not_found 2 s later", before: notFound, answer: notFound,
      step: .stop),
    Row(
      testDescription: "not_found, then {n: 1}", before: notFound, answer: GroupCallPeek(count: 1),
      step: .peekAgain(afterMs: 5_000)),
    Row(
      testDescription: "not_found, then timeout", before: notFound,
      answer: GroupCallPeek(count: nil), step: .peekAgain(afterMs: 5_000)),
    Row(
      testDescription: "bare 404 twice", before: GroupCallPeek(count: nil),
      answer: GroupCallPeek(count: nil), step: .peekAgain(afterMs: 5_000)),
  ]

  @Test("the watch's next step after an answer", arguments: rows)
  func steps(row: Row) {
    var watch = GroupCallRingWatch()
    if let before = row.before { _ = watch.next(after: before, periodMs: 5_000) }
    #expect(watch.next(after: row.answer, periodMs: 5_000) == row.step)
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
      incoming: { stream }, facade: IdleFacade(), answers: .over(IdleFacade()),
      groupName: { _ in "Family" },
      inCall: { false }, nowMs: { now },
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
    var notFound = false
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
      testDescription: "late start, one not_found", ageMs: 2_000, count: nil, notFound: true,
      rings: false, peeks: 1),
    StartRow(
      testDescription: "no answer in time", ageMs: 2_000, count: 0, answersAfter: .seconds(60),
      rings: true, peeks: 1),
  ]

  @Test(
    "a start that waited 2 s is peeked first, and rings unless its room is found empty",
    arguments: starts)
  func queuedStart(row: StartRow) async {
    let peeks = PeekScript([], then: GroupCallPeek(count: row.count, notFound: row.notFound))
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let model = GroupCallRingModel(
      incoming: { stream }, facade: IdleFacade(), answers: .over(IdleFacade()),
      groupName: { _ in "Family" },
      inCall: { false }, nowMs: { 100_000 + row.ageMs },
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
    "a call that ends and a lock during the peek keep it from ringing",
    arguments: ["end", "app lock"])
  func stoppedDuringThePeek(by event: String) async {
    let (ends, end) = AsyncStream.makeStream(of: String.self)
    let (locks, lock) = AsyncStream.makeStream(of: SessionLock.self)
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let asked = PeekScript([])
    let model = GroupCallRingModel(
      incoming: { stream }, facade: IdleFacade(), answers: .over(IdleFacade()),
      groupName: { _ in "Family" },
      inCall: { false }, nowMs: { 102_000 }, ended: { ends },
      peek: { _ in
        let answer = asked.next()
        try? await Task.sleep(for: .seconds(60))
        return answer
      }, watchPeriodMs: { 60_000 }, locks: { locks })
    continuation.yield(incoming(receivedAt: 100_000))
    continuation.finish()
    let observing = Task { await model.observe() }
    for _ in 0..<2_000 where asked.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }

    if event == "end" { end.yield("c") } else { lock.yield(.locked) }
    end.finish()
    lock.finish()
    await observing.value

    #expect(asked.count == 1)
    #expect(model.offer == nil)
  }

  @Test(
    "every way a ring ends gives back the circuit its watch held and the session it kept open",
    arguments: ["empty room", "join", "app lock", "decline"])
  func watchHoldsAreGivenBack(end: String) async {
    let peeks = PeekScript(
      end == "empty room" ? [GroupCallPeek(count: 0)] : [], then: GroupCallPeek(count: 2))
    let held = PeekScript([])
    let released = PeekScript([])
    let sessionHolds = OSAllocatedUnfairLock(initialState: 0)
    let (locks, lock) = AsyncStream.makeStream(of: SessionLock.self)
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let model = GroupCallRingModel(
      incoming: { stream }, facade: IdleFacade(), answers: .over(IdleFacade()),
      groupName: { _ in "Family" },
      inCall: { false }, nowMs: { 100_000 },
      peek: { _ in peeks.next() }, holdPeek: { _ in held.count += 1 },
      releasePeek: { _ in released.count += 1 }, watchPeriodMs: { 5 }, locks: { locks },
      holdSession: { held in sessionHolds.withLock { $0 += held ? 1 : -1 } })
    continuation.yield(incoming(receivedAt: 100_000))
    continuation.finish()
    let observing = Task { await model.observe() }
    for _ in 0..<2_000 where held.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }

    #expect(end == "empty room" || sessionHolds.withLock { $0 } == 1)
    switch end {
    case "join": await model.join()
    case "app lock": lock.yield(.locked)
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
}

/// What a start that is not joined leaves on the phone: its own notice, "Missed call" or nothing.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GroupCallRingNoticeTests {
  enum Event: Sendable { case nothing, answered, declined, ended, locked, parked }

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var ageMs: Int64 = 0
    var inCall = false
    var isTakenByPush = false
    var systemRings = true
    var count = 2
    var event = Event.nothing
    let leaves: [NotificationKind]
  }

  nonisolated static let rows = [
    Row(testDescription: "nobody answered in 45 s", ageMs: 44_950, leaves: [.missedGroupCall]),
    Row(testDescription: "the call ended while it rang", event: .ended, leaves: [.missedGroupCall]),
    Row(
      testDescription: "the app locked while it rang", event: .locked, leaves: [.missedGroupCall]),
    Row(testDescription: "the session parked, and the ring goes on", event: .parked, leaves: []),
    Row(testDescription: "answered", event: .answered, leaves: []),
    Row(testDescription: "declined", event: .declined, leaves: []),
    Row(testDescription: "another call is on", inCall: true, leaves: [.chat]),
    Row(
      testDescription: "a push rings it", inCall: true, isTakenByPush: true, leaves: []),
    Row(testDescription: "the system refused the ring", systemRings: false, leaves: [.chat]),
    Row(testDescription: "late, with an empty room", ageMs: 2_000, count: 0, leaves: [.chat]),
    Row(testDescription: "too old to ring", ageMs: 45_000, leaves: [.chat]),
    Row(
      testDescription: "too old, after a push rang it", ageMs: 45_000, isTakenByPush: true,
      leaves: []),
  ]

  @Test("a start that is not joined leaves one notice at most", arguments: rows)
  func leaves(row: Row) async throws {
    let facade = IdleFacade()
    let (stream, start) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let (events, system) = AsyncStream.makeStream(of: GroupCallRingSystem.Event.self)
    let (ends, end) = AsyncStream.makeStream(of: String.self)
    let (locks, lock) = AsyncStream.makeStream(of: SessionLock.self)
    let rung = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    let posted = OSAllocatedUnfairLock(initialState: [NotificationKind]())
    let model = GroupCallRingModel(
      incoming: { stream }, facade: facade, answers: .over(facade), groupName: { _ in "Family" },
      inCall: { row.inCall }, nowMs: { 100_000 + row.ageMs },
      ringSystem: GroupCallRingSystem(
        report: { uuid, _ in
          if row.systemRings { rung.withLock { $0 = uuid } }
          return row.systemRings
        }, answer: { _ in }, end: { _ in }, events: { events }),
      ended: { ends }, peek: { _ in GroupCallPeek(count: row.count) }, locks: { locks },
      notify: { kind in posted.withLock { $0.append(kind) } },
      isTakenByPush: { _ in row.isTakenByPush }, busyWaitMs: 5)
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    start.yield(
      IncomingGroupCall(
        call: GroupCall(
          callId: "c", groupId: "g", starterDid: "did:a", secret: nil, video: false,
          startedAt: 100_000, endedAt: nil, own: false),
        memberCount: 3, silenced: false, receivedAt: 100_000, notice: .chat))
    if row.event != .nothing { await waitUntil { rung.withLock { $0 } != nil } }

    switch row.event {
    case .nothing: break
    case .answered: system.yield(.answered(try #require(rung.withLock { $0 })))
    case .declined: system.yield(.ended(try #require(rung.withLock { $0 })))
    case .ended: end.yield("c")
    case .locked: lock.yield(.locked)
    case .parked: lock.yield(.parked)
    }
    await waitUntil { posted.withLock { $0.count } >= row.leaves.count }
    // A second notice, or one where none belongs, would come now
    try await Task.sleep(for: .milliseconds(50))

    #expect(posted.withLock { $0 } == row.leaves)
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

struct IdleFacade: GroupCallsFacade {
  func observeState() -> AsyncStream<GroupCallState> { AsyncStream { $0.finish() } }
  func observeJoinable(groupId: String) -> AsyncStream<GroupCall?> { AsyncStream { $0.finish() } }
  func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry {
    .failed(.unavailable)
  }
  func join(callId: String, warned: Bool, from origin: GroupCallOrigin) async -> GroupCallEntry {
    .failed(.unavailable)
  }
  func hangUp() async {}
  func setMuted(_ muted: Bool) async {}
  func setCamera(_ on: Bool) async {}
  func flipCamera() async {}
}
