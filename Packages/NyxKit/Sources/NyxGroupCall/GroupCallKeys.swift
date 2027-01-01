import Foundation
import NyxCallProtocol

/// Seals and opens key messages with the pairwise ratchet session of two seats. The one
/// implementation sits over `RatchetService`; `open` never resets a session, and a message `accept`
/// refuses changes nothing.
public protocol GroupCallKeyChannel: Sendable {
  func seal(_ plaintext: Data, for seatDid: String) async -> Data?
  func open(
    _ ciphertext: Data, from seatDid: String, accept: @escaping @Sendable (Data) -> Bool
  ) async -> Data?
}

/// A seat of another member in a call (`docs/protocols/group-calls.md`, "Seats"): the DID its
/// pseudonym is tagged for, whose pair session carries the keys, and the root of the member.
struct GroupCallSeat: Sendable, Equatable, CustomStringConvertible {
  let did: String
  let member: String

  /// Events that carry seats are printed in test failures and could be logged.
  var description: String { "GroupCallSeat(linked: \(did != member))" }
}

/// Who may take which seat in a call.
struct GroupCallRoster: Sendable, Equatable, CustomStringConvertible {
  /// The seats of the other members, seat DID to root.
  var seats: [String: String]
  /// The seats of our own account besides ours.
  var siblings: Set<String> = []

  var description: String { "GroupCallRoster(seats: \(seats.count), own: \(siblings.count))" }
}

