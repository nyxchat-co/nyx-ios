import Testing

@testable import NyxGroupCall

/// The first contact of the participants of a call, each with a plan of its own, over a channel
/// that takes `hop` for each message (`docs/protocols/group-calls.md`, "Keys"). The Android app runs
/// the same rows. In every row each key of a plan of today goes only to those who had proved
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
    var newcomerOf10 = false
    var otherOf10 = false
    let newcomerHears: Int64
    let otherHears: Int64
    var isLost: @Sendable (Exchange.Packet) -> Bool = { _ in false }
  }

  static let meetings: [Meeting] = [
    Meeting(
      testDescription: "1. N joins N", newcomerHears: 2 * hop + welcome, otherHears: 2 * hop),
    Meeting(
      testDescription: "2. N joins O", otherOf10: true, newcomerHears: 2 * hop + welcome,
      otherHears: 2 * hop),
    Meeting(
      testDescription: "3. O joins N", newcomerOf10: true, newcomerHears: 2 * hop + welcome,
      otherHears: hop),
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
    let a = Exchange.Party("a", of10: row.otherOf10)
    let b = Exchange.Party("b", of10: row.newcomerOf10)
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
    arguments: [(false, false), (false, true), (true, false)], 0..<5)
  func oneLost(of10: (newcomer: Bool, other: Bool), index: Int) {
    let room = Exchange()
    let a = Exchange.Party("a", of10: of10.other)
    let b = Exchange.Party("b", of10: of10.newcomer)
    room.isLost = { [unowned room] packet in
      room.packets.filter { $0.kind != .cover }.dropFirst(index).first == packet
    }
    room.enter(a)
    room.enter(b)
    room.pass(20_000)

    #expect(a.hears["b"] != nil)
    #expect(b.hears["a"] != nil)
  }

  /// The room can hand A the packet before it reports B, or drop it.
  @Test("4. B's need arrives before A knows B", arguments: [(true, hop), (false, 3 * hop)])
  func needBeforeThePid(proofIsKept: Bool, hears: Int64) {
    let room = Exchange()
    let a = Exchange.Party("a")
    let b = Exchange.Party("b")
    if !proofIsKept { room.isLost = { $0.from == "b" && $0.at == 0 } }
    room.parties = [a, b]
    room.handle(.peerPresent("a", member: "a", now: 0), by: b)
    room.pass(2 * Self.hop)
    let known = room.now
    room.handle(.peerJoined("b", member: "b", now: known), by: a)
    room.pass(20_000)

    #expect(b.hears["a"] == known + hears + Self.welcome)
    #expect(a.hears["b"] == known + 2 * Self.hop)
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
    room.packets.append(Exchange.Packet(from: "b", to: "a", kind: .need, at: at))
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
  enum Kind: Sendable { case key, need, cover }

  struct Packet: Sendable, Equatable {
    let from: String
    let to: String
    let kind: Kind
    let at: Int64
  }

  /// One seat in the room; `of10` gives it the plan of the 1.0 apps, and a silent one says nothing.
  final class Party {
    let pid: String
    let member: String
    var isSilent: Bool
    fileprivate var today: GroupCallKeyPlan?
    fileprivate var before: GroupCallKeyPlanOf10?
    /// Who proved themselves to us, and when the first key of each came.
    fileprivate(set) var proven: Set<String> = []
    fileprivate(set) var hears: [String: Int64] = [:]
    fileprivate(set) var effects: [(at: Int64, effect: GroupCallKeyPlan.Effect)] = []

    init(_ pid: String, member: String? = nil, of10: Bool = false, isSilent: Bool = false) {
      self.pid = pid
      self.member = member ?? pid
      self.isSilent = isSilent
      if of10 { before = GroupCallKeyPlanOf10() } else { today = GroupCallKeyPlan() }
    }
  }

  private static let step: Int64 = 10

  private(set) var now: Int64 = 0
  var packets: [Packet] = []
  var parties: [Party] = []
  var isLost: (Packet) -> Bool = { _ in false }

  /// `new` connects: it finds those in the room as present, in the order they came, and each of
  /// them sees it join. One that is `crossing` with it connected at the same moment, and each sees
  /// the other join. Our own old seat belongs to nobody on our roster, so no plan hears of it.
  func enter(_ new: Party, crossing: Party? = nil) {
    for there in parties where there.member != new.member {
      handle(
        there === crossing
          ? .peerJoined(there.pid, member: there.member, now: now)
          : .peerPresent(there.pid, member: there.member, now: now), by: new)
      handle(.peerJoined(new.pid, member: new.member, now: now), by: there)
    }
    parties.append(new)
  }

  func leave(_ party: Party) {
    parties.removeAll { $0 === party }
    for there in parties { handle(.peerLeft(party.pid, now: now), by: there) }
  }

  /// Moves the clock on by `ms`, brings each packet that is not lost one hop after it was sent and
  /// ticks every plan.
  func pass(_ ms: Int64) {
    let until = now + ms
    while now < until {
      now += Self.step
      for packet in packets
      where packet.at + GroupCallKeyExchangeTests.hop == now && packet.kind != .cover
        && !isLost(packet)
      {
        deliver(packet)
      }
      for party in parties { handle(.tick(now: now), by: party) }
    }
  }

  private func deliver(_ packet: Packet) {
    guard let to = parties.first(where: { $0.pid == packet.to }), !to.isSilent,
      let from = parties.first(where: { $0.pid == packet.from })
    else { return }
    to.proven.insert(from.pid)
    handle(.proved(from.pid, member: from.member, now: now), by: to)
    if packet.kind == .key {
      if to.hears[from.pid] == nil { to.hears[from.pid] = now }
      handle(.keyReceived(from: from.pid), by: to)
    } else {
      handle(.needReceived(from: from.pid, now: now), by: to)
    }
  }

  func handle(_ event: GroupCallKeyPlan.Event, by party: Party) {
    guard !party.isSilent else { return }
    for effect in party.today?.handle(event) ?? party.before?.handle(event) ?? [] {
      party.effects.append((now, effect))
      switch effect {
      case .sendOwn(let pids, _), .ratchetAndSend(let pids, _), .rotate(let pids, _),
        .resend(let pids, _):
        if party.today != nil {
          #expect(party.proven.isSuperset(of: pids), "14. a key went to a pid without a proof")
        }
        send(.key, from: party, to: pids)
      case .sendNeed(let pid): send(.need, from: party, to: [pid])
      case .needRound(let pids): send(.need, from: party, to: pids)
      case .cover(let pids): send(.cover, from: party, to: pids)
      case .dropKeys(let pid): party.hears[pid] = nil
      case .activate: break
      }
    }
  }

  private func send(_ kind: Kind, from party: Party, to pids: [String]) {
    packets += pids.map { Packet(from: party.pid, to: $0, kind: kind, at: now) }
  }
}
