import Foundation
import NyxCallProtocol
import NyxDomain

/// The result of relaying one signal (`docs/protocols/calls.md`, "Mediator control plane").
public enum CallRelayResult: Sendable, Equatable {
  /// The mediator ACKed it, or answered `replayed`, which is the same thing.
  case acked
  /// It did not go. `mayBeQueued` is true when the frame was written and its fate is unknown.
  case failed(CallFailure, mayBeQueued: Bool)
}

/// The result of an `ice-servers-request` (`docs/protocols/calls.md`, "Mediator control plane").
public enum CallGrantResult: Sendable, Equatable {
  case granted(IceServersGrant)
  case refused(CallFailure)
}

extension CallSignal {
  /// Whether this signal belongs to a call under way, which goes on over a lost connection: it goes
  /// out on the next one, while a call that is not set up yet fails at once.
  var waitsForConnection: Bool {
    switch payload {
    case .renegotiate, .ice: true
    case .answer(let rev, _, _): rev > 1
    case .offer, .end, .screenShare, .ringing: false
    }
  }
}

/// The signalling of calls over the mediator's control plane. The one implementation is
/// `MediatorCallSignaling`; the controller's tests use a scripted one.
public protocol CallSignaling: Sendable {
  /// Packs `signal` for `peer`, relays it, and resends it with the same id after a stale session or
  /// a lost answer: once, or on every new connection for as long as the call may reconnect when the
  /// signal is one of a call under way. A cancelled caller stops the wait.
  func relay(_ signal: CallSignal, to peer: CallPeer) async -> CallRelayResult

  /// A fresh `ice-servers-request` from `ourDid`, the DID of ours the call runs on (a mailbox asks
  /// on its own socket, not the main one), waiting up to 10 s for the reply. The TURN limit is
  /// per DID.
  func requestIceServers(from ourDid: String?) async -> CallGrantResult

  /// `ice-servers-release` for each username, best effort, on the socket of `ourDid`.
  func release(usernames: [String], from ourDid: String?) async
}

/// What a media engine reports.
public enum CallMediaEvent: Sendable, Equatable {
  case iceState(CallIceStateReport)
  case localCandidates(ufrag: String, candidates: [CallCandidate], complete: Bool)
  case remoteVideo(Bool)
}

/// `CallIceState` of NyxCallCore, repeated so the engine port needs no logic module.
public enum CallIceStateReport: Sendable, Equatable {
  case connected
  case disconnected
  case failed
}

/// The media half of a call: one PeerConnection with the policy of `docs/protocols/calls.md`,
/// "Media". Everything it returns is already relay-only: local descriptions have their non-relay
/// candidates stripped and related addresses blanked, remote ones are filtered the same way before
/// they are applied.
public protocol CallMediaEngine: Sendable {
  var events: AsyncStream<CallMediaEvent> { get }

  /// Creates the PeerConnection with `grant`, the tracks for `media` (the camera on only when
  /// `cameraEnabled`), `createOffer`, `setLocalDescription`, and gathers for at most 1.5 s.
  func createOffer(media: Set<CallMedia>, cameraEnabled: Bool, grant: IceServersGrant) async throws
    -> String

  /// Creates the PeerConnection, applies `offerSdp`, answers it and gathers for at most 1.5 s.
  func createAnswer(
    offerSdp: String, media: Set<CallMedia>, cameraEnabled: Bool, grant: IceServersGrant
  ) async throws -> String

  func applyRemoteAnswer(sdp: String) async throws
  /// Applies a remote `renegotiate` and returns the answer.
  func applyRenegotiation(sdp: String) async throws -> String
  /// A local description for an ICE restart or a media change.
  func createRenegotiation(reason: RenegotiateReason, media: Set<CallMedia>) async throws -> String
  func rollbackLocalDescription() async
  func addRemoteCandidates(ufrag: String, candidates: [CallCandidate], complete: Bool) async
  /// False when the engine refused the new servers.
  func updateTurnServers(_ grant: IceServersGrant) async -> Bool

  /// The `getStats` guard (`docs/protocols/calls.md`, "Media"): the selected local candidate is
  /// `relay` with a relay protocol, and the remote one is `relay` or a `prflx` that matches a
  /// signalled relay address.
  func relayGuardPasses() async -> Bool

  func setMuted(_ muted: Bool) async
  func setCameraEnabled(_ enabled: Bool) async
  func flipCamera() async
  func setAudioEnabled(_ enabled: Bool) async
  func close() async
}

/// Builds the engine of one call.
public protocol CallMediaEngineFactory: Sendable {
  func make() -> any CallMediaEngine
  /// Turns the shared call audio on or off when no engine is there to do it.
  func setAudioEnabled(_ enabled: Bool) async
}

/// The system's call surface: CallKit. Everything a lock screen, a watch or a car shows about a
/// call goes through it, and it is always generic: the name is "Nyx", never the contact's.
public protocol CallSystem: Sendable {
  var events: AsyncStream<CallSystemEvent> { get }

