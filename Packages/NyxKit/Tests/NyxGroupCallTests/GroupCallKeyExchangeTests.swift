import Testing

@testable import NyxGroupCall

/// The first contact of the participants of a call, each with a plan of its own, over a channel
/// that takes `hop` for each message (`docs/protocols/group-calls.md`, "Keys"). The Android app
/// runs the same rows. In every row each key of a plan of today goes only to those who had proved
/// themselves to it by then.
@Suite struct GroupCallKeyExchangeTests {
  /// One message through the SFU.
  static let hop: Int64 = 100
  /// A proven newcomer's welcome waits this long for others.
  static let welcome = GroupCallKeyPlan.joinBatchMs
  static let asked = GroupCallKeyPlan.missingKeyMs
  static let askedAgain = GroupCallKeyPlan.needRepeatMs

  struct Meeting: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var newcomer = Exchange.App.today
    var other = Exchange.App.today
    let newcomerHears: Int64
    let otherHears: Int64
    var isLost: @Sendable (Exchange.Packet) -> Bool = { _ in false }
  }

  static let meetings: [Meeting] = [
    Meeting(
      testDescription: "1. N joins N", newcomerHears: 2 * hop + welcome, otherHears: 2 * hop),
    Meeting(
      testDescription: "2. N joins O, iOS", other: .iOS10, newcomerHears: 2 * hop + welcome,
      otherHears: 2 * hop),
    Meeting(
      testDescription: "2. N joins O, Android", other: .android10,
      newcomerHears: 2 * hop + welcome, otherHears: 2 * hop),
    Meeting(
      testDescription: "3. O joins N, iOS", newcomer: .iOS10, newcomerHears: 2 * hop + welcome,
      otherHears: hop),
    Meeting(
      testDescription: "3. O joins N, Android", newcomer: .android10,
      newcomerHears: 2 * hop + welcome, otherHears: hop),
    Meeting(
      testDescription: "5. A's need to B missing", newcomerHears: 2 * hop + welcome,
      otherHears: 3 * hop + welcome, isLost: { $0.from == "a" && $0.kind == .need }),
    Meeting(
      testDescription: "6. Both blind needs lost", newcomerHears: asked + 2 * hop + welcome,
      otherHears: asked + 3 * hop + welcome, isLost: { $0.kind == .need && $0.at < asked }),
    Meeting(
      testDescription: "7. A's key to B lost after the proof",
      newcomerHears: asked + askedAgain + 2 * hop, otherHears: 2 * hop,
      isLost: { $0.from == "a" && $0.kind == .key && $0.at < asked }),
  ]

  @Test("a newcomer B and a participant A hear each other", arguments: meetings)
  func meeting(row: Meeting) {
    let room = Exchange()
    let a = Exchange.Party("a", row.other)
    let b = Exchange.Party("b", row.newcomer)
    room.isLost = row.isLost
    room.enter(a)
    room.enter(b)
    room.pass(20_000)

    #expect(b.hears["a"] == row.newcomerHears)
    #expect(a.hears["b"] == row.otherHears)
    if row.testDescription.hasPrefix("1.") {
      let kinds: [Exchange.Kind] = [.key, .need]
      for (from, kind) in ["a", "b"].flatMap({ from in kinds.map { (from, $0) } }) {
        #expect(room.packets.filter { $0.from == from && $0.kind == kind }.count == 1)
      }
    }
  }

  @Test(
    "whichever one message is lost, A and B hear each other in the end",
    arguments: [
      (Exchange.App.today, .today), (.today, .iOS10), (.today, .android10), (.iOS10, .today),
      (.android10, .today),
    ] as [(Exchange.App, Exchange.App)], 0..<5)
  func oneLost(apps: (newcomer: Exchange.App, other: Exchange.App), index: Int) {
    let room = Exchange()
    let a = Exchange.Party("a", apps.other)
    let b = Exchange.Party("b", apps.newcomer)
    room.isLost = { [unowned room] packet in
      room.packets.filter { $0.kind != .cover }.dropFirst(index).first == packet
    }
    room.enter(a)
    room.enter(b)
    room.pass(20_000)

    #expect(a.hears["b"] != nil)
    #expect(b.hears["a"] != nil)
  }

  struct Early: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var a = Exchange.App.today
    var b = Exchange.App.today
    /// The room hands A the packet before it reports B, or drops it.
    let isKept: Bool
    /// From the moment the room reports B to A.
    let bHears: Int64
    let aHears: Int64
  }

  static let earlyPackets: [Early] = [
    Early(testDescription: "N joins N, kept", isKept: true, bHears: hop + welcome, aHears: 2 * hop),
    Early(
      testDescription: "N joins N, dropped", isKept: false, bHears: 3 * hop + welcome,
      aHears: 2 * hop),
    Early(
      testDescription: "N joins O, iOS, dropped", a: .iOS10, isKept: false,
      bHears: 3 * hop + welcome, aHears: 2 * hop),
    // Android 1.0 sends no `need` of its own then, so its welcome is what proves it to B
    Early(
      testDescription: "N joins O, Android, kept", a: .android10, isKept: true,
      bHears: hop + welcome, aHears: 2 * hop + welcome),
    Early(
      testDescription: "O joins N, iOS, kept", b: .iOS10, isKept: true, bHears: hop + welcome,
      aHears: -hop),
    Early(
      testDescription: "O joins N, iOS, dropped", b: .iOS10, isKept: false,
      bHears: 3 * hop + welcome, aHears: 2 * hop),
    Early(
      testDescription: "O joins N, Android, kept", b: .android10, isKept: true,
      bHears: hop + welcome, aHears: -hop),
    Early(
      testDescription: "O joins N, Android, dropped", b: .android10, isKept: false,
      bHears: 3 * hop + welcome, aHears: 2 * hop),
  ]

  @Test("4. B's first packet arrives before A knows B", arguments: earlyPackets)
  func packetBeforeThePid(row: Early) {
    let room = Exchange()
    let a = Exchange.Party("a", row.a)
    let b = Exchange.Party("b", row.b)
    if !row.isKept { room.isLost = { $0.from == "b" && $0.at == 0 } }
    room.enter(a)
    room.enter(b, seenAfter: 2 * Self.hop)
    let known = room.now + 2 * Self.hop
    room.pass(20_000)

    #expect(b.hears["a"] == known + row.bHears)
    #expect(a.hears["b"] == known + row.aHears)
  }

  @Test(
    "a 1.0 joiner's key arrives before the join event, and the welcome is lost",
    arguments: [Exchange.App.iOS10, .android10])
  func earlyKeyAndNoWelcome(app: Exchange.App) {
    let room = Exchange()
    let a = Exchange.Party("a")
    let b = Exchange.Party("b", app)
    room.isLost = { $0.from == "a" && $0.kind == .key && $0.at < Self.asked }
    room.enter(a)
    room.enter(b, seenAfter: 2 * Self.hop)
    room.pass(30_000)

    #expect(b.hears["a"] == Self.asked + Self.askedAgain + 2 * Self.hop)
    #expect(a.isHearing(b))
  }

  /// B turns its key for D's leave while A waits with its own.
  @Test(
    "a 1.0 joiner's key arrives before the join event, and a rotation is pending",
    arguments: [Exchange.App.iOS10, .android10])
  func earlyKeyAndRotationPending(app: Exchange.App) {
    let room = Exchange()
    let a = Exchange.Party("a")
    let (c, d) = (Exchange.Party("c"), Exchange.Party("d"))
    let b = Exchange.Party("b", app)
    for party in [a, c, d] { room.enter(party) }
    room.pass(20_000)
    room.reportsFailures = true
    room.leave(c)
    room.pass(1_000)
    room.enter(b, seenAfter: 2 * Self.hop)
    room.pass(1_500)
    room.leave(d)
    room.pass(30_000)

    #expect(b.isHearing(a))
    #expect(a.isHearing(b))
  }

  @Test(
    "a pair whose data is lost for 15 s asks again once one of them reconnects",
    arguments: [Exchange.App.today, .iOS10, .android10])
  func reconnectedAfterSilence(other: Exchange.App) {
    let room = Exchange()
    let a = Exchange.Party("a", other)
    let b = Exchange.Party("b")
    room.isLost = { $0.at < 15_000 }
    room.enter(a)
    room.enter(b)
    room.pass(15_000)
    room.handle(.reconnected(now: room.now), by: b)
    room.pass(20_000)

    #expect(a.isHearing(b))
    #expect(b.isHearing(a))
  }

  /// Two people on 1.0 are left out, and with a message lost all who listen on 1.0: it forgets a
  /// key that fails within 5 s of its last `need`, whoever sent it.
  @Test(
    "in a random call of three to five people who come, leave and return nobody is without a key at the end",
    arguments: [Exchange.App.today, .iOS10, .android10], 0..<20)
  func randomCalls(old: Exchange.App, block: UInt64) {
    for seed in (block * 20)..<(block * 20 + 20) {
      let whole = RandomCall(seed: seed, old: old, losing: nil)
      #expect(whole.deafPairs() == [], "seed \(seed), nothing lost")
      var dice = SeededDice(seed: seed)
      let lost = Int.random(in: 0...whole.room.sealedCount, using: &dice)
      #expect(
        RandomCall(seed: seed, old: old, losing: lost).deafPairs(listeningOn: [.today]) == [],
        "seed \(seed), message \(lost) lost")
    }
  }

  @Test("8. Two newcomers B and C at once", arguments: [false, true])
  func twoNewcomers(bothJoined: Bool) {
    let room = Exchange()
    let (a, b, c) = (Exchange.Party("a"), Exchange.Party("b"), Exchange.Party("c"))
    room.enter(a)
    room.enter(b)
    room.enter(c, crossing: bothJoined ? b : nil)
    room.pass(10_000)

    let first = 2 * Self.hop
    #expect(a.effects.filter { Self.isRatchet($0.effect) }.count == 1)
    #expect(a.hears == ["b": first, "c": first])
    #expect(b.hears == ["a": first + Self.welcome, "c": first + (bothJoined ? Self.welcome : 0)])
    #expect(c.hears == ["a": first + Self.welcome, "b": first + Self.welcome])
  }

  @Test("9. B returns under a new pid")
  func returnsUnderANewPid() {
    let room = Exchange()
    let a = Exchange.Party("a")
    let old = Exchange.Party("b1", member: "b")
    let new = Exchange.Party("b2", member: "b")
    room.enter(a)
    room.enter(old)
    room.pass(20_000)

    // The SFU drops the old seat, which is dead by now, after it let the new one in
    old.isSilent = true
    let at = room.now
    room.enter(new)
    room.pass(1_000)
    room.leave(old)
    room.pass(10_000)

    #expect(new.hears["a"] == at + 2 * Self.hop + Self.welcome)
    #expect(a.hears["b2"] == at + 2 * Self.hop)
    let rotations = a.effects.filter { Self.isRotation($0.effect) }
    #expect(rotations.map(\.effect) == [.rotate(to: ["b2"], index: 0)])
    #expect(rotations.map(\.at) == [at + 1_000 + GroupCallKeyPlan.leaveBatchMs])
  }

  /// Each leaver is one more reason to wait, up to ten seconds.
  @Test(
    "10. A rotation is pending at A when B proves",
    arguments: [(1, 2_000 + hop), (4, asked + 2 * hop)])
  func rotationPending(leavers: Int, hears: Int64) {
    let room = Exchange()
    let a = Exchange.Party("a")
    let leaving = (1...leavers).map { Exchange.Party("c\($0)") }
    room.enter(a)
    for party in leaving { room.enter(party) }
    room.pass(20_000)
    let welcomes = a.effects.filter { Self.isRatchet($0.effect) }.count

    room.leave(leaving[0])
    room.pass(1_000)
    let b = Exchange.Party("b")
    let at = room.now
    room.enter(b)
    for party in leaving.dropFirst() {
      room.pass(1_000)
      room.leave(party)
    }
    room.pass(15_000)

    #expect(a.effects.filter { Self.isRatchet($0.effect) }.count == welcomes)
    #expect(a.effects.last { Self.isRotation($0.effect) }?.effect == .rotate(to: ["b"], index: 0))
    #expect(a.hears["b"] == at + 2 * Self.hop)
    #expect(b.hears["a"] == at + hears)
  }

  @Test("11. A silent pid of a member, present first")
  func silentPid() {
    let room = Exchange()
    let silent = Exchange.Party("y", isSilent: true)
    let b = Exchange.Party("b")
    room.enter(silent)
    room.enter(b)
    room.pass(60_000)
    room.leave(silent)
    room.pass(20_000)

    #expect(room.packets.map(\.kind) == Array(repeating: .need, count: 3))
    #expect(!b.effects.contains { Self.isRotation($0.effect) })
  }

  @Test("12. 9 silent pids of member Y present, then the real Y", arguments: [true, false])
  func silentPidsThenTheMember(isPresent: Bool) {
    let room = Exchange()
    let y = Exchange.Party("y")
    let b = Exchange.Party("b")
    for n in 1...9 { room.enter(Exchange.Party("y\(n)", member: "y", isSilent: true)) }
    if isPresent { room.enter(y) }
    room.enter(b)
    if !isPresent { room.enter(y) }
    room.pass(20_000)

    let toSilent = room.packets.filter { $0.from == "b" && $0.to != "y" }
    #expect(toSilent.filter { $0.kind == .need }.count == 8)
    #expect(!toSilent.contains { $0.kind == .key })
    #expect(y.hears["b"] == 2 * Self.hop + (isPresent ? 0 : Self.welcome))
    #expect(b.hears["y"] == 3 * Self.hop + Self.welcome)
  }

  @Test("13. A pid proves after 40 s")
  func provesLate() {
    let room = Exchange()
    let (a, b) = (Exchange.Party("a"), Exchange.Party("b"))
    room.isLost = { $0.at < 40_000 }
    room.enter(a)
    room.enter(b)
    room.pass(40_000)
    #expect(!room.packets.contains { $0.kind == .key })

    let at = room.now
    room.send(.need, from: b, to: ["a"])
    room.pass(20_000)

    #expect(b.hears["a"] == at + 2 * Self.hop + Self.welcome)
    #expect(a.hears["b"] == at + 3 * Self.hop + Self.welcome)
  }

  private static func isRatchet(_ effect: GroupCallKeyPlan.Effect) -> Bool {
    if case .ratchetAndSend = effect { true } else { false }
  }

  private static func isRotation(_ effect: GroupCallKeyPlan.Effect) -> Bool {
    if case .rotate = effect { true } else { false }
  }
}

