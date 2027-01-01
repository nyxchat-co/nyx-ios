import NyxCallProtocol
import NyxL10n

/// The other side of a call: the `ACTIVE` `DIRECT` conversation it runs in, with the two pairwise
/// DIDs that name it (`docs/protocols/calls.md`, "The call protocol
/// `navia-call/1.0`").
public struct CallPeer: Sendable, Hashable {
  public let conversationID: String
  /// Our DID in the conversation, by which the chat is known here. On a linked device it is the
  /// account's root, whose key the device does not hold.
  public let ourDid: String
  /// The DID this device made under `ourDid` and speaks as, on a linked device; nil where it
  /// speaks as `ourDid` itself. Set once, where the peer is resolved, so it holds for the call.
  public var deviceDid: String?
  /// The DID this device speaks as in the chat: `from` of what we send, `to[0]` of what we
  /// receive. Every signal of a call is from it, and where it is a mailbox its link alone carries
  /// them, is held for the call and is asked for the relay credentials.
  public var wireDid: String { deviceDid ?? ourDid }
  /// The peer's DID: `next` of a relay, `from` of what we receive.
  public let peerDid: String
  /// The name the user knows the contact by, for the screens: the nickname, else the one the
  /// contact chose. Never on the wire.
  public let displayName: String
  /// The picture the contact set, nil when there is none.
  public let picture: AttachmentImageRef?
  /// The chat is a hidden one: its call names nobody and shows no picture, whatever the lock state.
  public let isHidden: Bool

  public init(
    conversationID: String, ourDid: String, peerDid: String, displayName: String,
    picture: AttachmentImageRef? = nil, isHidden: Bool = false, deviceDid: String? = nil
  ) {
    self.deviceDid = deviceDid
    self.conversationID = conversationID
    self.ourDid = ourDid
    self.peerDid = peerDid
    self.displayName = displayName
    self.picture = picture
    self.isHidden = isHidden
  }
}

public enum CallDirection: String, Sendable, Hashable {
  case outgoing = "OUTGOING"
  case incoming = "INCOMING"
}

/// How a call ended, as the log files it (`docs/protocols/calls.md`, "On the device").
public enum CallOutcome: String, Sendable, Hashable, CaseIterable {
  case inProgress = "IN_PROGRESS"
  case answered = "ANSWERED"
  case missed = "MISSED"
  case declined = "DECLINED"
  case cancelled = "CANCELLED"
  case failed = "FAILED"
  case busy = "BUSY"

  /// The outcome `rawValue` names; an unknown text reads as `failed`.
  public static func read(_ rawValue: String) -> CallOutcome {
    CallOutcome(rawValue: rawValue) ?? .failed
  }

  /// The text the call log shows, as Signal does: a call nobody took, or one that failed or was
  /// cancelled, reads "Unanswered" when we placed it and "Missed call" when it rang here. The
  /// end-of-call screen keeps the specific reason.
  public func logKey(direction: CallDirection) -> L10nKey {
    switch self {
    case .declined: .callLogDeclined
    case .busy: .callLogBusy
    case .missed, .cancelled, .failed: direction == .incoming ? .callLogMissed : .callLogUnanswered
    case .answered, .inProgress: direction == .incoming ? .callLogIncoming : .callLogOutgoing
    }
  }
}

/// Where a call is (`docs/protocols/calls.md`, "State machine").
public enum CallPhase: Sendable, Hashable {
  case idle
  /// Outgoing: waiting for the TURN grant and the local description.
  case preparing
  /// Outgoing: the offer is relayed and the ring timer runs.
  case offered
  /// A push-woken generic ring: no keys, nothing known about the caller.
  case pendingUnlock
  /// The PIN is being asked for.
  case unlocking
  /// Keys are open, the socket is dialled and the call lane is being drained.
  case fetching
  /// An offer is held and rings; generic or named (`CallState.isNamed`).
  case ringing
  /// Accepted: grant, answer and the relay of the answer.
  case accepting
  case connecting
  case active
  case reconnecting
  /// Terminal; the outcome and the reason are in `CallState`.
  case ended
}

/// A second valid offer while a call is not terminal (`docs/protocols/calls.md`, "State machine"):
/// shown with Decline and End and answer, and never answered or declined on its own.
public struct WaitingCall: Sendable, Hashable {
  public let callID: String
  public let peer: CallPeer
  public let media: Set<CallMedia>

  public init(callID: String, peer: CallPeer, media: Set<CallMedia>) {
    self.callID = callID
    self.peer = peer
    self.media = media
  }
}

/// How the generic ring of a push ended for the person before its call was read.
public struct RingOutcome: Sendable, Hashable {
  public let outcome: CallOutcome
  /// The person had answered it.
  public let answered: Bool

  public init(outcome: CallOutcome, answered: Bool) {
    self.outcome = outcome
    self.answered = answered
  }
}

