import Foundation

/// The caller's side of a group call's ring wake (`docs/protocols/group-calls.md`, "Ring wake"):
/// once a member's `gcall-start` was taken by the mediator, that member's DID is rung, in a group
/// of at most `GroupCallLimits.ringMaxMembers`, for a start queued at most
/// `GroupCallLimits.ringMaxAgeMs` ago and a call still live here, never on a device of our own,
/// only with a ring key the member handed us, and only for what is left of the 45 s. A call that
/// ends while its rings last cancels them, again and again while no answer comes.
///
/// Each ring and each cancel leaves after a wait of its own, so the members' phones are not woken
/// at one moment, which would show the push service that they belong together.
public actor GroupStartRinger {
  /// One member's ring. A cancel goes with the key the ring went with.
  public struct Ring: Sendable, Equatable {
    public let groupId: String
    public let callId: String
    public let ourRoot: String
    public let member: String
    public let key: Data

    public init(groupId: String, callId: String, ourRoot: String, member: String, key: Data) {
      self.groupId = groupId
      self.callId = callId
      self.ourRoot = ourRoot
      self.member = member
      self.key = key
    }
  }

  public struct Ports: Sendable {
    /// Counts the group's members, ourselves included, or nil when it cannot.
    let memberCount: @Sendable (_ groupId: String) async -> Int?
    let rootOf: @Sendable (String) async -> String
    let isLive: @Sendable (_ callId: String) async -> Bool
    /// The ring key the member handed us, nil when it has handed us none.
    let ringKey: @Sendable (_ groupId: String, _ member: String) async -> Data?
    /// Sends the ring for so many seconds, and tells whether the mediator took it.
    let ring: @Sendable (Ring, _ ttlS: Int64) async -> Bool
    /// Whether a call of the group other than `callId`, still open, reached this phone at `sinceMs`
    /// or later.
    let laterCall: @Sendable (_ groupId: String, _ callId: String, _ sinceMs: Int64) async -> Bool
    /// Sends the cancel of a ring, and tells whether the mediator answered
    /// it, with whatever answer.
    let cancel: @Sendable (Ring) async -> Bool
    let nowMs: @Sendable () -> Int64
    let spreadMs: @Sendable () -> Int64
    let sleep: @Sendable (_ ms: Int64) async -> Void

    public init(
      memberCount: @escaping @Sendable (String) async -> Int?,
      rootOf: @escaping @Sendable (String) async -> String,
      isLive: @escaping @Sendable (String) async -> Bool,
      ringKey: @escaping @Sendable (String, String) async -> Data?,
      ring: @escaping @Sendable (Ring, Int64) async -> Bool,
      laterCall: @escaping @Sendable (String, String, Int64) async -> Bool,
      cancel: @escaping @Sendable (Ring) async -> Bool,
      nowMs: @escaping @Sendable () -> Int64,
      spreadMs: @escaping @Sendable () -> Int64 = { Int64.random(in: 0...spreadMaxMs) },
      sleep: @escaping @Sendable (Int64) async -> Void = {
        try? await Task.sleep(for: .milliseconds($0))
      }
    ) {
      self.memberCount = memberCount
      self.rootOf = rootOf
      self.isLive = isLive
      self.ringKey = ringKey
      self.ring = ring
      self.laterCall = laterCall
      self.cancel = cancel
      self.nowMs = nowMs
      self.spreadMs = spreadMs
      self.sleep = sleep
    }
  }

  public static let spreadMaxMs: Int64 = 3_000
  private static let cancelRetryMs: Int64 = 2_000

  private let ports: Ports
  /// The rings the mediator took, by call, with the time each start was queued.
  private var rung: [String: [(ring: Ring, queuedAt: Int64)]] = [:]
  private var over: Set<String> = []

  public init(ports: Ports) {
    self.ports = ports
  }

  /// The start of `callId`, queued at `queuedAt`, reached `recipient`, a DID of a member: rings it
  /// when the rules allow.
  public func started(
    groupId: String, callId: String, ourRoot: String, recipient: String, queuedAt: Int64
  ) async {
    guard secondsLeft(of: queuedAt) > 0 else { return }
    await ports.sleep(ports.spreadMs())
    guard let members = await ports.memberCount(groupId),
      members <= GroupCallLimits.ringMaxMembers,
      await ports.rootOf(recipient) != ourRoot,
      let key = await ports.ringKey(groupId, recipient), await rings(callId)
    else { return }
    // The ring lasts what is left of the start's 45 s, read after the wait and the lookups
    let ttlS = secondsLeft(of: queuedAt)
    guard ttlS > 0 else { return }
    let ring = Ring(
      groupId: groupId, callId: callId, ourRoot: ourRoot, member: recipient, key: key)
    guard await ports.ring(ring, ttlS) else { return }
    rung[callId, default: []].append((ring, queuedAt))
    // An end that came while the ring was on its way did not find it
    if await !rings(callId) { await cancelRings(of: callId) }
  }

  /// The call ended with nobody else in it: no ring of it leaves any more, and those that did are
  /// cancelled while they last.
  public func ended(_ callId: String) async {
    over.insert(callId)
    await cancelRings(of: callId)
  }

  private func rings(_ callId: String) async -> Bool {
    guard !over.contains(callId) else { return false }
    return await ports.isLive(callId) && !over.contains(callId)
  }

  private func cancelRings(of callId: String) async {
    await withTaskGroup(of: Void.self) { group in
      for (ring, queuedAt) in rung.removeValue(forKey: callId) ?? [] {
        let wait = ports.spreadMs()
        group.addTask { [ports] in
          await ports.sleep(wait)
          // The mediator holds one ring for each token, whoever sent it, so a cancel sent once the
          // group has a later call would end the ring of that one
          while ports.nowMs() - queuedAt <= GroupCallLimits.ringMaxAgeMs,
            await !ports.laterCall(ring.groupId, ring.callId, queuedAt)
          {
            if await ports.cancel(ring) { return }
            await ports.sleep(Self.cancelRetryMs)
          }
        }
      }
    }
  }

  private func secondsLeft(of queuedAt: Int64) -> Int64 {
    (GroupCallLimits.ringMaxAgeMs - max(0, ports.nowMs() - queuedAt)) / 1_000
  }
}

