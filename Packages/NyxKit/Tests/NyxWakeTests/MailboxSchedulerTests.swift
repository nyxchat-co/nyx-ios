import Foundation
import NyxFoundation
import Testing
import os

@testable import NyxWake

/// A dialer that records what it was asked and when, on the test's own clock.
final class FakeDialer: MailboxDialer, @unchecked Sendable {
  struct State {
    var boxes: [MailboxActivity] = []
    var dials: [(did: String, at: Int64)] = []
    var hangUps: [String] = []
    var fails: Set<String> = []
    var up: Set<String> = []
    var held: Set<String> = []
    var clock: Int64 = 0
    var torDown = false
    var givenUp: [String] = []
    /// What a wake hit announced, with how many dials had been made by then.
    var woken: [(dids: Set<String>, dials: Int)] = []
    /// The dials the sweep made as its own.
    var swept: [String] = []
    var report: String?
    var leftAlone: Set<String> = []
    var awaiting: Set<String> = []
  }

  let state = OSAllocatedUnfairLock(initialState: State())
  let owners: [String: String]

  init(boxes: [MailboxActivity] = [], owners: [String: String] = [:]) {
    self.owners = owners
    state.withLock { $0.boxes = boxes }
  }

  func mailboxes() async -> [MailboxActivity] { state.withLock { $0.boxes } }

  func isReady() async -> Bool { !state.withLock { $0.torDown } }

  func awaitReady() async {
    while state.withLock({ $0.torDown }) { await Task.yield() }
  }

  func giveUp(_ did: String) async { state.withLock { $0.givenUp.append(did) } }

  func woken(_ dids: Set<String>) async {
    state.withLock { $0.woken.append((dids, $0.dials.count)) }
  }

  func mailbox(of slot: String) async -> String? { owners[slot] }

  func dial(_ did: String) async -> Bool {
    state.withLock { $0.dials.append((did, $0.clock)) }
    // A dial the test holds open until it releases it
    while state.withLock({ $0.held.contains(did) }) { await Task.yield() }
    return state.withLock { state in
      if !state.fails.contains(did) { state.up.insert(did) }
      state.boxes = state.boxes.map {
        $0.did == did
          ? MailboxActivity(
            did: did, lastConnectedAtMs: state.clock, lastTrafficAtMs: $0.lastTrafficAtMs,
            owes: state.fails.contains(did) && $0.owes) : $0
      }
      return !state.fails.contains(did)
    }
  }

  func dialForSweep(_ did: String) async -> Bool {
    state.withLock { $0.swept.append(did) }
    return await dial(did)
  }

  func reportDue(openFor age: Duration) async -> String? { state.withLock { $0.report } }

  func held() async -> Set<String> { state.withLock { $0.leftAlone } }

  func awaitingFirstWrite() async -> Set<String> { state.withLock { $0.awaiting } }

  func hangUp(_ did: String) async {
    state.withLock {
      $0.hangUps.append(did)
      $0.up.remove(did)
    }
  }

  func closeNextDue() async -> Bool { false }

  func isUp(_ did: String) async -> Bool { state.withLock { $0.up.contains(did) } }

  var dials: [String] { state.withLock { $0.dials.map(\.did) } }
  var hangUps: [String] { state.withLock { $0.hangUps } }
}

/// A clock and a sleep the test moves: every sleep adds to the clock and records its length.
final class TestTime: Sendable {
  private let state = OSAllocatedUnfairLock(initialState: (now: Int64(0), sleeps: [Int64]()))

  var now: Int64 { state.withLock { $0.now } }
  var sleeps: [Int64] { state.withLock { $0.sleeps } }

  func advance(_ ms: Int64) { state.withLock { $0.now += ms } }

  func sleep(_ duration: Duration) {
    state.withLock {
      $0.sleeps.append(duration.wholeMilliseconds)
      $0.now += duration.wholeMilliseconds
    }
  }
}

struct MailboxSchedulerTests {
  private let time = TestTime()
  private let dialer = FakeDialer()

  private func scheduler(_ dialer: FakeDialer? = nil, seed: UInt64 = 1) -> MailboxScheduler {
    let dialer = dialer ?? self.dialer
    let time = time
    let counter = OSAllocatedUnfairLock(initialState: seed)
    let chance = MailboxChance {
      counter.withLock { value in
        value = value &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(value >> 11) / Double(1 << 53)
      }
    }
    return MailboxScheduler(
      dialer: dialer, now: { time.now }, sleep: { time.sleep($0) }, chance: chance)
  }

