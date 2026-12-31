import Foundation

public enum GroupCallPhase: Sendable, Equatable {
  case idle
  case joining
  case active
  case reconnecting
  case ended
}

/// Why a group call did not start or did not go on. The screen maps each case to a string.
public enum GroupCallFailure: Sendable, Equatable {
  /// The room is unknown or expired, or the call has ended.
  case gone
  /// The group's call needs a subscription the account does not have.
  case needsSubscription
  /// Too many calls were opened or joined of late.
  case rateLimited
  /// Another call is on, on this device.
  case busy
  /// No route to the mediator or the media server, or the kill switch is on.
  case unavailable
  /// A TURN relay was not the path of the media, so nothing was sent.
  case relayRequired
  /// The media connection broke and did not recover.
  case connectionLost
  /// This is a linked device: the members send the call's keys to the root alone.
  case mainDeviceOnly
  /// This linked device has no DID in the group yet, so it has no seat in the call.
  case notReady
}

/// One tile of the call: a participant whose pid was proven to belong to `memberDid` by a message
/// that opened in that member's ratchet session. The name is empty for a member whose profile is
/// not known yet.
public struct GroupCallParticipant: Sendable, Equatable, Identifiable {
  public var id: String { pid }
  public let pid: String
  public let memberDid: String
  public var name: String
  public var picture: AttachmentImageRef?
  public let muted: Bool
  public let camera: Bool
  public let speaking: Bool
  /// The member is in the call on another device as well, which was there before this one.
  public let otherDevice: Bool

  public init(
    pid: String, memberDid: String, name: String, picture: AttachmentImageRef? = nil, muted: Bool,
    camera: Bool, speaking: Bool, otherDevice: Bool = false
  ) {
    self.pid = pid
    self.memberDid = memberDid
    self.name = name
    self.picture = picture
    self.muted = muted
    self.camera = camera
    self.speaking = speaking
    self.otherDevice = otherDevice
  }
}

public struct GroupCallControls: Sendable, Equatable {
  public var muted: Bool
  public var camera: Bool

  public init(muted: Bool = false, camera: Bool = false) {
    self.muted = muted
    self.camera = camera
  }
}

/// What the group call screen shows. It is the whole contract between the call runtime and the UI.
public struct GroupCallState: Sendable, Equatable {
  public var phase: GroupCallPhase
  public var callId: String
  public var groupId: String
  public var participants: [GroupCallParticipant]
  public var controls: GroupCallControls
  public var failure: GroupCallFailure?
  /// The pseudonym of the participant whose screen is shown large, nil when none shares. At most
  /// one does: a new sharer replaces the old.
  public var screenSharer: String?
  /// A member this linked device asked for a key and no seat of whom has proved, long enough to
  /// say that their app is too old for it.
  public var needsUpdate: GroupCallOutdated?

  public init(
    phase: GroupCallPhase = .idle, callId: String = "", groupId: String = "",
    participants: [GroupCallParticipant] = [], controls: GroupCallControls = GroupCallControls(),
    failure: GroupCallFailure? = nil, screenSharer: String? = nil,
    needsUpdate: GroupCallOutdated? = nil
  ) {
    self.phase = phase
    self.callId = callId
    self.groupId = groupId
    self.participants = participants
    self.controls = controls
    self.failure = failure
    self.screenSharer = screenSharer
    self.needsUpdate = needsUpdate
  }
}

/// Who `GroupCallState.needsUpdate` names.
public struct GroupCallOutdated: Sendable, Equatable, CustomStringConvertible,
  CustomReflectable
{
  public let memberDid: String
  public let name: String

  public init(memberDid: String, name: String) {
    self.memberDid = memberDid
    self.name = name
  }

  public var description: String { "GroupCallOutdated" }
  public var customMirror: Mirror { Mirror(self, children: []) }
}

/// How asking to start or join ended, before any media.
public enum GroupCallEntry: Sendable, Equatable {
  case started(callId: String)
  /// Medium and Maximum show their IP warning first; ask again with `warned: true`.
  case needsIpWarning
  /// The microphone is refused, which the app has said.
  case microphoneRefused
  /// Another start or join was asked for while this one's question was open, and goes on instead.
  case replaced
  case failed(GroupCallFailure)
}

/// A join that answers a ring. `system` is the system call that rang and was answered, which the
/// group call goes on under; nil when the system refused the ring.
public struct GroupCallRingAnswer: Sendable, Equatable {
  public let system: UUID?

  public init(system: UUID?) { self.system = system }
}

/// What a join was asked from. It decides the camera, which only the person's own tap on a video
/// call turns on, and what becomes of a join that meets nobody.
public enum GroupCallOrigin: Sendable, Equatable {
  /// A call button of the chat, which found the group's call on.
  case callButton(video: Bool)
  /// The chat's strip.
  case strip
  case ring(GroupCallRingAnswer)

  public var ring: GroupCallRingAnswer? {
    if case .ring(let answer) = self { answer } else { nil }
  }
}

/// What the UI asks of the group call runtime, and what it observes.
public protocol GroupCallsFacade: Sendable {
  /// The state of the call in progress, the current one first.
  func observeState() -> AsyncStream<GroupCallState>

  /// The live call of a group that can be joined, or nil: nothing was announced, it has ended, or
  /// the group is not callable now (`gcall/1` not offered).
  func observeJoinable(groupId: String) -> AsyncStream<GroupCall?>

  /// The group's calls, live and ended, for the rows of its thread.
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]>

  /// Whether this device can start a group call: only the main one can. A linked one joins.
  func worksHere() async -> Bool

  /// The call of `groupId` that a start joins instead, nil when a start opens a new one.
  func openCall(groupId: String) async -> String?
  func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry
  func join(callId: String, warned: Bool, from origin: GroupCallOrigin) async -> GroupCallEntry
  func hangUp() async
  func setMuted(_ muted: Bool) async
  func setCamera(_ on: Bool) async
  func flipCamera() async
}

extension GroupCallsFacade {
  public func openCall(groupId: String) async -> String? { nil }
  public func worksHere() async -> Bool { true }
}