/// A room of plans on one clock. A key of a plan of today that goes to a pid which has not proved
/// itself to it fails the test.
final class Exchange {
  enum App: Sendable { case today, iOS10, android10 }

  enum Kind: Sendable { case key, need, cover }

  struct Packet: Sendable, Equatable {
    /// Its place among the messages of the room, covers left out.
    let number: Int
    let from: String
    let to: String
    let kind: Kind
    let at: Int64
    fileprivate let arrives: Int64
    /// The generation of the sender's key it carries.
    fileprivate let generation: Int
  }

  /// One seat in the room; a silent one says nothing.
  final class Party {
    let pid: String
    let member: String
    let app: App
    var isSilent: Bool
    /// Whether the room hands it data of a pid it has not reported yet.
    let keepsEarlyData: Bool
    fileprivate var plan: any ExchangePlan
    /// Who proved themselves to us, and when the first key of each came.
    fileprivate(set) var proven: Set<String> = []
    fileprivate(set) var hears: [String: Int64] = [:]
    fileprivate(set) var effects: [(at: Int64, effect: GroupCallKeyPlan.Effect)] = []
    fileprivate var known: Set<String> = []
    fileprivate var gone: Set<String> = []
    /// The generation of its own key it encrypts with, and the one it is about to.
    fileprivate var generation = 0
    fileprivate var pending: Int?
    fileprivate var held: [String: Int] = [:]
    fileprivate var failing: Set<String> = []
    fileprivate var enteredAt: Int64 = 0