  @Test(
    "a mailbox asked for is dialled for the sweep at once, and one that waits for nothing is not")
  func asked() async {
    dialer.state.withLock {
      $0.awaiting = ["a"]
      // A link that is up would carry no link-up of the sweep
      $0.up = ["a"]
    }
    let scheduler = scheduler()

    await scheduler.serve("a")
    await scheduler.serve("b")

    #expect(dialer.state.withLock { $0.swept } == ["a"])
    #expect(dialer.hangUps == ["a"])
  }

  // MARK: The hot set

  @Test("at most four links are up, and the one quiet longest makes room")
  func hotCap() async {
    let scheduler = scheduler()
    for did in ["a", "b", "c", "d"] {
      _ = await scheduler.send(did)
      time.advance(1_000)
    }

    _ = await scheduler.send("e")

    #expect(dialer.hangUps == ["a"])
    #expect(await scheduler.hot == ["b", "c", "d", "e"])
  }

  @Test("a frame on a link keeps it from being the one that makes room")
  func touchKeeps() async {
    let scheduler = scheduler()
    for did in ["a", "b", "c", "d"] {
      _ = await scheduler.send(did)
      time.advance(1_000)
    }

    await scheduler.touch("a")
    _ = await scheduler.send("e")

    #expect(dialer.hangUps == ["b"])
  }

  @Test("the pinned chat is never the one that makes room, even when it is the quietest")
  func pinWins() async {
    let scheduler = scheduler()
    await scheduler.pin("a")
    for did in ["b", "c", "d"] {
      time.advance(1_000)
      _ = await scheduler.send(did)
    }

    _ = await scheduler.send("e")

    #expect(dialer.hangUps == ["b"])
    #expect(await scheduler.hot.contains("a"))
  }

  @Test("a pin dials at once even when four other links are up")
  func pinDials() async {
    let scheduler = scheduler()
    for did in ["a", "b", "c", "d"] {
      _ = await scheduler.send(did)
      time.advance(1_000)
    }

    await scheduler.pin("p")

    #expect(dialer.hangUps == ["a"])
    #expect(dialer.dials.last == "p")
    #expect(await scheduler.hot.count == 4)
  }

  @Test("a send on a link that is up dials nothing")
  func sendOnUp() async {
    let scheduler = scheduler()
    _ = await scheduler.send("a")

    _ = await scheduler.send("a")

    #expect(dialer.dials == ["a"])
  }

  @Test("a dial that fails leaves no link in the hot set")
  func failedDial() async {
    dialer.state.withLock { $0.fails = ["a"] }
    let scheduler = scheduler()

    #expect(await scheduler.send("a") == false)
    #expect(await scheduler.hot.isEmpty)
  }

  @Test("no turn of the sweep or of a catch-up is taken while Tor is down")
  func nothingWhileTorIsDown() async {
    dialer.state.withLock {
      $0.torDown = true
      $0.boxes = [MailboxActivity(did: "a", lastConnectedAtMs: 0, lastTrafficAtMs: 0, owes: true)]
    }
    let scheduler = scheduler()

    #expect(await scheduler.sweepOnce() == nil)
    let caughtUp = Task { await scheduler.catchUp(["a"]) }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(dialer.state.withLock { $0.dials }.isEmpty)

    dialer.state.withLock { $0.torDown = false }
    #expect(await caughtUp.value.isEmpty)
    #expect(dialer.state.withLock { $0.dials.map(\.did) } == ["a"])
  }

  @Test("a dial that did not come up is given up")
  func failedDialIsGivenUp() async {
    dialer.state.withLock { $0.fails = ["a"] }
    let scheduler = scheduler()

    _ = await scheduler.send("a")
    _ = await scheduler.send("b")

    #expect(dialer.state.withLock { $0.givenUp } == ["a"])
  }

  @Test("a link with no frame for two minutes closes, and the pinned one does not")
  func idleCloses() async {
    let scheduler = scheduler()
    await scheduler.pin("p")
    _ = await scheduler.send("a")
    time.advance(AppConstants.Mailbox.mailboxIdleClose.wholeMilliseconds - 1)
    _ = await scheduler.send("b")

    await scheduler.closeIdle()
    #expect(dialer.hangUps.isEmpty)

    time.advance(1)
    await scheduler.closeIdle()

    #expect(dialer.hangUps == ["a"])
    #expect(await scheduler.hot == ["p", "b"])
  }

  @Test("a session that ends takes the links down, so the next one dials them again")
  func stopForgetsTheLinks() async {
    let scheduler = scheduler()
    _ = await scheduler.send("a")

    await scheduler.stop()
    _ = await scheduler.send("a")

    #expect(dialer.dials == ["a", "a"])
  }

