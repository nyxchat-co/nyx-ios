import Foundation

/// When and to whom a participant sends its media key (`docs/protocols/group-calls.md`, "Keys").
/// It is a value that takes events with a clock reading and returns what to do, so the timing
/// rules are tested without a room or a timer.
///
/// A pid is proven when a data message from it opened in the ratchet session of the member its tag
/// maps to. Only a proven pid is ever sent our key; what goes to a pid before that is a blind
/// `need`, at most `blindPerPid` for each pid and `blindBudget` outstanding per member, whose
/// further pids get a cover packet instead. What a pid cost is given back once it proves itself.
///
/// - Every pid is sent a `need` the moment it appears: it asks for the pid's key and proves us to
///   it. A joiner's key may have come before the room told us of it, and the SDK drops data from a
///   participant it does not know yet.
/// - A pid that was in the room before us is sent our key once it is proven.
/// - Everyone already there ratchets its key one step when a joiner is proven and sends the new
///   material to the joiner only. Proofs within 500 ms share one step; a joiner that proves
///   nothing causes none.
/// - When a participant that held our key leaves, everyone makes a fresh key, sends it to all
///   proven participants for index 0, where it replaces the old key in place (the SDK keeps the
///   sender cryptor at index 0; receivers apply it at once), and switches its own encryption 250 ms
///   later. Leaves within 3 s share one rotation, deferred at most 10 s.
/// - A participant whose key has not arrived is sent `need` again, 3 s after it appeared when it
///   was here before us and 5 s when it joined, then every 5 s. A `need` proves its sender, and is
///   answered at most once per 5 s per asker: the one that proved it, by what the proof brings.
/// - A proof that comes before the room reported its pid waits for that report; one of a pid that
///   left is never taken. A joiner proven that way is sent a `need` too, also when its key came
///   along: the `need` proves us to it, and a 1.0 joiner asks the unproven twice at most.
/// - After a reconnection our key and a `need` go to every proven pid, and a `need` to every other,
///   whose blind sends are counted anew.
/// - A seat of our own account gets cover packets only, one as it appears and one after a join
///   batch, as many as another participant gets messages. It counts as having held our key, so its
///   leave rotates it: the media node sees one pair like every other.
struct GroupCallKeyPlan: Sendable {
  static let ringSize = 16
  /// The sender cryptor stays at this key index; a rotation replaces the key in place.
  static let keyIndex = 0
  static let joinBatchMs: Int64 = 500
  static let leaveBatchMs: Int64 = 3_000
  static let leaveMaxDeferMs: Int64 = 10_000
  static let activateDelayMs: Int64 = 250
  static let missingKeyMs: Int64 = 3_000
  static let needRepeatMs: Int64 = 5_000
  static let needAnswerMs: Int64 = 5_000
  static let blindBudget = 8
  static let blindPerPid = 3

  enum Event: Sendable, Equatable {
    /// Already in the room when we arrived, mapped to `member` by its tag.
    case peerPresent(String, member: String, now: Int64)
    /// Joined while we were in the room.
    case peerJoined(String, member: String, now: Int64)
    case peerLeft(String, now: Int64)
    /// A seat of our own account, new in the room or now known as one.
    case own(String, now: Int64)
    /// A message of the pid opened in the ratchet session of its member.
    case proved(String, member: String, now: Int64)
    case keyReceived(from: String)
    case needReceived(from: String, now: Int64)
    /// The frame cryptor reports that the pid's key is missing or wrong.
    case keyFailed(String, now: Int64)
    /// The room was rejoined under the same pid and the peers were reconciled.
    case reconnected(now: Int64)
    case tick(now: Int64)
  }

  enum Effect: Sendable, Equatable {
    /// Send our key at `index` as it is now, to these pids and nobody else.
    case sendOwn(to: [String], index: Int)
    /// A packet with no message, where a sealed one is not allowed.
    case cover(to: [String])
    /// Move our key one step on its ratchet, then send the result at `index`. Everyone else in the
    /// room gets a cover.
    case ratchetAndSend(to: [String], index: Int)
    /// Make a fresh random key at `index` and send it. It is not used for encrypting until
    /// `.activate`. Everyone else in the room gets a cover.
    case rotate(to: [String], index: Int)
    /// Send our key at `index` as it is now. Everyone else in the room gets a cover.
    case resend(to: [String], index: Int)
    /// Send `need` to these pids. Everyone else in the room gets a cover.
    case needRound(to: [String])
    case activate(index: Int)
    case dropKeys(of: String)
    case sendNeed(to: String)
  }

