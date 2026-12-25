/// The caller's side of a group call's ring wake (`docs/protocols/group-calls.md`, "Ring wake"):
/// once a member's `gcall-start` was taken by the mediator, that member's DID is rung, in a group
/// of at most `GroupCallLimits.ringMaxMembers`, for a start queued at most
/// `GroupCallLimits.ringMaxAgeMs` ago, and never on a device of our own.
public struct GroupStartRinger: Sendable {
  private let memberCount: @Sendable (String) async -> Int?
  private let rootOf: @Sendable (String) async -> String
  private let ring:
    @Sendable (_ groupId: String, _ callId: String, _ ourRoot: String, _ to: String)
      async -> Bool
  private let nowMs: @Sendable () -> Int64

  /// `memberCount` counts the group's members, ourselves included, or nil when it cannot.
  public init(
    memberCount: @escaping @Sendable (String) async -> Int?,
    rootOf: @escaping @Sendable (String) async -> String,
    ring: @escaping @Sendable (String, String, String, String) async -> Bool,
    nowMs: @escaping @Sendable () -> Int64
  ) {
    self.memberCount = memberCount
    self.rootOf = rootOf
    self.ring = ring
    self.nowMs = nowMs
  }

  /// The start of `callId` reached `recipient`, a DID of a member: rings it when the rules allow.
  ///
  /// - Returns: whether a ring went out.
  @discardableResult
  public func started(
    groupId: String, callId: String, ourRoot: String, recipient: String, queuedAt: Int64
  ) async -> Bool {
    guard nowMs() - queuedAt <= GroupCallLimits.ringMaxAgeMs,
      let members = await memberCount(groupId), members <= GroupCallLimits.ringMaxMembers,
      await rootOf(recipient) != ourRoot
    else { return false }
    return await ring(groupId, callId, ourRoot, recipient)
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
    /// How long ago the ring left the starter, by the mediator's queue age, and the start arrived.
    public let ringAgeMs: Int64
    public let nowMs: Int64
    /// The person answered already, while the start was not read yet: age stops a ring, and there
    /// is none left to stop.
    public let answered: Bool

    public init(
      call: GroupCall?, starterRoot: String?, ringerRoot: String, groupId: String, silenced: Bool,
      memberCount: Int, handled: Bool, busy: Bool, ringAgeMs: Int64, nowMs: Int64, answered: Bool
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
      self.nowMs = nowMs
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
    if !facts.answered,
      max(facts.ringAgeMs, facts.nowMs - call.startedAt) > GroupCallLimits.ringMaxAgeMs
    {
      return .end(.tooOld)
    }
    if facts.memberCount > GroupCallLimits.ringMaxMembers { return .end(.tooLarge) }
    if facts.busy { return .end(.busy) }
    return .ring
  }
}