  @Test("a hit tells which mailboxes it dials before it dials them, and no other dial does")
  func wakeIsToldFirst() async {
    let dialer = FakeDialer(owners: ["slot": "a"])
    let scheduler = MailboxScheduler(dialer: dialer, sleep: { _ in })

    _ = await scheduler.send("b")
    await scheduler.hits(["slot"])

    let told = dialer.state.withLock { $0.woken }
    #expect(told.map(\.dids) == [["a"]])
    #expect(told.map(\.dials) == [1])
    #expect(dialer.dials == ["b", "a"])
  }

  @Test("a hit for a link that went down without the scheduler hearing of it dials it again")
  func downLinkIsDialledAgain() async {
    let scheduler = scheduler()
    _ = await scheduler.send("a")
    dialer.state.withLock { $0.up = [] }

    _ = await scheduler.send("a")

    #expect(dialer.dials == ["a", "a"])
  }

  @Test("two dials at once cannot take more than the hot set holds")
  func slotsAreReservedBeforeTheDial() async {
    let scheduler = scheduler()
    for did in ["a", "b", "c"] {
      _ = await scheduler.send(did)
      time.advance(1_000)
    }
    dialer.state.withLock { $0.held = ["e", "f"] }

    async let e = scheduler.send("e")
    async let f = scheduler.send("f")
    for _ in 0..<1_000 where dialer.dials.count < 5 { await Task.yield() }

    #expect(await scheduler.hot.count <= AppConstants.Mailbox.hotMax)
    dialer.state.withLock { $0.held = [] }
    _ = await (e, f)
    #expect(await scheduler.hot.count == AppConstants.Mailbox.hotMax)
  }

  @Test("a link that something else raised joins the hot set and makes room")
  func adoptsAForeignLink() async {
    let scheduler = scheduler()
    for did in ["a", "b", "c", "d"] {
      _ = await scheduler.send(did)
      time.advance(1_000)
    }
    dialer.state.withLock { $0.up.insert("z") }

    await scheduler.touch("z")

    #expect(dialer.hangUps == ["a"])
    #expect(await scheduler.hot.contains("z"))
  }

  // MARK: Catch-up

  @Test("a catch-up that is cancelled returns the keys of the mailboxes it did not dial")
  func cancelledCatchUpReturnsWhatIsOwed() async {
    let dialer = FakeDialer(owners: ["k1": "x", "k2": "y"])
    let scheduler = MailboxScheduler(dialer: dialer, sleep: { _ in throw CancellationError() })

    let owed = await scheduler.hits(["k1", "k2"])

    #expect(owed == ["k1", "k2"])
    #expect(dialer.dials.isEmpty)
  }

