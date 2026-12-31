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

/// The ring of a start with the watch on: what it does with the answers.
@Suite(.timeLimit(.minutes(1)))
struct GroupRingsWatchTests {
  private func start(_ id: String = "c", receivedAt: Int64 = 100_000) -> IncomingGroupCall {
    IncomingGroupCall(
      call: GroupCall(
        callId: id, groupId: "g", starterDid: "did:a", secret: nil, video: false,
        startedAt: receivedAt, endedAt: nil, own: false),
      memberCount: 3, silenced: false, receivedAt: receivedAt, notice: .chat)
  }

  @Test("an empty room takes the offer down by the watch")
  func emptyRoomDismisses() async {
    let peeks = PeekScript([GroupCallPeek(count: 2), GroupCallPeek(count: 0)])
    let released = PeekScript([])
    let rings = GroupRings(
      ports: .fake(
        peek: { _ in peeks.next() }, releaseRoute: { _ in released.count += 1 },
        watchPeriodMs: { 5 }))

    await rings.started(start())

    await rings.untilOffer(isUp: false)
    await waitUntil { released.count == 1 }
    #expect(peeks.count == 2)
  }

  @Test("an unknown answer keeps ringing")
  func unknownKeepsRinging() async {
    let peeks = PeekScript([])
    let rings = GroupRings(ports: .fake(peek: { _ in peeks.next() }, watchPeriodMs: { 5 }))

    await rings.started(start())
    await waitUntil { peeks.count >= 3 }

    #expect(await rings.currentOffer?.callId == "c")
    await rings.dismiss("c")
  }

  struct Declined: Sendable, CustomTestStringConvertible {
    /// "Not now" in the app, or the system's Decline.
    let notNow: Bool
    /// What ends the watch that goes on.
    let over: Over
    var testDescription: String { "\(notNow ? "not now" : "declined"), then \(over)" }
  }

  enum Over: CaseIterable {
    /// A join is told twice: as it takes the ring, and by the state of the call.
    case time, emptyRoom, callEnd, appLock, appPark, signOut, ringTaken, joined
  }

