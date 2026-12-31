@testable import NyxGroupCall

/// The key plan the Android 1.0 app runs, ported line by line as it shipped, behind the events and
/// effects of ours: the proof that comes before a key or a `need` names the member and the time.
struct GroupCallKeyPlanOfAndroid10: Sendable {
  typealias Event = GroupCallKeyPlan.Event
  typealias Effect = GroupCallKeyPlan.Effect

  private struct Peer {
    let since: Int64
    let late: Bool
    var member: String
    var proven = false
    var hasKey = false
    var sentKey = false
    var lastNeed: Int64?
    var lastAnswer: Int64?
  }

  private static let blindBudget = 2
  private static let joinBatchMs: Int64 = 500
  private static let leaveBatchMs: Int64 = 3_000
  private static let leaveMaxDeferMs: Int64 = 10_000
  private static let activateDelayMs: Int64 = 250
  private static let missingKeyMs: Int64 = 3_000
  private static let needRepeatMs: Int64 = 5_000
  private static let needAnswerMs: Int64 = 5_000

  private var peers: [String: Peer] = [:]
  /// The pids in the order they appeared.
  private var order: [String] = []
  private var early: [String: (member: String, hasKey: Bool)] = [:]
  private var blind: [String: Int] = [:]
  private var joiners: [String] = []
  private var joinDue: Int64?
  private var leaveFirst: Int64?
  private var leaveLast: Int64?
  private var activateAt: Int64?
  private var opened: (member: String, now: Int64) = ("", 0)

  private var proven: [String] { order.filter { peers[$0]?.proven == true } }

  var nextDue: Int64? {
    let needs = peers.values.filter { !$0.hasKey }.map(Self.needDue)
    return ([joinDue, leaveDue, activateAt].compactMap { $0 } + needs).min()
  }

  private var leaveDue: Int64? {
    guard let leaveFirst, let leaveLast else { return nil }
    return min(leaveLast + Self.leaveBatchMs, leaveFirst + Self.leaveMaxDeferMs)
  }

  private static func needDue(_ peer: Peer) -> Int64 {
    peer.lastNeed.map { $0 + needRepeatMs } ?? peer.since + missingKeyMs
  }

  mutating func handle(_ event: Event) -> [Effect] {
    switch event {
    case .peerPresent(let pid, let member, let now): arrive(pid, member, late: false, now)
    case .peerJoined(let pid, let member, let now): arrive(pid, member, late: true, now)
    case .peerLeft(let pid, let now): left(pid, now)
    case .proved(_, let member, let now): note(member, now)
    case .keyReceived(let pid): received(pid, key: true)
    case .needReceived(let pid, _): received(pid, key: false)
    case .keyFailed(let pid, let now): keyMissing(pid, now)
    // A 1.0 app knows no seat of our own account
    case .own: []
    case .reconnected(let now): resend(now)
    case .tick(let now): tick(now)
    }
  }

  private mutating func note(_ member: String, _ now: Int64) -> [Effect] {
    opened = (member, now)
    return []
  }

  private mutating func arrive(_ pid: String, _ member: String, late: Bool, _ now: Int64)
    -> [Effect]
  {
    guard peers[pid] == nil else { return [] }
    var peer = Peer(since: now, late: late, member: member)
    if let proof = early.removeValue(forKey: pid) {
      peer.proven = true
      peer.hasKey = proof.hasKey
      peer.member = proof.member
    }
    if !peer.proven { peer.lastNeed = late ? now : nil }
    peers[pid] = peer
    order.append(pid)
    if peer.proven { return late ? welcome(pid, now) : give(pid) }
    guard spend(member) else { return [.cover(to: [pid])] }
    return late ? [.sendNeed(to: pid)] : give(pid)
  }

  private mutating func give(_ pid: String) -> [Effect] {
    peers[pid]?.sentKey = true
    return [.sendOwn(to: [pid], index: 0)]
  }

  private mutating func welcome(_ pid: String, _ now: Int64) -> [Effect] {
    joiners.append(pid)
    if joinDue == nil { joinDue = now + Self.joinBatchMs }
    return []
  }

  private mutating func left(_ pid: String, _ now: Int64) -> [Effect] {
    early[pid] = nil
    joiners.removeAll { $0 == pid }
    order.removeAll { $0 == pid }
    guard let peer = peers.removeValue(forKey: pid) else { return [] }
    if peer.sentKey {
      if leaveFirst == nil { leaveFirst = now }
      leaveLast = now
    }
    return [.dropKeys(of: pid)]
  }

  private mutating func received(_ pid: String, key: Bool) -> [Effect] {
    let (member, now) = opened
    guard var peer = peers[pid] else {
      early[pid] = (member, key || early[pid]?.hasKey == true)
      return []
    }
    let isFirst = !peer.proven
    peer.member = member
    if key { peer.hasKey = true }
    peer.proven = true
    if isFirst, !peer.sentKey {
      peer.lastAnswer = now
      peers[pid] = peer
      return peer.late ? welcome(pid, now) : give(pid)
    }
    let isAnswered = peer.lastAnswer.map { now - $0 < Self.needAnswerMs } ?? false
    if key || joiners.contains(pid) || isAnswered {
      peers[pid] = peer
      return []
    }
    peer.lastAnswer = now
    peers[pid] = peer
    return [.sendOwn(to: [pid], index: 0)]
  }

  private mutating func resend(_ now: Int64) -> [Effect] {
    let to = proven
    guard !to.isEmpty else { return [] }
    for pid in to {
      peers[pid]?.sentKey = true
      peers[pid]?.lastNeed = now
    }
    return [.sendOwn(to: to, index: 0)] + to.map { .sendNeed(to: $0) }
  }

  private mutating func tick(_ now: Int64) -> [Effect] {
    var effects: [Effect] = []
    if let due = leaveDue, now >= due {
      let to = proven
      leaveFirst = nil
      leaveLast = nil
      joiners = []
      joinDue = nil
      activateAt = now + Self.activateDelayMs
      for pid in to { peers[pid]?.sentKey = true }
      effects.append(.rotate(to: to, index: 0))
    }
    if let due = activateAt, now >= due {
      activateAt = nil
      effects.append(.activate(index: 0))
    }
    if let due = joinDue, now >= due {
      if let activateAt {
        joinDue = activateAt
      } else {
        let to = joiners.filter { peers[$0] != nil }
        joiners = []
        joinDue = nil
        for pid in to { peers[pid]?.sentKey = true }
        if !to.isEmpty { effects.append(.ratchetAndSend(to: to, index: 0)) }
      }
    }
    for pid in order {
      guard let peer = peers[pid], !peer.hasKey, now >= Self.needDue(peer) else { continue }
      effects += ask(pid, now)
    }
    return effects
  }

  private mutating func keyMissing(_ pid: String, _ now: Int64) -> [Effect] {
    guard let peer = peers[pid] else { return [] }
    if let last = peer.lastNeed, now - last < Self.needRepeatMs { return [] }
    return ask(pid, now)
  }

  private mutating func ask(_ pid: String, _ now: Int64) -> [Effect] {
    guard let peer = peers[pid] else { return [] }
    peers[pid]?.lastNeed = now
    return peer.proven || spend(peer.member) ? [.sendNeed(to: pid)] : []
  }

  private mutating func spend(_ member: String) -> Bool {
    let used = blind[member, default: 0]
    guard used < Self.blindBudget else { return false }
    blind[member] = used + 1
    return true
  }
}