    init(
      _ pid: String, _ app: App = .today, member: String? = nil, isSilent: Bool = false,
      keepsEarlyData: Bool = true
    ) {
      self.pid = pid
      self.app = app
      self.member = member ?? pid
      self.isSilent = isSilent
      self.keepsEarlyData = keepsEarlyData
      plan =
        switch app {
        case .today: GroupCallKeyPlan()
        case .iOS10: GroupCallKeyPlanOf10()
        case .android10: GroupCallKeyPlanOfAndroid10()
        }
    }

    /// Whether we hold the key `other` encrypts with now.
    func isHearing(_ other: Party) -> Bool { held[other.pid] == other.generation }
  }

  private(set) var now: Int64 = 0
  private(set) var packets: [Packet] = []
  private(set) var parties: [Party] = []
  /// How many messages were sent, covers left out.
  private(set) var sealedCount = 0
  private var inFlight: [Packet] = []
  private var scheduled: [(at: Int64, action: () -> Void)] = []
  var isLost: (Packet) -> Bool = { _ in false }
  var hop: () -> Int64 = { GroupCallKeyExchangeTests.hop }
  /// Whether a plan hears once that the media of a pid stopped opening, as the frame cryptor says.
  var reportsFailures = false

  /// `new` connects: it finds those in the room as present, in the order they came, and each of
  /// them sees it join, at once or `seenAfter` later. One that is `crossing` with it connected at
  /// the same moment, and each sees the other join. Our own old seat belongs to nobody on our
  /// roster, so no plan hears of it.
  func enter(_ new: Party, crossing: Party? = nil, seenAfter: Int64 = 0) {
    new.enteredAt = now
    for there in parties where there.member != new.member {
      handle(
        there === crossing
          ? .peerJoined(there.pid, member: there.member, now: now)
          : .peerPresent(there.pid, member: there.member, now: now), by: new)
      report(after: seenAfter, to: there) { .peerJoined(new.pid, member: new.member, now: $0) }
    }
    parties.append(new)
  }

