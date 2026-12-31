@testable import NyxGroupCall

/// The key plan the 1.0 apps run, kept as it shipped: a key must get through both ways with it.
struct GroupCallKeyPlanOf10: Sendable {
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
  static let blindBudget = 2

  typealias Event = GroupCallKeyPlan.Event
  typealias Effect = GroupCallKeyPlan.Effect

  private struct Peer {
    let since: Int64
    var member: String?
    var hasKey = false
    var lastNeed: Int64?
    var proven = false
    /// We sent our key to this pid, so it holds it: its leave needs a rotation.
    var holdsKey = false
    /// A joiner that is owed the ratchet step of a welcome.
    var awaitsWelcome = false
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
      peer.holdsKey = peer.holdsKey || allowed
      peers[pid] = peer
      return [allowed ? .sendOwn(to: [pid], index: activeIndex) : .cover(to: [pid])]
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
    case .proved(let pid, let member, let now):
      guard var peer = peers[pid] else {
        parked[pid] = (member, parked[pid]?.hasKey ?? false)
        return []
      }
      peer.member = member
      peer.proven = true
      let welcome = peer.awaitsWelcome
      peers[pid] = peer
      if welcome { queueWelcome(pid, now: now) }
      return []
    case .keyReceived(let pid):
      peers[pid]?.hasKey = true
      parked[pid]?.hasKey = true
      return []
    case .needReceived(let pid, let now):
      guard let peer = peers[pid], !peer.awaitsWelcome else { return [] }
      if let last = lastAnswer[pid], now - last < Self.needAnswerMs { return [] }
      lastAnswer[pid] = now
      peers[pid]?.holdsKey = true
      return [.sendOwn(to: [pid], index: activeIndex)]
    case .keyFailed(let pid, let now):
      // An unproven pid gets no key either way, and must not spend its member's blind sends. A
      // proven one is owed a key again, so the `need` repeats until one arrives.
      guard let peer = peers[pid], peer.proven else { return [] }
      if let last = lastFailureNeed[pid], now - last < Self.needRepeatMs { return [] }
      lastFailureNeed[pid] = now
      peers[pid]?.hasKey = false
      peers[pid]?.lastNeed = now
      return [.sendNeed(to: pid)]
    // A 1.0 app knows no seat of our own account
    case .own: return []
    case .reconnected:
      guard !peers.isEmpty else { return [] }
      let proven = provenPids
      return [.resend(to: proven, index: activeIndex), .needRound(to: proven)]
    case .tick(let now):
      return tick(now)
    }
  }

  private mutating func unpark(_ pid: String, into peer: inout Peer) {
    guard let proof = parked.removeValue(forKey: pid), proof.member == peer.member else { return }
    peer.proven = true
    peer.hasKey = peer.hasKey || proof.hasKey
  }

  /// True when a message may be sealed for `peer` now: it is proven, or its member still has
  /// blind sends left. A blind send is counted against the member, not the pid.
  private mutating func mayBlindSend(_ peer: inout Peer) -> Bool {
    if peer.proven { return true }
    guard let member = peer.member else { return false }
    let used = blindSent[member, default: 0]
    guard used < Self.blindBudget else { return false }
    blindSent[member] = used + 1
    return true
  }

  private mutating func queueWelcome(_ pid: String, now: Int64) {
    if leaveFirst != nil {
      peers[pid]?.awaitsWelcome = false
      return
    }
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
    for pid in peers.keys.sorted() {
      guard var peer = peers[pid], !peer.hasKey else { continue }
      let due = (peer.lastNeed.map { $0 + Self.needRepeatMs }) ?? (peer.since + Self.missingKeyMs)
      if now >= due {
        peer.lastNeed = now
        let allowed = mayBlindSend(&peer)
        peers[pid] = peer
        effects.append(allowed ? .sendNeed(to: pid) : .cover(to: [pid]))
      }
    }
    return effects
  }
}