/// What the call screens and the system call surface read: the one call of the device.
public struct CallState: Sendable, Hashable {
  public var phase: CallPhase = .idle
  public var callID: String?
  public var direction: CallDirection = .outgoing
  /// Nil on a generic ring, which names no one.
  public var peer: CallPeer?
  /// What the call carries; audio at least.
  public var media: Set<CallMedia> = [.audio]
  /// False on a generic ring: the screen and the system surface show "Nyx" and no one else.
  public var isNamed = false
  /// Set once the call is `ended`.
  public var outcome: CallOutcome?
  public var endReason: EndReason?
  /// Why a call could not start or continue, for the ended screen.
  public var failure: CallFailure?
  /// The monotonic time (ms) the call connected, for the duration.
  public var connectedAtMs: Int64?
  public var waiting: WaitingCall?
  /// True once the remote side sends video.
  public var remoteVideo = false
  /// True while the peer says its picture is a screen, which is then drawn whole and can be zoomed.
  public var remoteScreenSharing = false
  /// Whether our microphone is off. Every call starts with it on.
  public var isMuted = false
  /// Whether our camera is sent.
  public var isCameraEnabled = false
  /// The question that is open before a call is answered, nil when none is.
  public var question: CallQuestion?

  public init() {}

  public var isNonTerminal: Bool { phase != .idle && phase != .ended }

  /// The peer of this call when it is not over and its DIDs are `peerDid` and `ourDid`, ours being
  /// our DID in the chat or the one this device speaks as. The signals of a live call keep the
  /// DIDs it started with, which no chat names once either end has moved.
  public func liveCall(from peerDid: String, to ourDid: String) -> CallPeer? {
    guard isNonTerminal, let peer, peer.peerDid == peerDid,
      peer.ourDid == ourDid || peer.deviceDid == ourDid
    else { return nil }
    return peer
  }

  /// Whether the call keeps the app lock's close of the session back (`docs/protocols/calls.md`,
  /// "On the device"): the engaged phases, which are also `preparing` and `offered`. A ringing
  /// call, one that waits for the PIN and an ended one hold nothing.
  public var holdsLockClose: Bool {
    switch phase {
    case .preparing, .offered: true
    default: isEngaged
    }
  }

  /// Whether the person has answered a call, or one is on: from the PIN its Answer asks for until
  /// its end, the session it opens must stay.
  public var needsSessionKeys: Bool {
    phase == .unlocking || phase == .fetching || holdsLockClose
  }

  public var isEngaged: Bool {
    switch phase {
    case .accepting, .connecting, .active, .reconnecting: true
    default: false
    }
  }
}

/// What a call asks the person before it is answered: that answering it shows their IP address to
/// the call server. It lives no longer than its call.
public enum CallQuestion: Sendable, Hashable {
  /// About the incoming call `callID`, nil for a ring answered before its call is read. `media` is
  /// what the answer sends. `heldBySystem`: the system took the answer already, so it goes on
  /// without the microphone, and a no declines the call.
  case ipWarning(callID: String?, media: Set<CallMedia>, heldBySystem: Bool)
  /// About the waiting call `callID`, asked before the running one ends for it.
  case waitingIpWarning(callID: String)
}

/// One row of the visible call log (`docs/protocols/calls.md`, "On the device").
public struct CallLogEntry: Sendable, Hashable, Identifiable {
  public let callID: String
  public let conversationID: String
  public let direction: CallDirection
  public let media: Set<CallMedia>
  public let outcome: CallOutcome
  /// Local wall clock, display and pruning only, never on the wire.
  public let createdAt: Int64
  public let connectedAt: Int64?
  public let endedAt: Int64?

  public var id: String { callID }

  public init(
    callID: String, conversationID: String, direction: CallDirection, media: Set<CallMedia>,
    outcome: CallOutcome, createdAt: Int64, connectedAt: Int64?, endedAt: Int64?
  ) {
    self.callID = callID
    self.conversationID = conversationID
    self.direction = direction
    self.media = media
    self.outcome = outcome
    self.createdAt = createdAt
    self.connectedAt = connectedAt
    self.endedAt = endedAt
  }
}

/// The call log and the dedupe set (`docs/protocols/calls.md`, "State machine"): the `calls` and
/// `call_seen` tables.
public protocol CallStore: Sendable {
  /// Writes or replaces the row of `entry.callID`.
  func file(_ entry: CallLogEntry) async throws

  /// The visible log, newest first, for the Calls tab.
  func observeLog() -> AsyncStream<[CallLogEntry]>

  /// The log of one conversation, newest first, for its thread.
  func log(conversationID: String) async throws -> [CallLogEntry]

  /// Remembers `callID` for 30 days; `ended` once an end, a glare loss or a local terminal state
  /// is recorded.
  func markSeen(callID: String, ended: Bool) async throws

  /// The call ids seen and not expired, with their `ended` flag.
  func seen() async throws -> [String: Bool]

  /// The calls a process death left `IN_PROGRESS`: the rows an engaged call writes when it begins
  /// and replaces when it ends.
  func inProgress() async throws -> [CallLogEntry]

  /// The peer of an `ACTIVE` `DIRECT` conversation to send a signal to, or nil for any other.
  func callPeer(conversationID: String) async throws -> CallPeer?

