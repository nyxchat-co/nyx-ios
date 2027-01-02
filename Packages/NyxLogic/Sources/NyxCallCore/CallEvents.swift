import NyxCallProtocol
import NyxDomain

/// The timers the machine asks for. Each is started and cancelled by an effect and comes back as
/// `CallEvent.timerFired`; they run on the monotonic clock (`SystemClock.elapsedRealtime()` on
/// Android, `ContinuousClock` here), never on the wall clock.
public enum CallTimerID: Sendable, Hashable, CaseIterable {
  /// The wait for the TURN grant: 10 s.
  case grant
  /// The caller's ring timeout: 60 s.
  case ring
  /// The wait for ICE: 20 s.
  case connect
  /// The local ring deadline of a ringing call.
  case ringDeadline
  /// The hold of an offer drained from the queue before it rings: 1.5 s.
  case offerHold
  /// How long a waiting call can still be answered, as the ring deadline of a ringing one.
  case waiting
  /// The wait for the first offer after AUTH: 15 s.
  case fetching
  /// The offer of a ring turned down, for as long as that ring would have run.
  case keptOffer
  /// ICE `disconnected` for 3 s.
  case disconnected
  /// Reconnecting for 30 s.
  case reconnecting
  /// The wait for the answer to an ICE restart once the socket is back: 2 s.
  case restartAnswer
  /// The refresh of the TURN credentials at `ttl - 120` s.
  case turnRefresh
  /// The foreground redial after a ring wake: 5 s.
  case redial
}

/// The ICE connection state as the call reads it.
public enum CallIceState: Sendable, Hashable {
  case connected
  case disconnected
  case failed
}

/// What happens to the machine (`docs/protocols/calls.md`, "State machine").
public enum CallEvent: Sendable {
  // The user and the system
  case start(peer: CallPeer, media: Set<CallMedia>)
  /// Accept audio or Accept video on a named ring.
  case accept(media: Set<CallMedia>)
  /// Answer on a generic ring, which needs the PIN unless the session is usable.
  case answerTapped
  /// The person answered the ringing or the waiting call `callID`, and the PIN, the IP warning or
  /// the microphone still stands before the answer. It can be answered as long as its caller rings.
  case answerPending(callID: String)
  /// The person took back the Answer to `callID` before it was carried out: the call rings on.
  case answerTakenBack(callID: String)
  case decline
  case hangUp
  /// The call ended without the person: the system, another call. A ring is then missed, and a
  /// call is hung up.
  case systemEnded
  /// The system would not take the call this device started. Without its call there is no audio
  /// session, so the call cannot start.
  case systemRefused
  /// Ends the running call and answers the waiting call `callID`, no other.
  case endAndAnswerWaiting(callID: String)
  case declineWaiting
  /// Another device of ours turned `callID`, a call of the chat `conversationID`, down
  /// (`CallHandledBody`).
  case declinedElsewhere(callID: String, conversationID: String)
  /// The user turned the camera on or off during the call. Turning it on in a call that does not
  /// send video yet is a `media` renegotiation, and the camera starts once it is answered.
  case cameraToggled(Bool)
  case pinSucceeded
  /// The app is in front of the person, where the PIN can be entered.
  case appInFront
  /// A ring wake (PushKit) with the local ring deadline already worked out (`CallRingDeadline`),
  /// for the ring `id` its payload carries, nil from a server that sends none. A wake while a
  /// generic ring waits adds its id to that ring. A wake of a ring whose frame was read, or that is
  /// over, does not ring.
  case ringWake(deadlineMs: Int64, id: String?)
  /// A cancel wake: the caller of the ring `id` gave it up. It ends the generic ring that waits on
  /// the PIN once every push it answers for is cancelled, takes them out of one that holds others,
  /// and makes their offer read later a missed call filed without a second notice.
  case ringCancelled(id: String)
  /// The ring a push woke turned out to be a group call's, which takes its system call over
  /// (`docs/protocols/group-calls.md`, "Ring wake"): the generic ring ends with no
  /// log and no notice.
  case ringTaken
  /// A `gcall-ring` naming the ring `id` came over the socket and takes no generic ring over: a
  /// wake of it does not ring, and a generic ring stops waiting on it.
  case ringRead(id: String, missed: Bool = false)
  /// The session is usable (Navia open and unlocked) or closed. A close during an engaged call
  /// is deferred by the controller; the machine only reads the fact.
  case sessionUsable(Bool)
  /// The socket authenticated, which starts the wait for the first offer.
  case socketAuthenticated

  case timerFired(CallTimerID)

  // Results of effects
  case grantReceived(token: Int, grant: IceServersGrant)
  case grantRefused(token: Int, failure: CallFailure)
  case localDescriptionReady(op: Int, sdp: String)
  case mediaFailed(op: Int)
  case relayAcked(token: Int)
  case relayFailed(token: Int, failure: CallFailure, mayBeQueued: Bool)

  // The wire. `offerReceived` carries the call lane's `age_ms` and `ring_id`. An offer during a
  // group call is a missed one: it never rings, and nothing goes back that would tell its caller of
  // the other call.
  case offerReceived(
    peer: CallPeer, signal: CallSignal, ageMs: Int64, ringID: String? = nil,
    inGroupCall: Bool = false)
  case signalReceived(peer: CallPeer, signal: CallSignal)

