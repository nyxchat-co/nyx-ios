import Foundation
import NyxCallProtocol

/// Seals and opens key messages with the pairwise ratchet session of two members. The one
/// implementation sits over `RatchetService`; `open` never creates or resets a session.
public protocol GroupCallKeyChannel: Sendable {
  func seal(_ plaintext: Data, for memberDid: String) async -> Data?
  func open(_ ciphertext: Data, from memberDid: String) async -> Data?
}

/// Runs `GroupCallKeyPlan` against a room: it keeps the roster, turns data-channel packets into
/// keys, and does what the plan asks. A pair without a ratchet session gets no key and shows as
/// connecting until the ordinary `init` over the mediator has made one.
///
/// Every packet is `GroupCallPacket`: a message sealed in the ratchet session of the pair, or a
/// cover where the plan does not allow one, no member tags the pid or the pair has no session. A
/// pid is shown, heard and given keys only after a message of it opened in the session of the
/// member its tag maps to. A key is taken at index 0 only, and never from a pid after it left: a
/// packet that was in flight at the leave would otherwise undo the overwrite of its key.
actor GroupCallKeys {
  private var plan = GroupCallKeyPlan()
  private let media: any GroupCallMedia
  private let channel: any GroupCallKeyChannel
  private let secret: GroupCallSecret
  private let dcKey: Data
  private let callId: String
  private let ownPid: String
  /// The members the group has now, ours excluded.
  private var roster: [String]
  private let now: @Sendable () -> Int64
  private let provenChanged: @Sendable ([String: String]) async -> Void
  private var members: [String: String] = [:]
  /// Pids in the room that no roster member tags, with whether each joined after us: a member
  /// added to the group later may claim them.
  private var unmapped: [String: Bool] = [:]
  private var published: [String: String] = [:]
  /// Pids that left and have not joined again.
  private var left: Set<String> = []
  /// How often each pid left, so a packet opened across a leave is dropped.
  private var leaves: [String: Int] = [:]
  private var timer: Task<Void, Never>?

  init(
    media: any GroupCallMedia, channel: any GroupCallKeyChannel, secret: GroupCallSecret,
    callId: String, ownPid: String, roster: [String],
    provenChanged: @escaping @Sendable ([String: String]) async -> Void = { _ in },
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.media = media
    self.channel = channel
    self.secret = secret
    dcKey = secret.dcKey
    self.callId = callId
    self.ownPid = ownPid
    self.roster = roster
    self.provenChanged = provenChanged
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

  /// The members the group has now, ours excluded. A member that is gone from it is dropped like
  /// a leaver: its pids map to nothing from here on, and the rest get a fresh key. A member that
  /// is new to it may claim pids that were in the room before.
  func membersChanged(_ current: Set<String>) async {
    roster = Array(current)
    for (pid, member) in members.sorted(by: { $0.key < $1.key }) where !current.contains(member) {
      members[pid] = nil
      await apply(plan.handle(.peerLeft(pid, now: now())))
    }
    for (pid, joined) in unmapped.sorted(by: { $0.key < $1.key }) {
      guard let member = map(pid) else { continue }
      unmapped[pid] = nil
      await apply(
        plan.handle(
          joined
            ? .peerJoined(pid, member: member, now: now())
            : .peerPresent(pid, member: member, now: now())))
    }
    await publish()
  }

  func stop() {
    timer?.cancel()
    timer = nil
  }

  func peerPresent(_ pid: String) async {
    left.remove(pid)
    guard let member = map(pid) else {
      await note(pid, joined: false)
      return
    }
    await apply(plan.handle(.peerPresent(pid, member: member, now: now())))
    // A proof that came before the pid did counts now
    await publish()
  }

  func peerJoined(_ pid: String) async {
    left.remove(pid)
    guard let member = map(pid) else {
      await note(pid, joined: true)
      return
    }
    await apply(plan.handle(.peerJoined(pid, member: member, now: now())))
    await publish()
  }

  func peerLeft(_ pid: String) async {
    unmapped[pid] = nil
    left.insert(pid)
    leaves[pid, default: 0] += 1
    guard members.removeValue(forKey: pid) != nil else { return }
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
      !body.isEmpty, let member = map(pid),
      let plain = await channel.open(body, from: member),
      leaves[pid, default: 0] == leavesBefore,
      let message = GroupCallDataMessage.decode(plain)
    else { return }
    switch message {
    case .key(let call, let senderPid, let index, let key):
      guard call == callId, senderPid == pid, index == GroupCallKeyPlan.keyIndex else { return }
      await media.setKey(key, of: pid, at: index)
      guard leaves[pid, default: 0] == leavesBefore else {
        if left.contains(pid) { await media.dropKeys(of: pid) }
        return
      }
      await apply(plan.handle(.proved(pid, member: member, now: now())))
      await apply(plan.handle(.keyReceived(from: pid)))
    case .need(let call, let senderPid):
      guard call == callId, senderPid == pid else { return }
      await apply(plan.handle(.proved(pid, member: member, now: now())))
      await apply(plan.handle(.needReceived(from: pid, now: now())))
    }
    await publish()
  }

  /// Runs what is due. Called by the timer, and by tests with their own clock.
  func tick() async {
    await apply(plan.handle(.tick(now: now())))
  }

  /// The member `pid` is tagged for, remembered; nil for our own pid and for a pid no member of
  /// the roster tags.
  private func map(_ pid: String) -> String? {
    if let member = members[pid] { return member }
    guard pid != ownPid, let member = GroupCallPid.member(of: pid, secret: secret, roster: roster)
    else { return nil }
    members[pid] = member
    return member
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
    guard let member = members[pid],
      let sealed = await channel.seal(message.encoded(), for: member),
      let packet = GroupCallPacket.seal(sealed, key: dcKey, sender: ownPid, recipient: pid)
    else {
      await sendCover(to: pid)
      return
    }
    try? await media.send(packet, to: pid)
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