  @Test(
    "a declined ring's watch goes on as a ring nobody answers would, and posts nothing",
    arguments: Over.allCases.flatMap { over in
      [Declined(notNow: true, over: over), Declined(notNow: false, over: over)]
    })
  func declinedRingKeepsWatching(row: Declined) async throws {
    let empty = OSAllocatedUnfairLock(initialState: false)
    let time = OSAllocatedUnfairLock(initialState: Int64(0))
    let rung = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    let posted = OSAllocatedUnfairLock(initialState: [NotificationKind]())
    let sessionHolds = OSAllocatedUnfairLock(initialState: 0)
    let peeks = PeekScript([])
    let released = PeekScript([])
    let rings = GroupRings(
      ports: .fake(
        report: { uuid, _ in
          rung.withLock { $0 = uuid }
          return true
        },
        notify: { kind in posted.withLock { $0.append(kind) } },
        peek: { _ in
          peeks.count += 1
          return GroupCallPeek(count: empty.withLock { $0 } ? 0 : 2)
        },
        releaseRoute: { _ in released.count += 1 },
        holdSession: { held in sessionHolds.withLock { $0 += held ? 1 : -1 } },
        monotonicMs: { time.withLock { $0 } }, watchPeriodMs: { 5 }))
    let (locks, lock) = AsyncStream<SessionLock>.makeStream()
    rings.follow(locks: locks)
    await rings.started(start())
    await waitUntil { peeks.count >= 1 }

    if row.notNow {
      await rings.dismiss("c")
    } else {
      await rings.systemEvent(.end(try #require(rung.withLock { $0 }), .unattributed))
    }
    await rings.untilOffer(isUp: false)
    let seen = peeks.count
    await waitUntil { peeks.count >= seen + 3 }
    #expect(released.count == 0)
    #expect(sessionHolds.withLock { $0 } == 1)

    switch row.over {
    case .time: time.withLock { $0 = GroupCallLimits.ringMaxAgeMs }
    case .emptyRoom: empty.withLock { $0 = true }
    case .callEnd: await rings.callEnded("c")
    case .appLock: await rings.appLocked()
    case .appPark: lock.yield(.parked)
    case .signOut: await rings.forget()
    case .ringTaken: _ = await rings.take("c")
    case .joined: await rings.joined("c")
    }

    await waitUntil { released.count == 1 && sessionHolds.withLock { $0 } == 0 }
    #expect(released.count == 1)
    #expect(sessionHolds.withLock { $0 } == 0)
    #expect(posted.withLock { $0 }.isEmpty)
  }

  /// What ends the watch of a ring nobody touched, besides its own end and the lock.
  enum Replaced: CaseIterable {
    case newerRing, oneToOneAnswered
  }

  @Test(
    "a declined ring's watch ends for a newer ring and for an answered one-to-one ring",
    arguments: Replaced.allCases)
  func declinedWatchGivesWay(by: Replaced) async {
    let released = OSAllocatedUnfairLock(initialState: [String]())
    let peeks = PeekScript([])
    let rings = GroupRings(
      ports: .fake(
        peek: { _ in
          peeks.count += 1
          return GroupCallPeek(count: 2)
        },
        releaseRoute: { call in released.withLock { $0.append(call.callId) } },
        watchPeriodMs: { 5 }))
    await rings.started(start())
    await waitUntil { peeks.count >= 1 }
    await rings.dismiss("c")

    switch by {
    case .newerRing: await rings.started(start("d"))
    case .oneToOneAnswered: await rings.missRinging()
    }

    await waitUntil { !released.withLock { $0 }.isEmpty }
    #expect(released.withLock { $0 } == ["c"])
    await rings.appLocked()
  }

  @Test(
    "a ring declined while the session is closed holds nothing", arguments: [true, false])
  func declinedWhileParked(notNow: Bool) async throws {
    let open = OSAllocatedUnfairLock(initialState: true)
    let rung = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    let sessionHolds = OSAllocatedUnfairLock(initialState: 0)
    let released = PeekScript([])
    let peeks = PeekScript([])
    let rings = GroupRings(
      ports: .fake(
        isSessionOpen: { open.withLock { $0 } },
        report: { uuid, _ in
          rung.withLock { $0 = uuid }
          return true
        },
        peek: { _ in
          peeks.count += 1
          return GroupCallPeek(count: 2)
        },
        releaseRoute: { _ in released.count += 1 },
        holdSession: { held in sessionHolds.withLock { $0 += held ? 1 : -1 } },
        watchPeriodMs: { 5 }))
    await rings.started(start())
    await waitUntil { peeks.count >= 1 }
    open.withLock { $0 = false }

    if notNow {
      await rings.dismiss("c")
    } else {
      await rings.systemEvent(.end(try #require(rung.withLock { $0 }), .unattributed))
    }

    #expect(sessionHolds.withLock { $0 } == 0)
    await waitUntil { released.count == 1 }
    #expect(released.count == 1)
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

  static let starts = [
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
    let rings = GroupRings(
      ports: .fake(
        peek: { _ in
          let answer = peeks.next()
          try? await Task.sleep(for: row.answersAfter)
          return answer
        }, nowMs: { 100_000 + row.ageMs }))

    await rings.started(start())

    #expect((await rings.currentOffer != nil) == row.rings)
    #expect(peeks.count == row.peeks)
    await rings.dismiss("c")
  }

  @Test(
    "a call that ends and a lock during the peek keep it from ringing",
    arguments: ["end", "app lock"])
  func stoppedDuringThePeek(by event: String) async {
    let asked = PeekScript([])
    let rings = GroupRings(
      ports: .fake(
        peek: { _ in
          let answer = asked.next()
          try? await Task.sleep(for: .seconds(60))
          return answer
        }, nowMs: { 102_000 }))
    let starting = Task { await rings.started(start()) }
    await waitUntil { asked.count == 1 }

    if event == "end" { await rings.callEnded("c") } else { await rings.appLocked() }
    await starting.value

    #expect(await rings.currentOffer == nil)
  }

  @Test(
    "a ring that ends gives back the circuit its watch held and the session it kept open",
    arguments: ["empty room", "join", "app lock"])
  func watchHoldsAreGivenBack(end: String) async {
    let peeks = PeekScript(
      end == "empty room" ? [GroupCallPeek(count: 0)] : [], then: GroupCallPeek(count: 2))
    let held = PeekScript([])
    let released = PeekScript([])
    let sessionHolds = OSAllocatedUnfairLock(initialState: 0)
    let rings = GroupRings(
      ports: .fake(
        peek: { _ in peeks.next() }, holdRoute: { _ in held.count += 1 },
        releaseRoute: { _ in released.count += 1 },
        holdSession: { held in sessionHolds.withLock { $0 += held ? 1 : -1 } },
        watchPeriodMs: { end == "empty room" ? 5 : 60_000 }))
    await rings.started(start())
    await waitUntil { held.count == 1 }

    #expect(end == "empty room" || sessionHolds.withLock { $0 } == 1)
    switch end {
    case "join": await rings.join("c")
    case "app lock": await rings.appLocked()
    default: break
    }
    await rings.untilOffer(isUp: false)
    await waitUntil { released.count == 1 && sessionHolds.withLock { $0 } == 0 }

    #expect(held.count == 1)
    #expect(sessionHolds.withLock { $0 } == 0)
  }
}

/// The rings as a whole: what stays across two of them, and what an erase takes.
@Suite(.timeLimit(.minutes(1)))
struct GroupRingsSwapTests {
  private func start(_ id: String) -> IncomingGroupCall {
    IncomingGroupCall(
      call: GroupCall(
        callId: id, groupId: "g", starterDid: "did:a", secret: nil, video: false,
        startedAt: 100_000, endedAt: nil, own: false),
      memberCount: 3, silenced: false, receivedAt: 100_000, notice: .chat)
  }

  @Test("a newer start's ring takes the place of the older with the session held throughout")
  func holdAcrossTheSwap() async {
    let holds = OSAllocatedUnfairLock(initialState: [Bool]())
    let rings = GroupRings(
      ports: .fake(holdSession: { held in holds.withLock { $0.append(held) } }))

    await rings.started(start("a"))
    await rings.started(start("b"))
    #expect(holds.withLock { $0 } == [true])
    await rings.callEnded("b")

    #expect(holds.withLock { $0 } == [true, false])
  }

  @Test("an erase ends the ring and posts nothing, then or later, and what rang is forgotten")
  func forget() async throws {
    let posted = OSAllocatedUnfairLock(initialState: [NotificationKind]())
    let ended = OSAllocatedUnfairLock(initialState: 0)
    let busy = OSAllocatedUnfairLock(initialState: false)
    let rings = GroupRings(
      ports: .fake(
        inOneToOneCall: { busy.withLock { $0 } },
        end: { _, _ in ended.withLock { $0 += 1 } },
        notify: { kind in posted.withLock { $0.append(kind) } }))
    await rings.started(start("a"))
    busy.withLock { $0 = true }
    // Its notice waits to see whether a push's ring takes it
    await rings.started(start("b"))

    await rings.forget()
    try await Task.sleep(for: .milliseconds(50))

    #expect(await rings.currentOffer == nil)
    #expect(ended.withLock { $0 } == 1)
    #expect(posted.withLock { $0 }.isEmpty)
    #expect(await rings.claim("a"))
  }
}

/// What a start that is not joined leaves on the phone: its own notice, "Missed call" or nothing.
@Suite(.timeLimit(.minutes(1)))
struct GroupRingsNoticeTests {
  enum Event: Sendable {
    case nothing, answered, declined, ended, locked, answeredUnderALock, joinedUnderALock
  }

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var ageMs: Int64 = 0
    var silenced = false
    var notice: NotificationKind? = .chat
    var readUnderALock = false
    var inCall = false
    var pushRang = false
    var systemRings = true
    var count = 2
    var event = Event.nothing
    let leaves: [NotificationKind]
  }

  static let rows = [
    Row(testDescription: "nobody answered in 45 s", ageMs: 44_950, leaves: [.missedGroupCall]),
    Row(testDescription: "the call ended while it rang", event: .ended, leaves: [.missedGroupCall]),
    Row(
      testDescription: "the app locked while it rang", event: .locked, leaves: [.missedGroupCall]),
    Row(
      testDescription: "Answer under a lock that has not been told yet", event: .answeredUnderALock,
      leaves: [.missedGroupCall]),
    Row(
      testDescription: "Join under a lock that has not been told yet", event: .joinedUnderALock,
      leaves: [.missedGroupCall]),
    Row(testDescription: "read while the app is locked", readUnderALock: true, leaves: [.chat]),
    Row(testDescription: "answered", event: .answered, leaves: []),
    Row(testDescription: "declined", event: .declined, leaves: []),
    Row(testDescription: "another call is on", inCall: true, leaves: [.chat]),
    Row(testDescription: "a push rang it", inCall: true, pushRang: true, leaves: []),
    Row(testDescription: "the system refused the ring", systemRings: false, leaves: [.chat]),
    Row(testDescription: "late, with an empty room", ageMs: 2_000, count: 0, leaves: [.chat]),
    Row(testDescription: "too old to ring", ageMs: 45_000, leaves: [.chat]),
    Row(
      testDescription: "too old, after a push rang it", ageMs: 45_000, pushRang: true, leaves: []),
    Row(testDescription: "a muted chat", silenced: true, notice: nil, leaves: []),
    Row(testDescription: "a hidden chat", silenced: true, leaves: [.chat]),
  ]

  @Test("a start that is not joined leaves one notice at most", arguments: rows)
  func leaves(row: Row) async throws {
    let rung = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    let posted = OSAllocatedUnfairLock(initialState: [NotificationKind]())
    let zero = ContinuousClock.now
    let locked = OSAllocatedUnfairLock(initialState: row.readUnderALock)
    let handedOver = OSAllocatedUnfairLock(initialState: 0)
    let rings = GroupRings(
      ports: .fake(
        inOneToOneCall: { row.inCall },
        isLocked: { locked.withLock { $0 } },
        report: { uuid, _ in
          if row.systemRings { rung.withLock { $0 = uuid } }
          return row.systemRings
        },
        answered: { _, _ in handedOver.withLock { $0 += 1 } },
        notify: { kind in posted.withLock { $0.append(kind) } },
        peek: { _ in GroupCallPeek(count: row.count) },
        monotonicMs: { (ContinuousClock.now - zero).wholeMilliseconds },
        nowMs: { 100_000 + row.ageMs }))
    if row.pushRang { await rings.claim("c") }
    await rings.started(
      IncomingGroupCall(
        call: GroupCall(
          callId: "c", groupId: "g", starterDid: "did:a", secret: nil, video: false,
          startedAt: 100_000, endedAt: nil, own: false),
        memberCount: 3, silenced: row.silenced, receivedAt: 100_000,
        notice: row.notice))

    switch row.event {
    case .nothing: break
    case .answered: await rings.systemEvent(.answer(try #require(rung.withLock { $0 })))
    case .declined:
      await rings.systemEvent(.end(try #require(rung.withLock { $0 }), .unattributed))
    case .ended: await rings.callEnded("c")
    case .locked: await rings.appLocked()
    case .answeredUnderALock:
      locked.withLock { $0 = true }
      await rings.systemEvent(.answer(try #require(rung.withLock { $0 })))
    case .joinedUnderALock:
      locked.withLock { $0 = true }
      await rings.join("c")
    }
    await waitUntil { posted.withLock { $0.count } >= row.leaves.count }
    // A second notice, or one where none belongs, would come now
    try await Task.sleep(for: .milliseconds(50))

    #expect(posted.withLock { $0 } == row.leaves)
    #expect(handedOver.withLock { $0 } == (row.event == .answered ? 1 : 0))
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