  // The media
  case iceState(CallIceState)
  case networkChanged
  case statsGuard(passed: Bool)
  case remoteVideoChanged(Bool)
  /// A batch of local relay candidates that the half-trickle offer or answer did not carry; the
  /// engine has already stripped non-relay ones and blanked the related addresses.
  case localCandidates(ufrag: String, candidates: [CallCandidate], complete: Bool)
  /// The engine refused the refreshed TURN servers.
  case turnServersRejected
}

/// What the machine asks the world to do. They run in the order the machine produced them, because
/// the media effects of one call must (a remote candidate after the description it belongs to).
public enum CallEffect: Sendable, Equatable {
  case requestIceServers(token: Int)
  case releaseIceServers(usernames: [String])
  case createOffer(
    callID: String, op: Int, media: Set<CallMedia>, cameraEnabled: Bool, grant: IceServersGrant)
  case createAnswer(
    callID: String, op: Int, offerSdp: String, media: Set<CallMedia>, cameraEnabled: Bool,
    grant: IceServersGrant)
  case applyRemoteAnswer(sdp: String)
  /// Set the remote description of a `renegotiate` and answer it; the answer comes back as
  /// `localDescriptionReady(op:)`.
  case applyRenegotiation(op: Int, sdp: String)
  /// A local `renegotiate` offer: an ICE restart or a media change.
  case createRenegotiation(op: Int, reason: RenegotiateReason, media: Set<CallMedia>)
  case rollbackLocalDescription
  /// Turns the camera track on or off.
  case setCameraEnabled(Bool)
  case addRemoteCandidates(ufrag: String, candidates: [CallCandidate], complete: Bool)
  case updateTurnServers(IceServersGrant)
  case closeMedia
  /// The call that was on is over and the one in the state takes its place in the same step, so the
  /// system call of the first ends and the second starts one of its own. `answered` when the person
  /// answered the waiting call by ending the running one. Glare goes on as one call.
  case systemCallReplaced
  case send(token: Int, peer: CallPeer, signal: CallSignal)
  case startTimer(CallTimerID, afterMs: Int64)
  case cancelTimer(CallTimerID)
  case file(CallRecord)
  case markSeen(callID: String, ended: Bool)
  /// A generic "Missed call" notification: it never names the caller, like a message's. `peer` is
  /// only for the mute of its chat, nil for a ring that never got its offer.
  case notifyMissed(media: Set<CallMedia>, peer: CallPeer?, callID: String?)
  /// The ring `id` a push woke is over, however it ended: the push state records it, so a cancel
  /// for it shows "Call ended" and the same push replayed rings nothing.
  case ringFinished(id: String)
  case requestPin
  /// The person turned `callID` down here: their other devices are to stop ringing for it. It began
  /// to ring at `startedAtMs`, on the clock of the machine's events.
  case tellOwnDevices(callID: String, peer: CallPeer, startedAtMs: Int64)
  /// `callID` was turned down on another device: a missed-call notice need not stand for it.
  case withdrawMissed(callID: String)
  /// The Answer of a ring that had to wait for the PIN or its offer was taken: a group ring that
  /// still sounds beside it ends as missed.
  case missGroupRings
  /// This phone rings for the call `callID` of `peer`, whose offer was `ageMs` old.
  case rings(peer: CallPeer, callID: String, ageMs: Int64)
  /// Dial if the socket is down and drain the call lane.
  case drain
  case runStatsGuard
  /// The foreground redial after a ring wake with a usable session and no offer.
  case redial
}

/// A call to file in the visible log; the controller stamps the wall clock.
public struct CallRecord: Sendable, Hashable {
  public let callID: String
  public let peer: CallPeer
  public let direction: CallDirection
  public let media: Set<CallMedia>
  public let outcome: CallOutcome
  /// How long the call was connected, from the monotonic clock.
  public let connectedDurationMs: Int64?
  /// When the call began to ring or to dial, on the clock of the machine's events: the controller
  /// turns it into the wall-clock time of the row.
  public let startedAtMs: Int64

  public init(
    callID: String, peer: CallPeer, direction: CallDirection, media: Set<CallMedia>,
    outcome: CallOutcome, connectedDurationMs: Int64?, startedAtMs: Int64
  ) {
    self.startedAtMs = startedAtMs
    self.callID = callID
    self.peer = peer
    self.direction = direction
    self.media = media
    self.outcome = outcome
    self.connectedDurationMs = connectedDurationMs
  }
}

/// The local ring deadline of a push-woken ring (`docs/protocols/calls.md`, "State machine"):
/// `max(10 s, 50 s - clamp(age, 0, 40 s))` where the age is the network time minus the push's
/// `sentTime`; without a network time 40 s. The device's own wall clock is never compared with a
/// push time.
public enum CallRingDeadline {
  public static func ms(pushAgeMs: Int64?) -> Int64 {
    guard let pushAgeMs else { return CallConstants.ringDeadlineWithoutNetworkTimeMs }
    let clamped = min(max(pushAgeMs, 0), CallConstants.ringDeadlineMaxPushAgeMs)
    return max(CallConstants.ringDeadlineMinMs, CallConstants.ringDeadlineBaseMs - clamped)
  }
}