  func leave(_ party: Party, seenAfter: Int64 = 0) {
    parties.removeAll { $0 === party }
    for there in parties where there.member != party.member {
      report(after: seenAfter, to: there) { .peerLeft(party.pid, now: $0) }
    }
  }

  private func report(
    after ms: Int64, to party: Party, _ event: @escaping (Int64) -> GroupCallKeyPlan.Event
  ) {
    guard ms > 0 else { return handle(event(now), by: party) }
    schedule(after: ms) { [unowned self] in
      if parties.contains(where: { $0 === party }) { handle(event(now), by: party) }
    }
  }

  func schedule(after ms: Int64, _ action: @escaping () -> Void) {
    scheduled.append((now + ms, action))
  }

  /// Moves the clock on by `ms`, from one thing that is due to the next.
  func pass(_ ms: Int64) {
    let until = now + ms
    while now < until {
      let due =
        inFlight.map(\.arrives) + scheduled.map(\.at) + parties.compactMap { $0.plan.nextDue }
      now = min(until, max(now + 1, due.min() ?? until))
      let actions = scheduled.filter { $0.at <= now }
      scheduled.removeAll { $0.at <= now }
      for (_, action) in actions { action() }
      let arrived = inFlight.filter { $0.arrives <= now }
      inFlight.removeAll { $0.arrives <= now }
      for packet in arrived where !isLost(packet) { deliver(packet) }
      for party in parties { handle(.tick(now: now), by: party) }
      if reportsFailures { reportFailures() }
    }
  }