  /// Reports a new incoming call under `uuid`. A call already reported under it is not an error.
  func reportIncoming(uuid: UUID, hasVideo: Bool) async throws
  /// Reports a new incoming call whose Answer brings the app forward, for the PIN: it shows as a
  /// video call, the only kind the system unlocks the phone for, with wording that says so.
  func reportIncomingOpeningApp(uuid: UUID) async throws
  /// The call of a ring that opened the app is read: from now on it shows as what it is.
  func reportIncomingRead(uuid: UUID, hasVideo: Bool) async
  func reportOutgoingStarted(uuid: UUID, hasVideo: Bool) async
  func reportConnected(uuid: UUID) async
  func reportEnded(uuid: UUID, reason: CallSystemEndReason) async
  func reportMuted(uuid: UUID, muted: Bool) async
  /// Asks the system to answer / end the call, as if the user had done it on its own surface.
  func requestAnswer(uuid: UUID) async
  func requestEnd(uuid: UUID) async
  /// An answered incoming call that waits for the person before it connects: the system shows it as
  /// connecting, with no audio session and no media. CallKit's own answer action is fulfilled at
  /// once, which is what keeps the call from timing out, so the real provider has nothing to add.
  func reportConnecting(uuid: UUID) async
  /// A call that rang as voice, such as a push-woken one, turned out to carry video: the system
  /// shows it as a video call and starts it on the loudspeaker.
  func reportIncomingVideo(uuid: UUID) async
}

extension CallSystem {
  public func reportIncomingVideo(uuid: UUID) async {}
  public func reportConnecting(uuid: UUID) async {}
}

public enum CallSystemEndReason: Sendable, Equatable {
  case remoteEnded
  case unanswered
  case failed
  case declinedElsewhere
  /// Another device of ours answered the call.
  case answeredElsewhere
}

/// Why the system refused to show an incoming call.
public enum CallSystemReportError: Error, Equatable {
  /// A Focus, Do Not Disturb or the block list filtered the call. The call must not ring anywhere
  /// else.
  case filtered
  /// The system already shows a call under this UUID.
  case alreadyReported
}

public enum CallSystemEvent: Sendable, Equatable {
  /// The user answered on the system surface.
  case answer(UUID)
  /// The call was ended on the system: by the person there, or not (`CallSystemEndSource`).
  case end(UUID, CallSystemEndSource)
  case mute(UUID, Bool)
  /// The system activated or deactivated the audio session: media may start or must stop.
  case audioSession(active: Bool)
  /// The system would not take the call this device started: it has no audio session for it.
  case startRefused(UUID)
  /// The system dropped every call it knew: the call in progress is over.
  case reset
}

/// The time of the controller: a monotonic clock and a way to wait on it.
public protocol CallClock: Sendable {
  func nowMs() -> Int64
  func sleep(ms: Int64) async throws
}

public struct ContinuousCallClock: CallClock {
  private let origin = ContinuousClock.now

  public init() {}

  public func nowMs() -> Int64 {
    let elapsed = ContinuousClock.now - origin
    return Int64(elapsed.components.seconds) * 1_000
      + Int64(elapsed.components.attoseconds / 1_000_000_000_000_000)
  }

  public func sleep(ms: Int64) async throws {
    try await Task.sleep(for: .milliseconds(ms))
  }
}

/// The side effects of a call the controller does not own: the PIN, the socket and the
/// notifications.
public protocol CallEnvironment: Sendable {
  /// Asks for the PIN in the call screen; true once the session is usable.
  func requestPin() async -> Bool
  /// Whether an answered ring waits for the PIN or its call, so the route to the mediator may get
  /// ready. No request goes out for it.
  func wantRoute(_ wanted: Bool) async
  /// A group ring that still sounds ends as missed: a one-to-one ring beside it was answered.
  func missGroupRings() async
  /// Dials the mediator when the socket is down and drains the call lane.
  func dialAndDrain() async
  /// The redial after a ring wake with a usable session and no offer.
  func redial() async
  /// A generic "Missed call" notification, with no name.
  func notifyMissed(media: Set<CallMedia>, callID: String?) async
  /// Posts or withdraws the one silent "Incoming call" notice of a muted chat's call: passive, no
  /// sound, no name.
  func showSilentIncoming(_ shown: Bool) async
  /// Posts or withdraws the generic "Open Nyx to confirm this call" notice of an answer held for
  /// the IP warning of a mailbox call.
  func showConfirmNeeded(_ shown: Bool) async
  /// The ring `id` a push woke is over.
  func ringFinished(id: String) async
  /// The person turned `callID`, on the chat where we are `ourDid`, down here. It began to ring
  /// `ageMs` ago. The other devices of the account are to stop ringing for it.
  func turnedDown(callID: String, conversationID: String, ourDid: String, ageMs: Int64) async
  /// The missed-call notice need not stand for `callID` any more, and goes once it stands for no
  /// call. It comes behind the `notifyMissed` of that call.
  func withdrawMissed(callID: String) async
  /// Wall clock in milliseconds, for the log only.
  func wallClockMs() -> Int64
}

extension CallEnvironment {
  public func wantRoute(_ wanted: Bool) async {}
  public func showConfirmNeeded(_ shown: Bool) async {}
  public func ringFinished(id: String) async {}
}

/// Which conversation a call-lane message belongs to (`docs/protocols/calls.md`, "The call protocol
/// `navia-call/1.0`"): the peer of an `ACTIVE` `DIRECT` conversation that is not blocked, with
/// `to[0]` our DID in it.
public protocol CallPeerResolver: Sendable {
  func peer(from peerDid: String, to ourDid: String) async -> CallPeer?
  /// Whether the chat of the pair is one the person blocked.
  func isBlocked(from peerDid: String, to ourDid: String) async -> Bool
}