/// What a ring wake that turned out to be a group call's comes to on this phone
/// (`docs/protocols/group-calls.md`, "Ring wake"). PushKit made the phone report a call before
/// anything was known; it rings on only for a start this device holds from the member that rang,
/// and is ended at once otherwise.
public enum GroupPushRingVerdict: Sendable, Equatable {
  case ring
  case end(Reason)

  public enum Reason: Sendable, Equatable {
    /// No start of the call from the member that rang, within the wait.
    case notFound
    /// The chat is muted or hidden: a mute is absolute.
    case silenced
    /// Another device of ours started it.
    case own
    /// It rang or was declined on this phone already.
    case handled
    case tooOld
    case tooLarge
    /// Another call is on.
    case busy
  }

  /// The facts of one ring, read once the start is in or the wait is over.
  public struct Facts: Sendable, Equatable {
    public let call: GroupCall?
    /// The root group DID of the call's starter, and of the member that sent the ring: a linked
    /// device starts and rings for its root.
    public let starterRoot: String?
    public let ringerRoot: String
    public let groupId: String
    public let silenced: Bool
    public let memberCount: Int
    public let handled: Bool
    public let busy: Bool
    /// How long ago the ring reached the mediator: its age when it was handed to this phone, and
    /// the time since on a clock nobody can set.
    public let ringAgeMs: Int64
    /// The person answered already, while the start was not read yet: age stops a ring, and there
    /// is none left to stop.
    public let answered: Bool

    public init(
      call: GroupCall?, starterRoot: String?, ringerRoot: String, groupId: String, silenced: Bool,
      memberCount: Int, handled: Bool, busy: Bool, ringAgeMs: Int64, answered: Bool
    ) {
      self.call = call
      self.starterRoot = starterRoot
      self.ringerRoot = ringerRoot
      self.groupId = groupId
      self.silenced = silenced
      self.memberCount = memberCount
      self.handled = handled
      self.busy = busy
      self.ringAgeMs = ringAgeMs
      self.answered = answered
    }
  }

  public static func of(_ facts: Facts) -> GroupPushRingVerdict {
    guard let call = facts.call, call.isLive, facts.starterRoot == facts.ringerRoot,
      call.groupId == facts.groupId
    else { return .end(.notFound) }
    if call.own { return .end(.own) }
    if facts.silenced { return .end(.silenced) }
    if facts.handled { return .end(.handled) }
    if !facts.answered, facts.ringAgeMs > GroupCallLimits.ringMaxAgeMs { return .end(.tooOld) }
    if facts.memberCount > GroupCallLimits.ringMaxMembers { return .end(.tooLarge) }
    if facts.busy { return .end(.busy) }
    return .ring
  }
}