  @Test(
    "catch-up dials the pinned chat first and at once, then the others one by one within the gaps")
  func catchUp() async {
    let dialer = FakeDialer(owners: ["k1": "x", "k2": "y", "k3": "p"])
    dialer.state.withLock { $0.fails = ["p"] }
    let scheduler = scheduler(dialer)
    await scheduler.pin("p")
    dialer.state.withLock {
      $0.fails = []
      $0.dials = []
    }

    await scheduler.hits(["k1", "k2", "k3"])

    #expect(dialer.dials.first == "p")
    #expect(Set(dialer.dials) == ["p", "x", "y"])
    #expect(time.sleeps.count == 2)
    #expect(time.sleeps[0] <= AppConstants.Mailbox.catchUpFirstMax.wholeMilliseconds)
    #expect(
      (AppConstants.Mailbox.catchUpGapMin
        .wholeMilliseconds...AppConstants.Mailbox.catchUpGapMax.wholeMilliseconds)
        .contains(time.sleeps[1]))
  }

  @Test("a catch-up returns the keys whose dial failed, so they are owed again")
  func failedDialsAreOwed() async {
    let dialer = FakeDialer(owners: ["k1": "x", "k2": "y"])
    dialer.state.withLock { $0.fails = ["y"] }

    let owed = await scheduler(dialer).hits(["k1", "k2"])

    #expect(owed == ["k2"])
  }

  @Test("a wake key that belongs to no mailbox dials nothing")
  func unknownKey() async {
    await scheduler().hits(["unknown"])

    #expect(dialer.dials.isEmpty)
  }

  @Test("catch-up gaps stay within their range and average near eight seconds")
  func gaps() {
    let counter = OSAllocatedUnfairLock(initialState: UInt64(7))
    let chance = MailboxChance {
      counter.withLock { value in
        value = value &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(value >> 11) / Double(1 << 53)
      }
    }
    let gaps = (0..<5_000).map { _ in MailboxScheduler.catchUpGap(chance).wholeMilliseconds }

    #expect(
      gaps.allSatisfy {
        (AppConstants.Mailbox.catchUpGapMin
          .wholeMilliseconds...AppConstants.Mailbox.catchUpGapMax.wholeMilliseconds)
          .contains($0)
      })
    let mean = Double(gaps.reduce(0, +)) / Double(gaps.count)
    #expect((6_000.0...11_000.0).contains(mean))
  }

  // MARK: The sweep

  private let day: Int64 = 86_400_000
  private var now: Int64 { 100 * day }

  private func box(_ did: String, connectedAgo: Int64, trafficAgo: Int64) -> MailboxActivity {
    MailboxActivity(
      did: did, lastConnectedAtMs: now - connectedAgo, lastTrafficAtMs: now - trafficAgo)
  }

  @Test("an active mailbox is due after a day, any other after a week")
  func duePeriods() {
    let active = [
      box("active-fresh", connectedAgo: day - 1, trafficAgo: day),
      box("active-due", connectedAgo: day, trafficAgo: day),
    ]
    let idle = [
      box("idle-fresh", connectedAgo: 7 * day - 1, trafficAgo: 30 * day),
      box("idle-due", connectedAgo: 7 * day, trafficAgo: 30 * day),
    ]

    func picked(_ boxes: [MailboxActivity]) -> Set<String> {
      Set(
        (0..<200).compactMap { index in
          MailboxScheduler.nextSweep(
            boxes, hot: [], now: now, chance: MailboxChance { Double(index % 100) / 100 })
        })
    }

    #expect(picked(active) == ["active-due"])
    #expect(picked(idle) == ["idle-due"])
  }

  @Test("the pick is among the oldest quarter of the due ones")
  func oldestQuarter() {
    let boxes = (1...8).map {
      box("m\($0)", connectedAgo: Int64(10 + $0) * day, trafficAgo: 40 * day)
    }

    let picked = Set(
      (0..<200).compactMap { index in
        MailboxScheduler.nextSweep(
          boxes, hot: [], now: now, chance: MailboxChance { Double(index % 100) / 100 })
      })

    #expect(picked == ["m8", "m7"])
  }

  @Test("a mailbox whose link is up is not swept, and nothing due gives none")
  func nothingDue() {
    let boxes = [box("a", connectedAgo: 9 * day, trafficAgo: 40 * day)]

    #expect(MailboxScheduler.nextSweep(boxes, hot: ["a"], now: now, chance: .system) == nil)
    #expect(MailboxScheduler.nextSweep([], hot: [], now: now, chance: .system) == nil)
  }

  @Test("a mailbox that owes something the person did is swept first, once, however recent")
  func owingGoesFirst() async {
    let dialer = FakeDialer(boxes: [
      MailboxActivity(did: "old", lastConnectedAtMs: -10 * day, lastTrafficAtMs: -10 * day),
      MailboxActivity(did: "owing", lastConnectedAtMs: 0, lastTrafficAtMs: 0, owes: true),
    ])
    dialer.state.withLock { $0.fails = ["owing"] }
    let scheduler = scheduler(dialer)

    _ = await scheduler.sweepOnce()
    _ = await scheduler.sweepOnce()

    #expect(dialer.dials == ["owing", "old"])
  }

  @Test("an owing mailbox the sweep has dialled is due again by its period only")
  func sweptOwingWaitsItsPeriod() async {
    let dialer = FakeDialer(boxes: [
      MailboxActivity(did: "old", lastConnectedAtMs: -10 * day, lastTrafficAtMs: -10 * day),
      MailboxActivity(did: "owing", lastConnectedAtMs: 0, lastTrafficAtMs: 0, owes: true),
    ])
    dialer.state.withLock { $0.fails = ["owing"] }
    let scheduler = scheduler(dialer)

    for _ in 0..<4 { _ = await scheduler.sweepOnce() }

    #expect(dialer.dials == ["owing", "old"])
  }

  @Test("a mailbox whose dial failed is passed over while another is due")
  func failedIsPassedOver() async {
    let dialer = FakeDialer(boxes: [
      MailboxActivity(did: "gone", lastConnectedAtMs: -11 * day, lastTrafficAtMs: -11 * day),
      MailboxActivity(did: "other", lastConnectedAtMs: -9 * day, lastTrafficAtMs: -9 * day),
    ])
    dialer.state.withLock { $0.fails = ["gone"] }
    let scheduler = scheduler(dialer)

    _ = await scheduler.sweepOnce()
    // The fake dates every dial; this one did not come up
    dialer.state.withLock { state in
      state.boxes[0] = MailboxActivity(
        did: "gone", lastConnectedAtMs: -11 * day, lastTrafficAtMs: -11 * day)
    }
    _ = await scheduler.sweepOnce()

    #expect(dialer.dials == ["gone", "other"])
  }

  @Test("a mailbox a hit did not bring up is dialled by the sweep, though not yet due")
  func missedHitIsSwept() async {
    let dialer = FakeDialer(
      boxes: [MailboxActivity(did: "a", lastConnectedAtMs: 0, lastTrafficAtMs: 0)],
      owners: ["slot-a": "a"])
    dialer.state.withLock { $0.fails = ["a"] }
    let scheduler = scheduler(dialer)

    let owed = await scheduler.hits(["slot-a"])
    dialer.state.withLock { $0.fails = [] }
    _ = await scheduler.sweepOnce()

    #expect(owed == ["slot-a"])
    #expect(dialer.dials == ["a", "a"])
  }

  @Test("sweepOnce dials one due mailbox and no other")
  func sweepOnce() async {
    let dialer = FakeDialer(boxes: [
      MailboxActivity(did: "m1", lastConnectedAtMs: -10 * day, lastTrafficAtMs: -10 * day),
      MailboxActivity(did: "m2", lastConnectedAtMs: 0, lastTrafficAtMs: 0),
    ])
    let scheduler = scheduler(dialer)

    let swept = await scheduler.sweepOnce()

    #expect(swept == "m1")
    #expect(dialer.dials == ["m1"])
  }

  @Test("only the sweep dials as the sweep: a send, a pin and a wake do not")
  func sweepDialsAsItsOwn() async {
    let dialer = FakeDialer(
      boxes: [MailboxActivity(did: "m1", lastConnectedAtMs: -10 * day, lastTrafficAtMs: -10 * day)],
      owners: ["slot-a": "a"])
    let scheduler = scheduler(dialer)

    _ = await scheduler.send("s")
    await scheduler.pin("p")
    _ = await scheduler.hits(["slot-a"])
    _ = await scheduler.sweepOnce()

    #expect(dialer.state.withLock { $0.swept } == ["m1"])
  }

  @Test("a mailbox the app leaves alone is dialled by neither a wake nor the sweep, and stays owed")
  func leftAlone() async {
    let dialer = FakeDialer(
      boxes: [MailboxActivity(did: "a", lastConnectedAtMs: -10 * day, lastTrafficAtMs: -10 * day)],
      owners: ["slot-a": "a"])
    dialer.state.withLock { $0.leftAlone = ["a"] }
    let scheduler = scheduler(dialer)

    let owed = await scheduler.hits(["slot-a"])
    _ = await scheduler.sweepOnce()
    #expect(owed == ["slot-a"])
    #expect(dialer.dials.isEmpty)

    dialer.state.withLock { $0.leftAlone = [] }
    _ = await scheduler.sweepOnce()
    #expect(dialer.state.withLock { $0.swept } == ["a"])
  }

  @Test(
    "a mailbox that waits for a link-up of its own is hung up and dialled as the sweep's, pinned, idle or up without this scheduler",
    arguments: ["pinned", "idle", "untracked"])
  func awaitingIsTakenWhileUp(link: String) async {
    let dialer = FakeDialer(boxes: [
      MailboxActivity(did: "a", lastConnectedAtMs: 0, lastTrafficAtMs: 0)
    ])
    let scheduler = scheduler(dialer)
    switch link {
    case "pinned": await scheduler.pin("a")
    case "idle": _ = await scheduler.send("a")
    default: dialer.state.withLock { _ = $0.up.insert("a") }
    }
    #expect(await scheduler.sweepOnce() == nil)

    dialer.state.withLock { $0.awaiting = ["a"] }

    #expect(await scheduler.sweepOnce() == "a")
    #expect(dialer.hangUps == ["a"])
    #expect(dialer.state.withLock { $0.swept } == ["a"])
    #expect(await scheduler.hot == ["a"])
  }

  @Test("the sweep takes a mailbox whose report is overdue, though it is not due by its link-ups")
  func overdueReportIsSwept() async {
    let dialer = FakeDialer(boxes: [
      MailboxActivity(did: "pair", lastConnectedAtMs: 0, lastTrafficAtMs: 0)
    ])
    let scheduler = scheduler(dialer)

    #expect(await scheduler.sweepOnce() == nil)
    dialer.state.withLock { $0.report = "pair" }

    #expect(await scheduler.sweepOnce() == "pair")
    #expect(dialer.state.withLock { $0.swept } == ["pair"])
  }
}