/// Runs `GroupCallKeyPlan` against a room: it keeps the roster, turns data-channel packets into
/// keys, and does what the plan asks. A pair without a ratchet session gets no key and shows as
/// connecting until the ordinary `init` over the mediator has made one.
///
/// Every packet is `GroupCallPacket`: a message sealed in the ratchet session of the pair, or a
/// cover where the plan does not allow one, no member's seat tags the pid or the pair has no
/// session. A pid is shown, heard and given keys only after a message of it opened in the session
/// of the seat its tag maps to, and a seat that is not a root has to name the root the member's
/// signed list gives it. A seat of our own account gets cover only. A key is taken at index 0
/// only, and never from a pid after it left: a packet that was in flight at the leave would
/// otherwise undo the overwrite of its key.
actor GroupCallKeys {
  private var plan = GroupCallKeyPlan()
  private let media: any GroupCallMedia
  private let channel: any GroupCallKeyChannel
  private let secret: GroupCallSecret
  private let dcKey: Data
  private let callId: String
  private let ownPid: String
  private let ourSeat: String
  private var ourRoot: String
  private var roster: GroupCallRoster
  private let now: @Sendable () -> Int64
  private let provenChanged: @Sendable ([String: GroupCallSeat]) async -> Void
  /// Called once a need of this linked device has been sealed for a member's main seat.
  private let asked: @Sendable (_ pid: String, _ member: String) async -> Void
  private var members: [String: GroupCallSeat] = [:]
  /// The pids in the room that are seats of our own account.
  private var own: Set<String> = []
  /// Pids in the room that no roster seat tags, with whether each joined after us: a member or a
  /// device added later may claim them.
  private var unmapped: [String: Bool] = [:]
  private var published: [String: GroupCallSeat] = [:]
  /// Pids that left and have not joined again.
  private var left: Set<String> = []
  /// How often each pid left, so a packet opened across a leave is dropped.
  private var leaves: [String: Int] = [:]
  private var timer: Task<Void, Never>?

  init(
    media: any GroupCallMedia, channel: any GroupCallKeyChannel, secret: GroupCallSecret,
    callId: String, ownPid: String, ourSeat: String, ourRoot: String, roster: GroupCallRoster,
    provenChanged: @escaping @Sendable ([String: GroupCallSeat]) async -> Void = { _ in },
    asked: @escaping @Sendable (_ pid: String, _ member: String) async -> Void = { _, _ in },
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.media = media
    self.channel = channel
    self.secret = secret
    dcKey = secret.dcKey
    self.callId = callId
    self.ownPid = ownPid
    self.ourSeat = ourSeat
    self.ourRoot = ourRoot
    self.roster = roster
    self.provenChanged = provenChanged
    self.asked = asked
    self.now = now
  }

  /// Makes our first key, at index 0, and starts encrypting with it.
  func start() async {
    _ = await media.makeOwnKey(at: 0)
    await media.activateOwnKey(at: 0)
  }

  /// Makes the provider and our first key, then connects: a participant already in the room is
  /// announced as soon as the room is up, and it must find a key to send.
  func open(grant: GroupCallJoinGrant) async throws {
    await media.prepare(callId: callId, pid: ownPid)
    await start()
    try await media.connect(grant: grant)
  }

  /// Who may sit where from now on. A seat that is gone from it, one that moved to another member
  /// and one in `rekeyed`, whose own or whose member's identity key changed, are dropped like
  /// leavers, and the rest get a fresh key. One that is still listed, as a member's other device is
  /// after the member's DID moved, is looked at again at once and has to prove itself anew. A pid
  /// that no seat tags stays known, like any other, so a later roster may name it again: the move
  /// of a member's DID can reach the roster in two steps. A new seat may claim pids that were in
  /// the room before.
  func rosterChanged(_ next: GroupCallRoster, rekeyed: Set<String> = []) async {
    roster = next
    var again: [String] = []
    for (pid, seat) in members.sorted(by: { $0.key < $1.key }) {
      let isRekeyed = rekeyed.contains(seat.did) || rekeyed.contains(seat.member)
      guard next.seats[seat.did] != seat.member || isRekeyed else { continue }
      if next.seats[seat.did] != nil { again.append(pid) } else { unmapped[pid] = true }
      await drop(pid)
    }
    for pid in own.sorted() where ownSeat(pid) == nil {
      unmapped[pid] = true
      await drop(pid)
    }
    for pid in again { await peerJoined(pid) }
    for (pid, joined) in unmapped.sorted(by: { $0.key < $1.key }) {
      if ownSeat(pid) != nil {
        unmapped[pid] = nil
        await ownAppeared(pid)
      } else if let seat = map(pid) {
        unmapped[pid] = nil
        await apply(
          plan.handle(
            joined
              ? .peerJoined(pid, member: seat.member, now: now())
              : .peerPresent(pid, member: seat.member, now: now())))
      }
    }
    await publish()
  }

  /// Our DID in the group changed and the seat we sit under did not: what we seal from here on
  /// names the new one, so our key goes to every proven pid again and each is asked for its own.
  func rootMoved(to root: String) async {
    ourRoot = root
    await apply(plan.handle(.reconnected(now: now())))
  }

  private func drop(_ pid: String) async {
    members[pid] = nil
    own.remove(pid)
    // A packet of it that is being opened is dropped
    leaves[pid, default: 0] += 1
    await apply(plan.handle(.peerLeft(pid, now: now())))
  }

  func stop() {
    timer?.cancel()
    timer = nil
  }

  func peerPresent(_ pid: String) async { await appeared(pid, joined: false) }

  func peerJoined(_ pid: String) async { await appeared(pid, joined: true) }

  private func appeared(_ pid: String, joined: Bool) async {
    left.remove(pid)
    if ownSeat(pid) != nil { return await ownAppeared(pid) }
    guard let seat = map(pid) else {
      await note(pid, joined: joined)
      return
    }
    await apply(
      plan.handle(
        joined
          ? .peerJoined(pid, member: seat.member, now: now())
          : .peerPresent(pid, member: seat.member, now: now())))
    // A proof that came before the pid did counts now
    await publish()
  }

  private func ownAppeared(_ pid: String) async {
    guard pid != ownPid else { return }
    own.insert(pid)
    await apply(plan.handle(.own(pid, now: now())))
  }

  func peerLeft(_ pid: String) async {
    unmapped[pid] = nil
    left.insert(pid)
    leaves[pid, default: 0] += 1
    guard members.removeValue(forKey: pid) != nil || own.remove(pid) != nil else { return }
    await apply(plan.handle(.peerLeft(pid, now: now())))
    await publish()
  }

  /// The room was rejoined under our pid: what we know of it is compared with what it has now,
  /// then our key goes to every proven pid again and each is asked for its own.
  func reconnected(present: [String]) async {
    let here = Set(present)
    for pid in plan.presentPids where !here.contains(pid) { await peerLeft(pid) }
    for pid in unmapped.keys.sorted() where !here.contains(pid) { unmapped[pid] = nil }
    let known = Set(plan.presentPids).union(unmapped.keys)
    for pid in present.sorted() where !known.contains(pid) { await peerJoined(pid) }
    await apply(plan.handle(.reconnected(now: now())))
  }

  /// The frame cryptor could not open the media of `pid`.
  func keyFailed(_ pid: String) async {
    guard members[pid] != nil else { return }
    await apply(plan.handle(.keyFailed(pid, now: now())))
  }

  func received(_ packet: Data, from pid: String) async {
    let leavesBefore = leaves[pid, default: 0]
    guard !left.contains(pid),
      let body = GroupCallPacket.open(packet, key: dcKey, sender: pid, recipient: ownPid),
      !body.isEmpty, let seat = map(pid)
    else { return }
    // Judged where the pair's session is stored, so a message of another call, pseudonym or root
    // leaves nothing behind
    let call = callId
    let root = seat.did == seat.member ? nil : seat.member
    let opened = await channel.open(body, from: seat.did) {
      GroupCallDataMessage.isMessage($0, call: call, pid: pid, root: root)
    }
    guard let plain = opened, leaves[pid, default: 0] == leavesBefore,
      let message = GroupCallDataMessage.decode(plain)
    else { return }
    switch message {
    case .key(_, _, let index, let key):
      guard index == GroupCallKeyPlan.keyIndex else { return }
      await media.setKey(key, of: pid, at: index)
      guard leaves[pid, default: 0] == leavesBefore else {
        if left.contains(pid) { await media.dropKeys(of: pid) }
        return
      }
      await apply(plan.handle(.proved(pid, member: seat.member, now: now())))
      await apply(plan.handle(.keyReceived(from: pid)))
    case .need:
      await apply(plan.handle(.proved(pid, member: seat.member, now: now())))
      await apply(plan.handle(.needReceived(from: pid, now: now())))
    }
    await publish()
  }

  /// Runs what is due. Called by the timer, and by tests with their own clock.
  func tick() async {
    await apply(plan.handle(.tick(now: now())))
  }

  /// The DID of our own account `pid` was made for, ours included; nil for anybody else's.
  private func ownSeat(_ pid: String) -> String? {
    GroupCallPid.member(of: pid, secret: secret, roster: [ourSeat] + roster.siblings.sorted())
  }

  /// The seat `pid` is tagged for, remembered; nil for our own pid, for a seat of our own account
  /// and for a pid no seat of the roster tags.
  private func map(_ pid: String) -> GroupCallSeat? {
    if let seat = members[pid] { return seat }
    guard pid != ownPid, ownSeat(pid) == nil,
      let did = GroupCallPid.member(of: pid, secret: secret, roster: Array(roster.seats.keys)),
      let member = roster.seats[did]
    else { return nil }
    let seat = GroupCallSeat(did: did, member: member)
    members[pid] = seat
    return seat
  }

  private func note(_ pid: String, joined: Bool) async {
    guard pid != ownPid else { return }
    unmapped[pid] = joined
    await sendCover(to: pid)
  }

  private func publish() async {
    let proven = Dictionary(
      uniqueKeysWithValues: plan.provenPids.compactMap { pid in members[pid].map { (pid, $0) } })
    guard proven != published else { return }
    published = proven
    await media.setProven(Set(proven.keys))
    await provenChanged(proven)
  }

  private func apply(_ effects: [GroupCallKeyPlan.Effect]) async {
    for effect in effects {
      switch effect {
      case .sendOwn(let pids, let index):
        // A switch that is pending is the key the others are about to be sent by the rotation, so
        // an asker gets that one.
        if let key = await currentKey(at: index) {
          for pid in pids {
            await send(.key(call: callId, pid: ownPid, index: index, key: key), to: pid)
          }
        } else {
          for pid in pids { await sendCover(to: pid) }
        }
      case .cover(let pids):
        for pid in pids { await sendCover(to: pid) }
      case .ratchetAndSend(let pids, _):
        if let step = await media.ratchetOwnKey() {
          await fanOut(.key(call: callId, pid: ownPid, index: step.index, key: step.key), to: pids)
        }
      case .rotate(let pids, let index):
        if let key = await media.makeOwnKey(at: index) {
          await fanOut(.key(call: callId, pid: ownPid, index: index, key: key), to: pids)
        }
      case .resend(let pids, let index):
        if let key = await currentKey(at: index) {
          await fanOut(.key(call: callId, pid: ownPid, index: index, key: key), to: pids)
        }
      case .activate(let index):
        await media.activateOwnKey(at: index)
      case .dropKeys(let pid):
        await media.dropKeys(of: pid)
      case .sendNeed(let pid):
        await send(.need(call: callId, pid: ownPid), to: pid)
      case .needRound(let pids):
        await fanOut(.need(call: callId, pid: ownPid), to: pids)
      }
    }
    schedule()
  }

  private func currentKey(at index: Int) async -> Data? {
    if let pending = await media.pendingOwnKey() { return pending }
    return await media.ownKey(at: index)
  }

  /// One packet to every pid in the room, mapped or not: `message` sealed for those of `pids` that
  /// can be sealed for, a cover for the rest, so the SFU sees the same fan-out
  /// whoever has a session.
  private func fanOut(_ message: GroupCallDataMessage, to pids: [String]) async {
    for pid in plan.presentPids + unmapped.keys.sorted() {
      if pids.contains(pid) {
        await send(message, to: pid)
      } else {
        await sendCover(to: pid)
      }
    }
  }

  private func send(_ message: GroupCallDataMessage, to pid: String) async {
    guard let seat = members[pid],
      let sealed = await channel.seal(
        message.encoded(root: ourSeat == ourRoot ? nil : ourRoot), for: seat.did),
      let packet = GroupCallPacket.seal(sealed, key: dcKey, sender: ownPid, recipient: pid)
    else {
      await sendCover(to: pid)
      return
    }
    try? await media.send(packet, to: pid)
    // An app from before device seats drops what a linked device sends, so an ask of ours that
    // stays unanswered is what shows it
    if case .need = message, ourSeat != ourRoot, seat.did == seat.member {
      await asked(pid, seat.member)
    }
  }

  private func sendCover(to pid: String) async {
    guard let packet = GroupCallPacket.seal(key: dcKey, sender: ownPid, recipient: pid) else {
      return
    }
    try? await media.send(packet, to: pid)
  }

  private func schedule() {
    timer?.cancel()
    guard let due = plan.nextDue else {
      timer = nil
      return
    }
    let wait = max(due - now(), 0)
    timer = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(wait))
      guard !Task.isCancelled else { return }
      await self?.tick()
    }
  }
}