  private struct Peer {
    let since: Int64
    var member: String?
    var hasKey = false
    var lastNeed: Int64?
    var proven = false
    /// The packet that proved it is still being handled: a `need` in it has its answer.
    var isProving = false
    /// The blind sends it cost its member.
    var blindNeeds = 0
    /// We sent our key to this pid, so it holds it: its leave needs a rotation.
    var holdsKey = false
    /// A joiner that is owed the ratchet step of a welcome.
    var awaitsWelcome = false
    /// When the second cover to a seat of our own goes.
    var coverDue: Int64?
  }

  var activeIndex: Int { Self.keyIndex }
  private var peers: [String: Peer] = [:]
  /// Proofs of pids the room has not reported yet: the member each opened for, and whether it
  /// brought a key.
  private var parked: [String: (member: String, hasKey: Bool)] = [:]
  private var blindSent: [String: Int] = [:]
  private var joiners: [String] = []
  private var joinDue: Int64?
  private var leaveFirst: Int64?
  private var leaveLast: Int64?
  private var pendingActivation: Int64?
  private var lastAnswer: [String: Int64] = [:]
  private var lastFailureNeed: [String: Int64] = [:]

  var presentPids: [String] { peers.keys.sorted() }
  var provenPids: [String] { peers.filter { $0.value.proven }.keys.sorted() }

  /// The clock reading at which `.tick` has something to do, or nil when nothing waits.
  var nextDue: Int64? {
    var due: [Int64] = []
    if let joinDue { due.append(joinDue) }
    if let leaveDue { due.append(leaveDue) }
    if let pendingActivation { due.append(pendingActivation) }
    due += peers.values.compactMap(\.coverDue)
    for peer in peers.values where !peer.hasKey {
      due.append((peer.lastNeed.map { $0 + Self.needRepeatMs }) ?? (peer.since + Self.missingKeyMs))
    }
    return due.min()
  }

  private var leaveDue: Int64? {
    guard let leaveFirst, let leaveLast else { return nil }
    return min(leaveLast + Self.leaveBatchMs, leaveFirst + Self.leaveMaxDeferMs)
  }

  mutating func handle(_ event: Event) -> [Effect] {
    switch event {
    case .peerPresent(let pid, let member, let now):
      var peer = peers[pid] ?? Peer(since: now)
      peer.member = member
      unpark(pid, into: &peer)
      let allowed = mayBlindSend(&peer)
      peers[pid] = peer
      if peer.proven { return sendOwn(to: pid, now: now) }
      return [allowed ? .sendNeed(to: pid) : .cover(to: [pid])]
    case .peerJoined(let pid, let member, let now):
      var peer = peers[pid] ?? Peer(since: now)
      peer.member = member
      unpark(pid, into: &peer)
      peer.lastNeed = now
      peer.awaitsWelcome = true
      let allowed = mayBlindSend(&peer)
      peers[pid] = peer
      if peer.proven { queueWelcome(pid, now: now) }
      return [allowed ? .sendNeed(to: pid) : .cover(to: [pid])]
    case .peerLeft(let pid, let now):
      parked[pid] = nil
      guard let peer = peers.removeValue(forKey: pid) else { return [] }
      joiners.removeAll { $0 == pid }
      lastAnswer[pid] = nil
      lastFailureNeed[pid] = nil
      if peer.holdsKey || peer.proven {
        if leaveFirst == nil { leaveFirst = now }
        leaveLast = now
      }
      return [.dropKeys(of: pid)]
    case .own(let pid, let now):
      var peer = peers[pid] ?? Peer(since: now)
      // Nothing is ever asked of it: its key would open nothing here
      peer.hasKey = true
      peer.holdsKey = true
      peer.coverDue = now + Self.joinBatchMs
      peers[pid] = peer
      return [.cover(to: [pid])]
    case .proved(let pid, let member, let now):
      guard var peer = peers[pid] else {
        parked[pid] = (member, parked[pid]?.hasKey ?? false)
        return []
      }
      let isFirst = !peer.proven
      peer.member = member
      peer.proven = true
      peer.isProving = isFirst
      giveBack(&peer)
      peers[pid] = peer
      guard isFirst else { return [] }
      guard peer.awaitsWelcome else { return sendOwn(to: pid, now: now) }
      queueWelcome(pid, now: now)
      return []
    case .keyReceived(let pid):
      peers[pid]?.hasKey = true
      peers[pid]?.isProving = false
      parked[pid]?.hasKey = true
      return []
    case .needReceived(let pid, let now):
      guard let peer = peers[pid] else { return [] }
      peers[pid]?.isProving = false
      if peer.isProving || peer.awaitsWelcome { return [] }
      if let last = lastAnswer[pid], now - last < Self.needAnswerMs { return [] }
      return sendOwn(to: pid, now: now)
    case .keyFailed(let pid, let now):
      // An unproven pid gets no key either way, and must not spend its member's blind sends. A
      // proven one is owed a key again, so the `need` repeats until one arrives.
      guard let peer = peers[pid], peer.proven else { return [] }
      peers[pid]?.hasKey = false
      if let last = lastFailureNeed[pid], now - last < Self.needRepeatMs { return [] }
      lastFailureNeed[pid] = now
      peers[pid]?.lastNeed = now
      return [.sendNeed(to: pid)]
    case .reconnected(let now):
      guard !peers.isEmpty else { return [] }
      let asked = presentPids.filter { mayAskAnew($0, now: now) }
      return [.resend(to: provenPids, index: activeIndex), .needRound(to: asked)]
    case .tick(let now):
      return tick(now)
    }
  }