  private func deliver(_ packet: Packet) {
    guard let to = parties.first(where: { $0.pid == packet.to }), !to.isSilent,
      let from = parties.first(where: { $0.pid == packet.from }), !to.gone.contains(from.pid),
      to.keepsEarlyData || to.known.contains(from.pid)
    else { return }
    to.proven.insert(from.pid)
    handle(.proved(from.pid, member: from.member, now: now), by: to)
    if packet.kind == .key {
      if to.hears[from.pid] == nil { to.hears[from.pid] = now }
      to.held[from.pid] = packet.generation
      handle(.keyReceived(from: from.pid), by: to)
    } else {
      handle(.needReceived(from: from.pid, now: now), by: to)
    }
  }

  private func reportFailures() {
    for party in parties {
      for other in parties where party.known.contains(other.pid) {
        if party.isHearing(other) {
          party.failing.remove(other.pid)
        } else if party.failing.insert(other.pid).inserted {
          handle(.keyFailed(other.pid, now: now), by: party)
        }
      }
    }
  }

  func handle(_ event: GroupCallKeyPlan.Event, by party: Party) {
    switch event {
    case .peerPresent(let pid, _, _), .peerJoined(let pid, _, _): party.known.insert(pid)
    case .peerLeft(let pid, _):
      party.known.remove(pid)
      party.gone.insert(pid)
    default: break
    }
    guard !party.isSilent else { return }
    for effect in party.plan.handle(event) {
      party.effects.append((now, effect))
      switch effect {
      case .rotate(let pids, _):
        party.pending = party.generation + 1
        sendKey(of: party, to: pids)
      case .sendOwn(let pids, _), .ratchetAndSend(let pids, _), .resend(let pids, _):
        sendKey(of: party, to: pids)
      case .sendNeed(let pid): send(.need, from: party, to: [pid])
      case .needRound(let pids): send(.need, from: party, to: pids)
      case .cover(let pids): send(.cover, from: party, to: pids)
      case .dropKeys(let pid):
        party.hears[pid] = nil
        party.held[pid] = nil
      case .activate:
        party.generation = party.pending ?? party.generation
        party.pending = nil
      }
    }
  }