  /// Whether the conversation is muted now, always or for a time that has not run out.
  func isMuted(conversationID: String) async -> Bool

  /// Drops visible rows older than 90 days and `call_seen` rows past their expiry.
  func prune() async throws
}

/// What the UI asks of the call engine of the app, and what it observes (`docs/protocols/calls.md`,
/// "On the device").
public protocol CallsFacade: Sendable {
  /// The state of the call, the current one first.
  func observeState() -> AsyncStream<CallState>

  /// Whether a call to `conversationID` can be placed now: `call/2` and `ice-servers/1` listed,
  /// the conversation `ACTIVE`, `DIRECT` and not blocked, nothing else going on.
  func observeCallable(conversationID: String) -> AsyncStream<CallAvailability>

  /// Whether a call is offered in `conversationID` on this device at all, a group's included, the
  /// current answer first (`ChatSetupDirectory.observeNoCall`).
  func observeCallsHere(conversationID: String) -> AsyncStream<Bool>

  /// Whether `conversationID` is a chat on a mailbox of the maximum anonymity mode.
  func isMailboxChat(conversationID: String) async -> Bool

  /// The call log, newest first, each with the name of its conversation.
  func observeLog() -> AsyncStream<[CallLogRow]>

  /// The calls of one conversation, newest first, for its thread.
  func observeConversationLog(conversationID: String) -> AsyncStream<[CallLogEntry]>

  /// Removes the calls `callIDs` from this device's log; the peer is not told.
  func deleteCalls(callIDs: [String]) async throws
  /// Removes every call with `conversationID` from this device's log.
  func deleteLog(conversationID: String) async throws
  /// Removes every call the Calls tab lists from this device's log.
  func clearLog() async throws

  /// `warned` is the person's confirmation of the IP warning for this one start.
  func start(conversationID: String, media: Set<CallMedia>, warned: Bool) async

  func answer(media: Set<CallMedia>) async
  /// The person tapped Answer on the call `callID`, the running one or the waiting one. True when
  /// nothing is to be answered: the call asks first (`CallState.question`), or it is over or
  /// another has taken its place.
  func askBeforeAnswer(callID: String?, media: Set<CallMedia>) async -> Bool
  /// The person answered the call `callID`, and the PIN, the microphone or the warning may still
  /// stand before the answer: it lasts as long as its caller rings.
  func answerPending(callID: String) async
  /// The person accepted the IP warning of the incoming call `callID`, for that call only. `callID`
  /// is nil for a ring they answered before its call was read.
  func confirmMailboxWarning(callID: String?) async
  /// A chat on a mailbox is on screen or not: its link stays open, and is the one never closed to
  /// make room, while it is.
  func setMailboxChatOpen(conversationID: String, open: Bool) async
  /// The person said no to the open question. An answer the system holds is declined with it;
  /// otherwise the call goes on ringing.
  func cancelQuestion() async
  func decline() async
  /// The PIN of the call's own step was accepted.
  func pinEntered() async
  func hangUp() async
  /// Ends the call, ringing or live, that is with `conversationID`; nothing otherwise.
  func endCall(withConversation conversationID: String) async
  func endAndAnswerWaiting(callID: String) async
  func declineWaiting() async

  func setMuted(_ muted: Bool) async
  func setCameraEnabled(_ enabled: Bool) async
  func flipCamera() async
  func setSpeaker(_ on: Bool) async
}

extension CallsFacade {
  public func observeCallsHere(conversationID: String) -> AsyncStream<Bool> {
    AsyncStream { continuation in
      continuation.yield(true)
      continuation.finish()
    }
  }
}

/// Whether the call buttons of a conversation work, and why not (`docs/protocols/calls.md`, "On the
/// device").
public enum CallAvailability: Sendable, Hashable {
  case available
  /// The mediator lists no `call/2` or `ice-servers/1`: no button.
  case notOffered
  /// Not a `DIRECT` and `ACTIVE` conversation: no button.
  case notCallable
  /// Another call is going on.
  case busy

  /// The call's media leaves Tor, on a mailbox or at a level that uses Tor: it works once the
  /// person accepts, for this call only, that it shows their IP address to the call server.
  case ipWarning

  /// The button does something when tapped, rather than saying why it cannot.
  public var buttonWorks: Bool { self == .available || self == .ipWarning }
}

/// One row of the call log with the name of its conversation.
public struct CallLogRow: Sendable, Hashable, Identifiable {
  public let entry: CallLogEntry
  public let displayName: String
  /// The conversation is a live direct chat that is not blocked: a call back can be placed.
  public let isCallable: Bool
  /// The picture the contact set, nil when there is none.
  public let picture: AttachmentImageRef?

  public var id: String { entry.callID }

  public init(
    entry: CallLogEntry, displayName: String, isCallable: Bool, picture: AttachmentImageRef? = nil
  ) {
    self.entry = entry
    self.displayName = displayName
    self.isCallable = isCallable
    self.picture = picture
  }
}

extension CallsFacade {
  public func start(conversationID: String, media: Set<CallMedia>) async {
    await start(conversationID: conversationID, media: media, warned: false)
  }
}