  private mutating func unpark(_ pid: String, into peer: inout Peer) {
    guard let proof = parked.removeValue(forKey: pid), proof.member == peer.member else { return }
    peer.proven = true
    peer.hasKey = peer.hasKey || proof.hasKey
  }

  /// True when a message may be sealed for `peer` now: it is proven, or it and its member still
  /// have blind sends left, of which this takes one.
  private mutating func mayBlindSend(_ peer: inout Peer) -> Bool {
    if peer.proven { return true }
    guard let member = peer.member, peer.blindNeeds < Self.blindPerPid else { return false }
    let used = blindSent[member, default: 0]
    guard used < Self.blindBudget else { return false }
    blindSent[member] = used + 1
    peer.blindNeeds += 1
    return true
  }

  private mutating func giveBack(_ peer: inout Peer) {
    if let member = peer.member { blindSent[member, default: 0] -= peer.blindNeeds }
    peer.blindNeeds = 0
  }

  /// Whether `pid` may be sent a `need` on a new connection, where what it
  /// cost before is forgotten.
  private mutating func mayAskAnew(_ pid: String, now: Int64) -> Bool {
    guard var peer = peers[pid] else { return false }
    if !peer.proven {
      giveBack(&peer)
      peer.lastNeed = now
    }
    let allowed = mayBlindSend(&peer)
    peers[pid] = peer
    return allowed
  }

  private mutating func sendOwn(to pid: String, now: Int64) -> [Effect] {
    lastAnswer[pid] = now
    peers[pid]?.holdsKey = true
    return [.sendOwn(to: [pid], index: activeIndex)]
  }

  private mutating func queueWelcome(_ pid: String, now: Int64) {
    if leaveFirst != nil {
      peers[pid]?.awaitsWelcome = false
      return
    }
    lastAnswer[pid] = now
    if !joiners.contains(pid) { joiners.append(pid) }
    if joinDue == nil { joinDue = now + Self.joinBatchMs }
  }

  private mutating func served(_ pids: [String]) {
    for pid in pids {
      peers[pid]?.awaitsWelcome = false
      peers[pid]?.holdsKey = true
    }
  }

  private mutating func tick(_ now: Int64) -> [Effect] {
    var effects: [Effect] = []
    if let due = leaveDue, now >= due {
      let recipients = provenPids
      leaveFirst = nil
      leaveLast = nil
      joiners = []
      joinDue = nil
      served(recipients)
      pendingActivation = now + Self.activateDelayMs
      effects.append(.rotate(to: recipients, index: Self.keyIndex))
    }
    if let due = pendingActivation, now >= due {
      pendingActivation = nil
      effects.append(.activate(index: Self.keyIndex))
    }
    if let due = joinDue, now >= due {
      if let pendingActivation {
        // A ratchet step now would be taken from the key that is about to be replaced.
        joinDue = pendingActivation
      } else {
        let recipients = joiners.filter { peers[$0]?.proven == true }
        joiners = []
        joinDue = nil
        served(recipients)
        if !recipients.isEmpty {
          effects.append(.ratchetAndSend(to: recipients, index: Self.keyIndex))
        }
      }
    }
    for pid in peers.keys.sorted() where peers[pid]?.coverDue.map({ now >= $0 }) == true {
      peers[pid]?.coverDue = nil
      effects.append(.cover(to: [pid]))
    }
    for pid in peers.keys.sorted() {
      guard var peer = peers[pid], !peer.hasKey else { continue }
      let due = (peer.lastNeed.map { $0 + Self.needRepeatMs }) ?? (peer.since + Self.missingKeyMs)
      if now >= due {
        peer.lastNeed = now
        let allowed = mayBlindSend(&peer)
        peers[pid] = peer
        if allowed { effects.append(.sendNeed(to: pid)) }
      }
    }
    return effects
  }
}