  private func sendKey(of party: Party, to pids: [String]) {
    if party.app == .today, !party.proven.isSuperset(of: pids) {
      Issue.record("14. \(party.pid) sent its key to a pid without a proof")
    }
    send(.key, from: party, to: pids)
  }

  /// The room keeps the order of what one party sends another.
  func send(_ kind: Kind, from party: Party, to pids: [String]) {
    for pid in pids {
      let behind = inFlight.last { $0.from == party.pid && $0.to == pid }?.arrives ?? 0
      let packet = Packet(
        number: sealedCount, from: party.pid, to: pid, kind: kind, at: now,
        arrives: max(now + hop(), behind), generation: party.pending ?? party.generation)
      packets.append(packet)
      guard kind != .cover else { continue }
      sealedCount += 1
      inFlight.append(packet)
    }
  }
}

protocol ExchangePlan {
  mutating func handle(_ event: GroupCallKeyPlan.Event) -> [GroupCallKeyPlan.Effect]
  var nextDue: Int64? { get }
}

extension GroupCallKeyPlan: ExchangePlan {}
extension GroupCallKeyPlanOf10: ExchangePlan {}
extension GroupCallKeyPlanOfAndroid10: ExchangePlan {}

/// SplitMix64, so a run is the same every time.
struct SeededDice: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// A call played from a seed: three to five people, some on `old`, who come at any moment, may
/// leave and may return under a new pid, over a room with uneven delays that reports
/// each of them late.
private final class RandomCall {
  let room = Exchange()
  private let dice: Dice
  private var seats = 0

  private final class Dice {
    private var seeded: SeededDice

    init(seed: UInt64) { seeded = SeededDice(seed: seed) }

    func roll(_ range: ClosedRange<Int64>) -> Int64 { Int64.random(in: range, using: &seeded) }
  }

  init(seed: UInt64, old: Exchange.App, losing lost: Int?) {
    dice = Dice(seed: seed)
    room.reportsFailures = true
    room.isLost = { $0.number == lost }
    room.hop = { [dice] in dice.roll(50...200) }
    for person in 0..<Int(dice.roll(3...5)) {
      // At least one of each
      let app = person == 0 ? .today : person == 1 || dice.roll(0...1) == 0 ? old : .today
      let comes = dice.roll(0...2) == 0 ? dice.roll(0...20_000) : dice.roll(0...400)
      let seat = seat(of: person, app)
      come(seat, after: comes)
      guard dice.roll(0...1) == 0 else { continue }
      let leaves = comes + dice.roll(200...15_000)
      room.schedule(after: leaves) { [room, dice] in
        room.leave(seat, seenAfter: dice.roll(1...150))
      }
      if dice.roll(0...2) > 0 {
        come(self.seat(of: person, app), after: leaves + dice.roll(1...6_000))
      }
    }
    room.pass(100_000)
  }

  /// The pairs that do not hear each other, of which one at least is on the plan of today.
  func deafPairs(listeningOn apps: Set<Exchange.App> = [.today, .iOS10, .android10]) -> [String] {
    room.parties.filter { apps.contains($0.app) }.flatMap { party in
      room.parties.filter {
        $0 !== party && (party.app == .today || $0.app == .today) && !party.isHearing($0)
      }.map { "\(party.app) \(party.pid) does not hear \($0.app) \($0.pid)" }
    }
  }

  private func seat(of person: Int, _ app: Exchange.App) -> Exchange.Party {
    seats += 1
    let keepsEarlyData = app == .today ? dice.roll(0...1) == 0 : app == .android10
    return Exchange.Party(
      "\(person).\(seats)", app, member: "\(person)", keepsEarlyData: keepsEarlyData)
  }

  private func come(_ seat: Exchange.Party, after ms: Int64) {
    room.schedule(after: ms) { [room, dice] in
      let justCame = room.parties.last { $0.enteredAt > room.now - 100 }
      room.enter(
        seat, crossing: dice.roll(0...1) == 0 ? justCame : nil, seenAfter: dice.roll(1...150))
    }
  }
}
