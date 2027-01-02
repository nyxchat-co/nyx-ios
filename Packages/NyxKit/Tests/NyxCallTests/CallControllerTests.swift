import Foundation
import NyxCallCore
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxCall
@testable import NyxNetwork

private let peer = CallPeer(
  conversationID: "c1", ourDid: "did:peer:2.ours", peerDid: "did:peer:2.theirs", displayName: "Ana")
private let grant = IceServersGrant(
  servers: [TurnServer(urls: ["turn:t.example:3478"], username: "u", credential: "p")],
  ttlSeconds: 600)

private actor Recorder {
  var relayed: [CallSignal] = []
  var released: [[String]] = []
  var grantsAsked: [String?] = []
  var releasedFrom: [String?] = []
  var incoming: [UUID] = []
  /// The rings whose Answer opens the app, and what each was shown as once its call was read.
  var opening: [UUID] = []
  var read: [Bool] = []
  var outgoing: [UUID] = []
  var ended: [(UUID, CallSystemEndReason)] = []
  var endRequests: [UUID] = []
  private(set) var answerRequests = 0
  /// The rings, the starts and the ends the system was told of, in order.
  enum SurfaceStep: Equatable {
    case rang(UUID)
    case started(UUID)
    case over(UUID)
  }
  var surface: [SurfaceStep] = []
  var filed: [CallLogEntry] = []
  var offersCreated = 0
  var notices: [Bool] = []
  var confirmNotices: [Bool] = []
  var connecting: [UUID] = []
  var missed = 0
  var turnedDown: [String] = []
  var withdrawn = 0
  var groupRingsMissed = 0
  /// The chats whose mute was looked up, in order.
  var muteChecks: [String] = []
  var audio: [Bool] = []
  var microphone: [Bool] = []
  var routes: [Bool] = []

  func relayed(_ signal: CallSignal) { relayed.append(signal) }
  func released(_ names: [String]) { released.append(names) }
  func groupRingMissed() { groupRingsMissed += 1 }
  func toldOfDecline(_ line: String) { turnedDown.append(line) }
  func withdrew() { withdrawn += 1 }
  func asked(_ ourDid: String?) { grantsAsked.append(ourDid) }
  func releasedOn(_ ourDid: String?) { releasedFrom.append(ourDid) }
  func incoming(_ uuid: UUID) {
    incoming.append(uuid)
    surface.append(.rang(uuid))
  }
  func opening(_ uuid: UUID) { opening.append(uuid) }
  func read(hasVideo: Bool) { read.append(hasVideo) }
  func outgoing(_ uuid: UUID) {
    outgoing.append(uuid)
    surface.append(.started(uuid))
  }
  func ended(_ uuid: UUID, _ reason: CallSystemEndReason) {
    ended.append((uuid, reason))
    surface.append(.over(uuid))
  }
  func answerRequested() { answerRequests += 1 }
  func endRequested(_ uuid: UUID) {
    endRequests.append(uuid)
    surface.append(.over(uuid))
  }
  func filed(_ entry: CallLogEntry) { filed.append(entry) }
  func offerCreated() { offersCreated += 1 }
  func notice(_ shown: Bool) { notices.append(shown) }
  func connectingReported(_ uuid: UUID) { connecting.append(uuid) }
  func confirmNotice(_ shown: Bool) { confirmNotices.append(shown) }
  func missedPosted() { missed += 1 }
  func muteChecked(_ conversationID: String) { muteChecks.append(conversationID) }
  func route(_ wanted: Bool) { routes.append(wanted) }
  func audio(_ enabled: Bool) { audio.append(enabled) }
  func microphone(muted: Bool) { microphone.append(muted) }
}

private struct FakeSignaling: CallSignaling {
  let recorder: Recorder
  /// When set, a grant request waits for the test to let it through, as a mailbox link's
  /// bring-up does.
  var grantGate: AsyncStream<Void>?
  /// Whether an `ice` batch waits, as one with no connection does, until its task is cancelled.
  var iceWaits = false
  /// When set, an `answer` is answered with what the test sends here, once it does.
  var answers: AsyncStream<CallRelayResult>?
  func relay(_ signal: CallSignal, to peer: CallPeer) async -> CallRelayResult {
    await recorder.relayed(signal)
    if let answers, signal.kind == .answer {
      for await result in answers { return result }
    }
    if iceWaits, signal.kind == .ice {
      try? await Task.sleep(for: .seconds(3_600))
      return .failed(.unavailable, mayBeQueued: true)
    }
    return .acked
  }
  func requestIceServers(from ourDid: String?) async -> CallGrantResult {
    await recorder.asked(ourDid)
    if let grantGate { for await _ in grantGate { break } }
    return .granted(grant)
  }
  func release(usernames: [String], from ourDid: String?) async {
    await recorder.released(usernames)
    await recorder.releasedOn(ourDid)
  }
}

private final class FakeEngine: CallMediaEngine, @unchecked Sendable {
  let events = AsyncStream<CallMediaEvent> { _ in }
  let recorder: Recorder
  init(recorder: Recorder) { self.recorder = recorder }

  func createOffer(media: Set<CallMedia>, cameraEnabled: Bool, grant: IceServersGrant) async throws
    -> String
  {
    await recorder.offerCreated()
    return "v=0 offer"
  }
  func createAnswer(
    offerSdp: String, media: Set<CallMedia>, cameraEnabled: Bool, grant: IceServersGrant
  ) async throws -> String { "v=0 answer" }
  func applyRemoteAnswer(sdp: String) async throws {}
  func applyRenegotiation(sdp: String) async throws -> String { "v=0 answer" }
  func createRenegotiation(reason: RenegotiateReason, media: Set<CallMedia>) async throws -> String
  {
    "v=0 offer"
  }
  func rollbackLocalDescription() async {}
  func addRemoteCandidates(ufrag: String, candidates: [CallCandidate], complete: Bool) async {}
  func updateTurnServers(_ grant: IceServersGrant) async -> Bool { true }
  func relayGuardPasses() async -> Bool { true }
  func setMuted(_ muted: Bool) async { await recorder.microphone(muted: muted) }
  func setCameraEnabled(_ enabled: Bool) async {}
  func flipCamera() async {}
  func setAudioEnabled(_ enabled: Bool) async { await recorder.audio(enabled) }
  func close() async {}
}

private struct FakeEngines: CallMediaEngineFactory {
  let recorder: Recorder
  func make() -> any CallMediaEngine { FakeEngine(recorder: recorder) }
  func setAudioEnabled(_ enabled: Bool) async { await recorder.audio(enabled) }
}

private final class FakeSystem: CallSystem, @unchecked Sendable {
  let events: AsyncStream<CallSystemEvent>
  /// What CallKit tells the controller, for a test that plays it.
  let callKit: AsyncStream<CallSystemEvent>.Continuation
  let recorder: Recorder
  let reportFailure: (any Error)?
  /// When set, an end waits for the test to let it through, as CallKit takes its time.
  let endGate: AsyncStream<Void>?
  init(
    recorder: Recorder, reportFailure: (any Error)? = nil, endGate: AsyncStream<Void>? = nil
  ) {
    self.recorder = recorder
    self.endGate = endGate
    self.reportFailure = reportFailure
    (events, callKit) = AsyncStream.makeStream(of: CallSystemEvent.self)
  }

  func reportIncoming(uuid: UUID, hasVideo: Bool) async throws {
    if let reportFailure { throw reportFailure }
    await recorder.incoming(uuid)
  }
  func reportIncomingOpeningApp(uuid: UUID) async throws { await recorder.opening(uuid) }
  func reportIncomingRead(uuid: UUID, hasVideo: Bool) async {
    await recorder.read(hasVideo: hasVideo)
  }
  func reportOutgoingStarted(uuid: UUID, hasVideo: Bool) async { await recorder.outgoing(uuid) }
  func reportConnected(uuid: UUID) async {}
  func reportEnded(uuid: UUID, reason: CallSystemEndReason) async {
    await recorder.ended(uuid, reason)
  }
  func reportMuted(uuid: UUID, muted: Bool) async {}
  /// CallKit performs every Answer it is asked for, an answered call's too.
  func requestAnswer(uuid: UUID) async {
    await recorder.answerRequested()
    callKit.yield(.answer(uuid))
  }
  func requestEnd(uuid: UUID) async {
    await recorder.endRequested(uuid)
    if let endGate { for await _ in endGate { break } }
  }
  func reportConnecting(uuid: UUID) async { await recorder.connectingReported(uuid) }
}

private struct FakeStore: CallStore {
  let recorder: Recorder
  var muted: Set<String> = []
  var interrupted: [CallLogEntry] = []
  func isMuted(conversationID: String) async -> Bool {
    await recorder.muteChecked(conversationID)
    return muted.contains(conversationID)
  }
  func file(_ entry: CallLogEntry) async throws { await recorder.filed(entry) }
  func observeLog() -> AsyncStream<[CallLogEntry]> { AsyncStream { $0.finish() } }
  func log(conversationID: String) async throws -> [CallLogEntry] { [] }
  func markSeen(callID: String, ended: Bool) async throws {}
  func seen() async throws -> [String: Bool] { [:] }
  func inProgress() async throws -> [CallLogEntry] { interrupted }
  func callPeer(conversationID: String) async throws -> CallPeer? { peer }
  func prune() async throws {}
}

private struct FakeEnvironment: CallEnvironment {
  let recorder: Recorder
  var takesPin = true
  func requestPin() async -> Bool { takesPin }
  func wantRoute(_ wanted: Bool) async { await recorder.route(wanted) }
  func missGroupRings() async { await recorder.groupRingMissed() }
  func dialAndDrain() async {}
  func redial() async {}
  func notifyMissed(media: Set<CallMedia>, callID: String?) async {
    await recorder.missedPosted()
  }
  func showSilentIncoming(_ shown: Bool) async { await recorder.notice(shown) }
  func showConfirmNeeded(_ shown: Bool) async { await recorder.confirmNotice(shown) }
  func turnedDown(callID: String, conversationID: String, ourDid: String, ageMs: Int64) async {
    await recorder.toldOfDecline("\(callID) \(conversationID) \(ourDid) \(ageMs)")
  }
  func withdrawMissed(callID: String) async { await recorder.withdrew() }
  func wallClockMs() -> Int64 { 1_000_000 }
}

private struct FrozenClock: CallClock {
  func nowMs() -> Int64 { 0 }
  func sleep(ms: Int64) async throws { try await Task.sleep(for: .seconds(3_600)) }
}

/// Only the wait for the IP warning's confirmation ends at once; the ring's
/// own deadline never comes.
private struct HastyClock: CallClock {
  func nowMs() -> Int64 { 0 }
  func sleep(ms: Int64) async throws {
    if ms != CallController.heldAnswerMs { try await Task.sleep(for: .seconds(3_600)) }
  }
}

/// A clock that moves only when the test advances it: a sleep ends once its deadline is reached.
private final class ScriptedCallClock: CallClock {
  private let state = OSAllocatedUnfairLock(
    initialState: (
      now: Int64(0), sleepers: [(deadline: Int64, wake: CheckedContinuation<Void, Never>)]()
    ))

  func nowMs() -> Int64 { state.withLock { $0.now } }

  func sleep(ms: Int64) async throws {
    await withCheckedContinuation { continuation in
      let due = state.withLock { state -> Bool in
        let deadline = state.now + ms
        if deadline <= state.now { return true }
        state.sleepers.append((deadline, continuation))
        return false
      }
      if due { continuation.resume() }
    }
  }

  /// When the sleeps under way end.
  var deadlines: [Int64] { state.withLock { $0.sleepers.map(\.deadline) } }

  func advance(ms: Int64) {
    let due = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.now += ms
      let due = state.sleepers.filter { $0.deadline <= state.now }.map(\.wake)
      state.sleepers.removeAll { $0.deadline <= state.now }
      return due
    }
    for continuation in due { continuation.resume() }
  }
}

/// A clock whose sleeps end only when the test says so, and then only the ones already waiting.
private final class ManualCallClock: CallClock {
  private let waiters = OSAllocatedUnfairLock(initialState: [CheckedContinuation<Void, Never>]())
  private let now = OSAllocatedUnfairLock(initialState: Int64(0))

  func nowMs() -> Int64 { now.withLock { $0 } }

  func sleep(ms: Int64) async throws {
    await withCheckedContinuation { continuation in waiters.withLock { $0.append(continuation) } }
  }

  var sleeping: Int { waiters.withLock { $0.count } }

  func pass(ms: Int64) { now.withLock { $0 += ms } }

  func fire() {
    // What fires has waited its whole time: a minute is past
    pass(ms: 60_000)
    let ended = waiters.withLock { held -> [CheckedContinuation<Void, Never>] in
      defer { held = [] }
      return held
    }
    for continuation in ended { continuation.resume() }
  }
}

private actor Foreground {
  var active: Bool
  init(_ active: Bool) { self.active = active }
  func set(_ active: Bool) { self.active = active }
}

private let callID = "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"
private let ringingOffer = CallSignal(
  callId: callID, seq: 1, payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))

private let otherChat = CallPeer(
  conversationID: "c2", ourDid: "did:peer:2.other", peerDid: "did:peer:2.theirs2",
  displayName: "Boris")
private let thirdChat = CallPeer(
  conversationID: "c3", ourDid: "did:peer:2.ours", peerDid: "did:peer:2.theirs3",
  displayName: "Vera")
private let secondID = "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"
private let thirdID = "8b2d3b8f-4caf-4d62-8b1f-2e3a4c5d6e7f"

private func offer(_ id: String) -> CallSignal {
  CallSignal(callId: id, seq: 1, payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))
}

private let ringID = "a0a1a2a3a4a5a6a7"
private let otherRingID = "b0b1b2b3b4b5b6b7"

private struct ReportRefused: Error {}

/// The media of the answer the system holds for the open question, nil when it holds none.
private func heldMedia(_ controller: CallController) async -> Set<CallMedia>? {
  if case .ipWarning(_, let media, true) = await controller.state.question { media } else { nil }
}

private func makeController(
  _ recorder: Recorder, foreground: Foreground? = nil, reportFailure: (any Error)? = nil,
  muted: Set<String> = [], mailboxes: Set<String> = [], hasty: Bool = false,
  clock: (any CallClock)? = nil, holds: LinkHolds? = nil, leavesTor: Bool = false,
  grantGate: AsyncStream<Void>? = nil, system: FakeSystem? = nil, iceWaits: Bool = false,
  takesPin: Bool = true, answerNeedsApp: Bool = false, interrupted: [CallLogEntry] = [],
  isLocked: @escaping @Sendable () -> Bool = { false }, usesTor: (@Sendable () -> Bool)? = nil,
  answers: AsyncStream<CallRelayResult>? = nil, signaling: (any CallSignaling)? = nil,
  rang: @escaping @Sendable (_ callID: String, _ peer: CallPeer, _ ageMs: Int64) async -> Void =
    { _, _, _ in }
) -> CallController {
  CallController(
    signaling: signaling
      ?? FakeSignaling(
        recorder: recorder, grantGate: grantGate, iceWaits: iceWaits, answers: answers),
    engines: FakeEngines(recorder: recorder),
    system: system ?? FakeSystem(recorder: recorder, reportFailure: reportFailure),
    store: FakeStore(recorder: recorder, muted: muted, interrupted: interrupted),
    environment: FakeEnvironment(recorder: recorder, takesPin: takesPin),
    clock: clock ?? (hasty ? HastyClock() : FrozenClock()),
    rang: rang,
    isAppActive: { await foreground?.active ?? false },
    answerNeedsApp: { answerNeedsApp },
    isMailbox: { mailboxes.contains($0) },
    holdLink: { did, held in holds?.record(held ? "hold:\(did)" : "release:\(did)") },
    leavesTor: { usesTor?() ?? leavesTor }, isLocked: isLocked)
}

/// This device's own DID in the chat of `peer`, on a linked device.
private let ownDevice = "did:peer:2.device"

/// `peer` as a linked device resolves it: our root, and the DID it speaks as.
private let linkedPeer = CallPeer(
  conversationID: peer.conversationID, ourDid: peer.ourDid, peerDid: peer.peerDid,
  displayName: peer.displayName, deviceDid: ownDevice)

private struct LinkedDevices: CallDevices {
  func peerDids(_ root: String) async -> [String] { [root] }
  func ourDid(_ root: String) async -> String? { ownDevice }
  func mayCall(from wireDid: String) async -> Bool { true }
}

/// What is written on the mailbox links, and from which DID; a TURN request is answered.
private final class MailboxWire: WhistleControl {
  private let lines = OSAllocatedUnfairLock(initialState: [(did: String, type: String)]())
  var dids: Set<String> { Set(lines.withLock { $0.map(\.did) }) }
  var types: [String] { lines.withLock { $0.map(\.type) } }

  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    lines.withLock { $0.append((whistleDid, type)) }
    let result: ControlResult =
      type == CallRelay.typeIceServersRequest
      ? .replied(
        type: CallRelay.typeIceServers,
        body: #"{"ice_transport_policy":"relay","ttl_s":600,"ice_servers":"#
          + #"[{"urls":["turn:t.example:3478"],"username":"u","credential":"p"}]}"#)
      : .acked
    return ControlReply(result: result, connectionId: 1)
  }

  func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}

/// The signaling of a linked device whose mailbox links are `mailbox`. The main socket is up and
/// offers calls, so that whatever would go on it is seen in `main`.
private func linkedSignaling(
  mailbox: MailboxWire, main: FakeConnectionWriter,
  introduced: @escaping @Sendable (CallPeer) async -> Bool = { _ in true }
) -> MediatorCallSignaling {
  let correlator = ControlCorrelator()
  correlator.onAuthenticated(
    connectionID: 1,
    session: MediatorSession(nonce: "nxOV5L-Q5IU1RQVVwZqaVg", features: [.call, .iceServers]))
  let dids = FakeMediatorDidRepository()
  dids.did = "did:peer:2.socket"
  let packer = FakeFramePacker()
  packer.answer { _ in .packed(#"{"protected":"p","ciphertext":"c"}"#) }
  let client = MediatorControlClient(
    correlator: correlator, writer: { main }, packer: packer, mediatorDidRepository: dids,
    lockDeadlineCheck: FakeLockDeadlineCheck(), mediatorDID: "did:peer:2.mediator")
  return MediatorCallSignaling(
    client: client, packer: packer, ringAuthority: FakeCallRingAuthority(),
    firstWriteHeld: { _ in false }, introduced: introduced, isMailbox: { $0 == ownDevice },
    mailboxControl: mailbox,
    devices: LinkedDevices())
}

/// The holds and releases of a mailbox link the controller asked for, in order.
private final class LinkHolds: Sendable {
  private let lines = OSAllocatedUnfairLock(initialState: [String]())
  func record(_ line: String) { lines.withLock { $0.append(line) } }
  var all: [String] { lines.withLock { $0 } }
}

/// Waits until `condition` holds, as the controller runs its effects on lanes of their own.
private func eventually(_ condition: () async -> Bool) async -> Bool {
  for _ in 0..<200 {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return false
}

@Suite struct CallControllerTests {
  @Test("answering a push ring ends a group ring that sounds, and the ring alone ends none")
  func answerMissesGroupRings() async {
    let recorder = Recorder()
    let controller = makeController(recorder)
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: "a0a1a2a3a4a5a6a7")
    #expect(await recorder.groupRingsMissed == 0)

    await controller.handle(.answerTapped)

    #expect(await eventually { await recorder.groupRingsMissed == 1 })
  }

  @Test("an outgoing call asks for TURN, builds the offer and relays it, and shows as outgoing")
  func outgoingCall() async {
    let recorder = Recorder()
    let controller = makeController(recorder)

    await controller.handle(.start(peer: peer, media: [.audio]))

    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })
    #expect(await recorder.offersCreated == 1)
    #expect(await recorder.outgoing.count == 1)
  }

  @Test("hanging up an outgoing call ends it on the system, relays end, and files the call")
  func hangUp() async {
    let recorder = Recorder()
    let controller = makeController(recorder)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })

    await controller.handle(.hangUp)

    #expect(await eventually { await recorder.relayed.contains { $0.kind == .end } })
    #expect(await eventually { await !recorder.endRequests.isEmpty })
    #expect(await eventually { await !recorder.filed.isEmpty })
    #expect(await eventually { await recorder.released.first == ["u"] })
  }

  @Test("a call hung up while its contact learns of this device sends neither offer nor end")
  func hungUpDuringTheAnnouncement() async {
    let recorder = Recorder()
    let mailbox = MailboxWire()
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    let asks = OSAllocatedUnfairLock(initialState: 0)
    let signaling = linkedSignaling(
      mailbox: mailbox, main: FakeConnectionWriter(),
      introduced: { _ in
        // The first call waits; a cancelled wait ends at once
        if asks.withLock({
          $0 += 1
          return $0 == 1
        }) {
          for await _ in gate { break }
        }
        return true
      })
    // The controller is given no mailbox chat, so that `start` asks for no confirmation
    let controller = makeController(recorder, signaling: signaling)
    let relays = { mailbox.types.filter { $0 == CallRelay.typeRelay }.count }
    await controller.handle(.start(peer: linkedPeer, media: [.audio]))
    #expect(await eventually { asks.withLock { $0 } == 1 })

    await controller.handle(.hangUp)
    release.yield()
    // A second call: once its offer is out, whatever was before it in line has been
    await controller.handle(.start(peer: linkedPeer, media: [.audio]))
    #expect(await eventually { asks.withLock { $0 } == 2 })
    #expect(await eventually { relays() >= 1 })

    #expect(relays() == 1)
  }

  @Test("a signal that waits for a connection does not hold back the end of its call")
  func endPassesAWaitingSignal() async {
    let recorder = Recorder()
    let controller = makeController(recorder, iceWaits: true)
    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })
    for ufrag in ["a", "b"] {
      await controller.handle(.localCandidates(ufrag: ufrag, candidates: [], complete: true))
    }
    #expect(await eventually { await recorder.relayed.last?.kind == .ice })

    await controller.handle(.hangUp)

    #expect(await eventually { await recorder.relayed.last?.kind == .end })
    #expect(await recorder.relayed.map(\.kind) == [.offer, .ice, .end])
  }

  @Test("a call hung up before an answer turns the call audio off when CallKit deactivates it")
  func audioOffAfterUnansweredEnd() async {
    let recorder = Recorder()
    let system = FakeSystem(recorder: recorder)
    let controller = makeController(recorder, system: system)
    await controller.bind()
    await controller.handle(.start(peer: peer, media: [.audio]))
    system.callKit.yield(.audioSession(active: true))
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })
    #expect(await eventually { await recorder.audio.last == true })

    // A microphone granted during the call starts the audio anew
    let before = await recorder.audio.count
    await controller.restartAudio()
    #expect(await eventually { await recorder.audio.dropFirst(before) == [false, true] })

    await controller.handle(.hangUp)
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .end } })
    system.callKit.yield(.audioSession(active: false))

    #expect(await eventually { await recorder.audio.last == false })
  }

  @Test(
    "a mute before the grant reaches the engine when it is made, and the next call starts unmuted")
  func muteBeforeTheGrant() async {
    let recorder = Recorder()
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    let controller = makeController(recorder, grantGate: gate)
    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await eventually { await recorder.grantsAsked.count == 1 })
    await controller.setMuted(true)
    release.yield()
    #expect(await eventually { await recorder.offersCreated == 1 })
    #expect(await eventually { await recorder.microphone == [true] })

    await controller.handle(.hangUp)
    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await eventually { await recorder.grantsAsked.count == 2 })
    release.yield()

    #expect(await eventually { await recorder.offersCreated == 2 })
    #expect(await eventually { await recorder.microphone.last == false })
  }

  @Test(
    "an unmuted offer on the open socket is reported to CallKit, whether the app is active or not",
    arguments: [true, false])
  func socketOffer(active: Bool) async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(active))

    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    #expect(await controller.state.phase == .ringing)
    #expect(await recorder.incoming.count == 1)
    #expect(await recorder.notices.isEmpty)
  }

  @Test(
    "a refused report leaves the call on the in-app screen and is not tried again",
    arguments: [
      CallSystemReportError.filtered as any Error, ReportRefused() as any Error,
    ])
  func refusedReport(failure: any Error) async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), reportFailure: failure)

    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    #expect(await controller.state.phase == .ringing)
    #expect(await recorder.incoming.isEmpty)
  }

  @Test("a call the system already shows counts as reported")
  func alreadyReported() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), reportFailure: CallSystemReportError.alreadyReported)

    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    #expect(await controller.state.phase == .ringing)
    #expect(await !controller.ringWake(uuid: UUID(), pushAgeMs: nil, id: nil))
  }

  @Test("a muted chat's call in the active app shows, answerable, with no report and no notice")
  func mutedCallInForeground() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), muted: ["c1"])

    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    #expect(await controller.state.phase == .ringing)
    #expect(await recorder.incoming.isEmpty)
    #expect(await recorder.notices.isEmpty)
  }

  @Test("a muted chat's call is not reported to CallKit when the app goes to the background")
  func mutedCallInBackground() async {
    let recorder = Recorder()
    let foreground = Foreground(true)
    let controller = makeController(recorder, foreground: foreground, muted: ["c1"])
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await foreground.set(false)
    await controller.appDidEnterBackground()
    await controller.appDidEnterBackground()

    #expect(await recorder.incoming.isEmpty)
    #expect(await recorder.notices == [true])
  }

  struct Offered: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var muted = false
    var filtered = false
    var inGroupCall = false
    var ageMs: Int64 = 100
    let rings: Bool
  }

  @Test(
    "only an offer the system rings for is told as rung",
    arguments: [
      Offered(testDescription: "a ringing call", rings: true),
      Offered(testDescription: "a muted chat's", muted: true, rings: false),
      Offered(testDescription: "one a Focus keeps quiet", filtered: true, rings: false),
      Offered(testDescription: "one during a group call", inGroupCall: true, rings: false),
      Offered(testDescription: "one whose caller gave up", ageMs: 50_000, rings: false),
    ])
  func toldAsRung(offered: Offered) async {
    let told = OSAllocatedUnfairLock<[String]>(initialState: [])
    let controller = makeController(
      Recorder(), foreground: Foreground(true),
      reportFailure: offered.filtered ? CallSystemReportError.filtered : nil,
      muted: offered.muted ? ["c1"] : [],
      rang: { callID, peer, ageMs in
        told.withLock { $0.append("\(callID) \(peer.conversationID) \(ageMs)") }
      })

    await controller.handle(
      .offerReceived(
        peer: peer, signal: ringingOffer, ageMs: offered.ageMs, inGroupCall: offered.inGroupCall))

    let expected = offered.rings ? ["\(ringingOffer.callId) c1 \(offered.ageMs)"] : []
    if offered.rings {
      #expect(await eventually { told.withLock { $0 } == expected })
    } else {
      // A look-up of the mute runs before a ring is told, so give it its turn
      try? await Task.sleep(for: .milliseconds(50))
      #expect(told.withLock { $0 } == expected)
    }
  }

  /// A notice that is not wanted ends quietly, so only a later one that is shows that none came.
  private func missAnUnmutedCall(_ controller: CallController) async {
    let unmuted = CallPeer(
      conversationID: "c9", ourDid: "did:peer:2.ours9", peerDid: "did:peer:2.ninth",
      displayName: "Ceca")
    let offer = CallSignal(
      callId: "9e1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))
    await controller.handle(.offerReceived(peer: unmuted, signal: offer, ageMs: 50_000))
  }

  @Test(
    "a missed call posts a banner unless its chat is muted", arguments: [(false, 1), (true, 0)])
  func missedBanner(muted: Bool, banners: Int) async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), muted: muted ? ["c1"] : [])

    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 50_000))

    // A muted chat's notice ends at the look-up of its mute
    #expect(await eventually { await recorder.muteChecks == ["c1"] })
    await missAnUnmutedCall(controller)
    #expect(await eventually { await recorder.missed == banners + 1 })
  }

  @Test("a missed ring with no name is announced, whatever chat the call before it was")
  func namelessMissedAfterAMutedCall() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), muted: ["c1"])
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.handle(.decline)
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID)

    await controller.handle(.timerFired(.ringDeadline))

    #expect(await eventually { await recorder.missed == 1 })
  }

  @Test(
    "a missed waiting call follows the mute of its own chat, not of the call that goes on",
    arguments: [("c1", 1), ("c2", 0)])
  func missedWaitingBanner(muted: String, banners: Int) async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), muted: [muted])
    await controller.handle(.start(peer: peer, media: [.audio]))
    let second = CallPeer(
      conversationID: "c2", ourDid: "did:peer:2.ours2", peerDid: "did:peer:2.second",
      displayName: "Bo")
    await controller.handle(.offerReceived(peer: second, signal: ringingOffer, ageMs: 100))

    await controller.handle(
      .signalReceived(
        peer: second, signal: CallSignal(callId: callID, seq: 2, payload: .end(.cancelled))))

    #expect(await eventually { await recorder.muteChecks.contains("c2") })
    await missAnUnmutedCall(controller)
    #expect(await eventually { await recorder.missed == banners + 1 })
  }

  @Test(
    "an offer during a group call sends nothing, rings nowhere and is announced unless muted",
    arguments: [([], 1), (["c1"], 0)] as [(Set<String>, Int)])
  func offerDuringAGroupCall(muted: Set<String>, banners: Int) async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), muted: muted)
    await controller.handle(.sessionUsable(true))
    await controller.offerReceived(
      peer: peer, signal: ringingOffer, ageMs: 100, ringID: nil, inGroupCall: true)

    #expect(await eventually { await recorder.filed.map(\.outcome) == [.missed] })
    #expect(await eventually { await recorder.muteChecks == ["c1"] })
    await missAnUnmutedCall(controller)
    #expect(await eventually { await recorder.missed == banners + 1 })
    #expect(await recorder.relayed.isEmpty)
    #expect(await recorder.incoming.isEmpty)
  }

  @Test(
    "a call that takes the place of an ended one rings on the system as a call of its own",
    arguments: [true, false])
  func nextCallIsANewSystemCall(hungUpHere: Bool) async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true))
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    let second = CallPeer(
      conversationID: "c2", ourDid: "did:peer:2.ours2", peerDid: "did:peer:2.second",
      displayName: "Bo")
    let secondOffer = CallSignal(
      callId: "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6f", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))
    await controller.handle(.offerReceived(peer: second, signal: secondOffer, ageMs: 100))
    await controller.setMuted(true)

    if hungUpHere {
      await controller.handle(.decline)
    } else {
      await controller.handle(
        .signalReceived(
          peer: peer, signal: CallSignal(callId: callID, seq: 2, payload: .end(.cancelled))))
    }

    let state = await controller.state
    #expect(state.phase == .ringing)
    #expect(state.peer == second)
    let rung = await recorder.incoming
    #expect(rung.count == 2 && rung[0] != rung[1])
    #expect(await recorder.endRequests == (hungUpHere ? [rung[0]] : []))
    #expect(await recorder.ended.map(\.0) == (hungUpHere ? [] : [rung[0]]))
    #expect(await recorder.surface == [.rang(rung[0]), .over(rung[0]), .rang(rung[1])])

    // The next call's microphone is on
    await controller.handle(.accept(media: [.audio]))
    #expect(await eventually { await recorder.microphone.last == false })
  }

  @Test(
    "Answer on a waiting call ends the first one's system call and starts its own, unmuted",
    arguments: [true, false])
  func answeredWaitingCallIsANewSystemCall(firstOnlyRings: Bool) async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true))
    await controller.handle(.sessionUsable(true))
    if firstOnlyRings {
      await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    } else {
      await controller.handle(.start(peer: peer, media: [.audio]))
    }
    let second = CallPeer(
      conversationID: "c2", ourDid: "did:peer:2.ours2", peerDid: "did:peer:2.second",
      displayName: "Bo")
    let secondOffer = CallSignal(
      callId: "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6f", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))
    await controller.handle(.offerReceived(peer: second, signal: secondOffer, ageMs: 100))
    await controller.setMuted(true)
    #expect(await controller.state.isMuted)

    await controller.handle(.endAndAnswerWaiting(callID: secondOffer.callId))

    let state = await controller.state
    #expect(state.peer == second)
    #expect(!state.isMuted)
    let surface = await recorder.surface
    let first = await firstOnlyRings ? recorder.incoming.first : recorder.outgoing.first
    let next = await recorder.outgoing.last
    #expect(first != next)
    if let first, let next {
      #expect(
        surface == [firstOnlyRings ? .rang(first) : .started(first), .over(first), .started(next)])
    }
    #expect(await eventually { await recorder.microphone.last == false })
  }

  @Test("a mute from the system's call screen shows on the app's", .timeLimit(.minutes(1)))
  func systemMuteIsPublished() async {
    let recorder = Recorder()
    let system = FakeSystem(recorder: recorder)
    let controller = makeController(recorder, system: system)
    await controller.bind()
    await controller.handle(.start(peer: peer, media: [.audio]))
    let states = await controller.observeState()
    #expect(await !controller.state.isMuted)

    if let uuid = await recorder.outgoing.first { system.callKit.yield(.mute(uuid, true)) }

    // The call goes on meanwhile, so other states may come before the muted one
    #expect(await states.first { $0.isMuted } != nil)
  }

  @Test(
    "a call the app's death interrupted is filed, and its peer hears of it only if we placed it or it had connected",
    arguments: [
      (.outgoing, nil, true), (.incoming, 1_000, true), (.incoming, nil, false),
    ] as [(CallDirection, Int64?, Bool)])
  func interruptedCall(direction: CallDirection, connectedAt: Int64?, tells: Bool) async {
    let recorder = Recorder()
    let controller = makeController(
      recorder,
      interrupted: [
        CallLogEntry(
          callID: callID, conversationID: "c1", direction: direction, media: [.audio],
          outcome: .inProgress, createdAt: 0, connectedAt: connectedAt, endedAt: nil)
      ])
    await controller.endInterruptedCalls()
    #expect(await recorder.relayed.map(\.payload) == (tells ? [.end(.failed)] : []))
    #expect(await recorder.filed.map(\.outcome) == [connectedAt == nil ? .failed : .answered])
  }

  @Test(
    "a VoIP push does not ring while a call rings, muted ones included", arguments: [[], ["c1"]])
  func voipPushWhileRinging(muted: Set<String>) async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), muted: muted)
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    #expect(await !controller.ringWake(uuid: UUID(), pushAgeMs: nil, id: nil))
  }

  @Test(
    "a VoIP push ring is on the system whether or not the app is active", arguments: [true, false])
  func voipRing(active: Bool) async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(active))

    #expect(await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: "a0a1a2a3a4a5a6a7"))

    #expect(await controller.state.phase == .pendingUnlock)
    #expect(await recorder.incoming.isEmpty)
  }

  @Test(
    "a ring that opens the app shows as what it is once its call is read, answered or not",
    arguments: [true, false], [true, false])
  func readAfterTheUnlock(answers: Bool, video: Bool) async {
    let recorder = Recorder()
    let controller = makeController(recorder, answerNeedsApp: true)
    let offer = CallSignal(
      callId: callID, seq: 1,
      payload: .offer(rev: 1, media: video ? [.audio, .video] : [.audio], sdp: "v=0 offer"))
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID, opensApp: true)
    if answers {
      await controller.handle(.accept(media: [.audio]))
      #expect(await eventually { await controller.state.phase == .fetching })
    }
    await controller.handle(.sessionUsable(true))
    #expect(await recorder.read.isEmpty)

    await controller.handle(
      .offerReceived(peer: peer, signal: offer, ageMs: 3_000, ringID: ringID))
    #expect(await controller.state.phase == (answers ? .accepting : .ringing))
    await controller.handle(.socketAuthenticated)

    #expect(await recorder.read == [video])
  }

  @Test("a call that rings while the app is locked is reported as one that opens it")
  func ringWhileLocked() async {
    let recorder = Recorder()
    let controller = makeController(recorder, answerNeedsApp: true)

    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    #expect(await recorder.opening.count == 1)
    #expect(await recorder.incoming.isEmpty)
    await controller.handle(.accept(media: [.audio]))
    #expect(await eventually { await recorder.read == [false] })
  }

  @Test(
    "an answered ring waits 60 s for the PIN when the app is in front, and 40 s when it is not",
    arguments: [true, false])
  func waitForThePin(inFront: Bool) async {
    let recorder = Recorder()
    let clock = ScriptedCallClock()
    let controller = makeController(
      recorder, foreground: Foreground(inFront), clock: clock, takesPin: false)
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: nil, id: nil)
    // Each timer starts on a task of its own
    #expect(await eventually { clock.deadlines == [40_000] })
    clock.advance(ms: 10_000)
    await controller.handle(.accept(media: [.audio]))
    #expect(await eventually { clock.deadlines == (inFront ? [40_000, 60_000] : [40_000]) })

    clock.advance(ms: 30_000)
    if inFront {
      #expect(await controller.state.phase == .unlocking)
      clock.advance(ms: 20_000)
    }

    #expect(await eventually { await controller.state.phase == .ended })
    #expect(await recorder.ended.map(\.1) == [.unanswered])
    #expect(await eventually { await recorder.missed == 1 })
  }

  @Test(
    "an end on the system sends the caller nothing, and leaves a ring declined or missed",
    arguments: [CallSystemEndSource.unattributed, .system])
  func systemEndOfNamedRing(source: CallSystemEndSource) async {
    let recorder = Recorder()
    let system = FakeSystem(recorder: recorder)
    let controller = makeController(recorder, system: system)
    await controller.bind()
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 0))
    #expect(await eventually { await recorder.incoming.count == 1 })
    let uuid = await recorder.incoming[0]

    system.callKit.yield(.end(uuid, source))

    #expect(await eventually { await controller.state.phase == .ended })
    #expect(await eventually { await !recorder.filed.isEmpty })
    #expect(await controller.state.outcome == (source == .system ? .missed : .declined))
    #expect(await recorder.relayed.isEmpty)
  }

  @Test(
    "a call the system will not start ends as unavailable, and a late word of it does nothing")
  func refusedStart() async throws {
    let recorder = Recorder()
    let system = FakeSystem(recorder: recorder)
    let controller = makeController(recorder, system: system)
    await controller.bind()
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })
    let refused = await recorder.outgoing[0]

    system.callKit.yield(.startRefused(refused))

    #expect(await eventually { await controller.state.phase == .ended })
    #expect(await controller.state.failure == .unavailable)
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .end } })
    // The system never had it
    #expect(await recorder.ended.isEmpty)
    #expect(await recorder.endRequests.isEmpty)

    await controller.handle(.start(peer: peer, media: [.audio]))
    try #require(await eventually { await recorder.outgoing.count == 2 })
    let next = await recorder.outgoing[1]
    system.callKit.yield(.startRefused(refused))
    // Taken in order: once the mute of the new call is through, the late word was too
    system.callKit.yield(.mute(next, true))

    #expect(await eventually { await controller.state.isMuted })
    #expect(await controller.state.isNonTerminal)
  }

  @Test("the system dropping every call leaves a locked ring missed")
  func providerReset() async {
    let recorder = Recorder()
    let system = FakeSystem(recorder: recorder)
    let controller = makeController(recorder, system: system, isLocked: { true })
    await controller.bind()
    await controller.handle(.sessionUsable(false))
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: nil, id: "a0a1a2a3a4a5a6a7")

    system.callKit.yield(.reset)

    #expect(await eventually { await controller.state.outcome == .missed })
    #expect(await recorder.relayed.isEmpty)
  }

  @Test("a push that lands while a decline waits for the system rings, and is ended by its own")
  func pushDuringADecline() async {
    let recorder = Recorder()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let controller = makeController(recorder, system: FakeSystem(recorder: recorder, endGate: gate))
    let (first, second) = (UUID(), UUID())
    _ = await controller.ringWake(uuid: first, pushAgeMs: nil, id: "a0a1a2a3a4a5a6a7")
    let decline = Task { await controller.handle(.decline) }
    #expect(await eventually { await recorder.endRequests == [first] })

    let push = Task {
      await controller.ringWake(uuid: second, pushAgeMs: nil, id: "b0b1b2b3b4b5b6b7")
    }
    #expect(await eventually { await controller.waiting.count == 1 })
    open.yield()
    await decline.value

    #expect(await push.value)
    #expect(await controller.state.phase == .pendingUnlock)
    open.yield()
    await controller.handle(.decline)
    #expect(await recorder.endRequests == [first, second])
  }

  @Test(
    "an Answer or an end of the call before leaves the ring that took its place alone",
    arguments: [true, false])
  func systemEventOfTheCallBefore(answers: Bool) async {
    let recorder = Recorder()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let system = FakeSystem(recorder: recorder, endGate: gate)
    let controller = makeController(recorder, system: system, takesPin: false)
    let passedOn = OSAllocatedUnfairLock(initialState: [CallSystemEvent]())
    await controller.setOtherSystemEvents { event in passedOn.withLock { $0.append(event) } }
    await controller.bind()
    let (first, second) = (UUID(), UUID())
    _ = await controller.ringWake(uuid: first, pushAgeMs: nil, id: "a0a1a2a3a4a5a6a7")
    let decline = Task { await controller.handle(.decline) }
    #expect(await eventually { await recorder.endRequests == [first] })
    let push = Task {
      await controller.ringWake(uuid: second, pushAgeMs: nil, id: "b0b1b2b3b4b5b6b7")
    }
    #expect(await eventually { await controller.waiting.count == 1 })

    system.callKit.yield(answers ? .answer(first) : .end(first, .unattributed))
    #expect(await eventually { await controller.waiting.count == 2 })
    open.finish()
    await decline.value
    _ = await push.value

    #expect(await eventually { passedOn.withLock { $0.count } == 1 })
    #expect(await controller.state.phase == .pendingUnlock)
  }

  @Test("a group ring takes over the ring of its own id alone")
  func takesOnlyItsOwnRing() async {
    let recorder = Recorder()
    let controller = makeController(recorder)
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID)

    #expect(await controller.takeGenericRing(ringID: otherRingID) == nil)

    #expect(await controller.state.phase == .pendingUnlock)
    #expect(await controller.takeGenericRing(ringID: ringID) != nil)
  }

  @Test(
    "the ring a newer push shares is the newer call's, unless the person answered before it came",
    arguments: [false, true])
  func sharedRing(answeredFirst: Bool) async {
    let controller = makeController(Recorder())
    let uuid = UUID()
    _ = await controller.ringWake(uuid: uuid, pushAgeMs: 1_000, id: ringID)
    if answeredFirst { await controller.handle(.answerTapped) }
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: nil, id: otherRingID)

    let older = await controller.takeGenericRing(ringID: ringID)

    #expect((older?.uuid == uuid) == answeredFirst)
    if !answeredFirst {
      #expect(await controller.takeGenericRing(ringID: otherRingID)?.uuid == uuid)
    }
  }

  @Test("for a call that rang here only an answered ring is taken", arguments: [true, false])
  func onlyAnsweredRing(answered: Bool) async {
    let controller = makeController(Recorder())
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID)
    if answered { await controller.handle(.answerTapped) }

    let ring = await controller.takeGenericRing(ringID: ringID, onlyAnswered: true)

    #expect((ring != nil) == answered)
    let phase = await controller.state.phase
    #expect((phase == .ended) != answered)
  }

  @Test("an Answer that a lock took back is not handed to a group ring as given")
  func answerTakenBackByALock() async {
    let controller = makeController(Recorder())
    await controller.handle(.sessionUsable(true))
    let uuid = UUID()
    _ = await controller.ringWake(uuid: uuid, pushAgeMs: 1_000, id: ringID)
    await controller.handle(.answerTapped)
    await controller.handle(.sessionUsable(false))

    // It rings again, under a system call that was not answered
    let ring = await controller.takeGenericRing(ringID: ringID)
    #expect(ring?.answered == false)
    #expect(ring?.uuid != uuid)
  }

  @Test("an answer does not pass to a newer caller's push when the answered one gives up")
  func answerOfACancelledRing() async {
    let controller = makeController(Recorder())
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID)
    await controller.handle(.answerTapped)
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: nil, id: otherRingID)
    await controller.handle(.ringCancelled(id: ringID))

    let other = await controller.takeGenericRing(ringID: otherRingID)
    #expect(other?.answered == false)
  }

  @Test("a call placed again after the answered one was given up rings as the push's own call")
  func calledAgainWhileFetching() async {
    let recorder = Recorder()
    let controller = makeController(recorder)
    await controller.handle(.sessionUsable(true))
    let (first, second) = (UUID(), UUID())
    _ = await controller.ringWake(uuid: first, pushAgeMs: 1_000, id: ringID)
    await controller.handle(.answerTapped)
    await controller.handle(.ringCancelled(id: ringID))

    #expect(await controller.ringWake(uuid: second, pushAgeMs: nil, id: otherRingID))

    #expect(await controller.state.phase == .pendingUnlock)
    #expect(await recorder.ended.map(\.0) == [first])
    #expect(await recorder.incoming.isEmpty)
    #expect(await controller.takeGenericRing(ringID: otherRingID)?.uuid == second)
  }

  @Test("the IP address accepted for an answered ring says nothing of another ring's call")
  func warningOfAnotherRing() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID)
    await controller.handle(.answerTapped)
    await controller.confirmMailboxWarning(callID: nil)

    await controller.handle(
      .offerReceived(peer: peer, signal: ringingOffer, ageMs: 100, ringID: otherRingID))
    #expect(await controller.state.phase == .ringing)
    await controller.handle(.accept(media: [.audio]))

    #expect(await heldMedia(controller) == [.audio])
    #expect(await recorder.grantsAsked.isEmpty)
  }

  @Test("a locked app places no call, whether or not the lock's event has come")
  func noStartUnderALock() async {
    let controller = makeController(Recorder(), isLocked: { true })
    await controller.handle(.sessionUsable(true))

    await controller.handle(.start(peer: peer, media: [.audio]))

    #expect(await controller.state.phase == .idle)
  }

  @Test("an Answer under a lock that has not been told yet asks for the PIN")
  func answerUnderALock() async {
    let locked = OSAllocatedUnfairLock(initialState: false)
    let controller = makeController(Recorder(), isLocked: { locked.withLock { $0 } })
    await controller.handle(.sessionUsable(true))
    await controller.handle(
      .offerReceived(peer: peer, signal: ringingOffer, ageMs: 100, ringID: ringID))
    locked.withLock { $0 = true }

    await controller.handle(.accept(media: [.audio]))

    #expect(await controller.state.phase == .unlocking)
  }

  @Test("a locked app does not end the call for the one that waits, and asks for the PIN")
  func noEndAndAnswerUnderALock() async {
    let locked = OSAllocatedUnfairLock(initialState: false)
    let controller = makeController(Recorder(), isLocked: { locked.withLock { $0 } })
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]))
    let first = await controller.state.callID
    let other = CallPeer(
      conversationID: "c2", ourDid: "did:peer:2.ours2", peerDid: "did:peer:2.second",
      displayName: "Bo")
    let theirs = CallSignal(
      callId: "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6f", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))
    await controller.handle(.offerReceived(peer: other, signal: theirs, ageMs: 100))
    locked.withLock { $0 = true }

    await controller.handle(.endAndAnswerWaiting(callID: theirs.callId))

    #expect(await controller.state.callID == first)
    #expect(await controller.state.waiting?.callID == theirs.callId)
    #expect(await !controller.state.isNamed)
  }

  @Test("the push of a call that was declined over the socket is not the controller's to end")
  func pushOfAReadRing() async {
    let recorder = Recorder()
    let controller = makeController(recorder)
    await controller.handle(.sessionUsable(true))
    await controller.handle(
      .offerReceived(peer: peer, signal: ringingOffer, ageMs: 100, ringID: ringID))
    await controller.handle(.decline)

    #expect(await !controller.ringWake(uuid: UUID(), pushAgeMs: nil, id: ringID))

    #expect(await controller.state.phase == .ended)
    #expect(await recorder.endRequests == recorder.incoming)
    #expect(await recorder.ended.isEmpty)
  }

  @Test("an Answer in the app goes to the system once and does not go round")
  func answerDoesNotEcho() async {
    let recorder = Recorder()
    let system = FakeSystem(recorder: recorder)
    let controller = makeController(recorder, system: system)
    let performed = OSAllocatedUnfairLock(initialState: false)
    await controller.setOtherSystemEvents { _ in performed.withLock { $0 = true } }
    await controller.bind()
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await controller.handle(.accept(media: [.audio]))
    #expect(await recorder.answerRequests == 1)

    // Passed on after the Answer that came back was taken
    system.callKit.yield(.answer(UUID()))
    #expect(await eventually { performed.withLock { $0 } })
    #expect(await recorder.answerRequests == 1)
  }

  @Test("answering a muted call that only rang in the app registers it as started here")
  func answerMutedInApp() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), muted: ["c1"])
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await controller.handle(.accept(media: [.audio]))

    #expect(await recorder.incoming.isEmpty)
    #expect(await recorder.outgoing.count == 1)
  }

  @Test("a call on a mailbox DID neither starts nor asks for TURN before its warning is accepted")
  func mailboxStartNeedsTheWarning() async {
    let recorder = Recorder()
    let controller = makeController(recorder, mailboxes: [peer.ourDid])

    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await controller.state.phase == .idle)
    #expect(await recorder.grantsAsked.isEmpty)

    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)
    #expect(await eventually { await recorder.grantsAsked == [peer.ourDid] })
  }

  @Test(
    "a call whose media leaves Tor on a main DID starts only after the warning and holds no link")
  func torLevelStartNeedsTheWarning() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let controller = makeController(recorder, holds: holds, leavesTor: true)
    await controller.handle(.sessionUsable(true))

    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await controller.state.phase == .idle)
    #expect(await recorder.grantsAsked.isEmpty)

    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)
    #expect(await eventually { await recorder.grantsAsked == [peer.ourDid] })
    #expect(holds.all.isEmpty)
  }

  @Test(
    "answering a call whose media leaves Tor on a main DID is held until the warning is accepted")
  func torLevelAnswerNeedsTheWarning() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let controller = makeController(
      recorder, foreground: Foreground(true), holds: holds, leavesTor: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    #expect(await controller.needsMailboxWarning(controller.state.callID))

    await controller.handle(.accept(media: [.audio]))
    #expect(await recorder.grantsAsked.isEmpty)

    await controller.confirmMailboxWarning(callID: ringingOffer.callId)
    await controller.handle(.accept(media: [.audio]))
    #expect(await eventually { await !recorder.grantsAsked.isEmpty })
    #expect(holds.all.isEmpty)
  }

  @Test("a call on a mailbox DID holds its link from the start until end and release are out")
  func mailboxCallHoldsItsLink() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let controller = makeController(recorder, mailboxes: [peer.ourDid], holds: holds)
    await controller.handle(.sessionUsable(true))

    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })
    #expect(holds.all == ["hold:\(peer.ourDid)"])

    await controller.handle(.hangUp)
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .end } })
    #expect(await eventually { await recorder.released.first == ["u"] })
    #expect(await eventually { holds.all == ["hold:\(peer.ourDid)", "release:\(peer.ourDid)"] })
  }

  @Test(
    "a declined mailbox ring holds its link exactly as long as one nobody picks up",
    arguments: [true, false])
  func declinedRingKeepsItsLink(declines: Bool) async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let clock = ScriptedCallClock()
    let controller = makeController(recorder, mailboxes: [peer.ourDid], clock: clock, holds: holds)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 0))
    if declines { await controller.handle(.decline) }
    // Each timer starts on a task of its own: the ring's, and after a Decline the kept offer's
    let rung = CallConstants.answerableAgeMs
    #expect(await eventually { clock.deadlines.filter { $0 == rung }.count == (declines ? 2 : 1) })

    clock.advance(ms: rung - 1)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(holds.all == ["hold:\(peer.ourDid)"])

    clock.advance(ms: 1)
    #expect(await eventually { holds.all == ["hold:\(peer.ourDid)", "release:\(peer.ourDid)"] })
    #expect(await recorder.relayed.isEmpty)
  }

  @Test(
    "a lock and a sign-out give a declined ring's link back at once", arguments: [true, false])
  func declinedRingLinkGivenBack(signsOut: Bool) async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let controller = makeController(recorder, mailboxes: [peer.ourDid], holds: holds)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 0))
    await controller.handle(.decline)
    // Past the writes of the decline, after which nothing else would look at the links again
    #expect(await eventually { await !recorder.filed.isEmpty })
    try? await Task.sleep(for: .milliseconds(50))
    #expect(holds.all == ["hold:\(peer.ourDid)"])

    if signsOut {
      await controller.forgetRings()
    } else {
      await controller.handle(.sessionUsable(false))
    }

    #expect(await eventually { holds.all == ["hold:\(peer.ourDid)", "release:\(peer.ourDid)"] })
  }

  @Test("two callers declined in turn each keep their link")
  func declinedRingsKeepTheirLinks() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let controller = makeController(
      recorder, mailboxes: [peer.ourDid, otherChat.ourDid], holds: holds)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 0))
    await controller.handle(.decline)
    let second = CallSignal(
      callId: "00000000-0000-4000-8000-000000000002", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))
    await controller.handle(.offerReceived(peer: otherChat, signal: second, ageMs: 0))
    await controller.handle(.decline)

    try? await Task.sleep(for: .milliseconds(50))
    #expect(holds.all == ["hold:\(peer.ourDid)", "hold:\(otherChat.ourDid)"])
  }

  @Test("a ring declined under a lock holds no link")
  func declinedUnderALockHoldsNoLink() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let controller = makeController(recorder, mailboxes: [peer.ourDid], holds: holds)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 0))
    await controller.handle(.sessionUsable(false))

    await controller.handle(.decline)

    #expect(await eventually { holds.all == ["hold:\(peer.ourDid)", "release:\(peer.ourDid)"] })
  }

  @Test("a call back that takes their offer asks about the IP address once")
  func callBackAsksOnce() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    let theirs = CallSignal(
      callId: "00000000-0000-4000-8000-000000000000", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))
    await controller.handle(.offerReceived(peer: peer, signal: theirs, ageMs: 0))
    await controller.handle(.decline)

    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)

    #expect(await controller.state.callID == theirs.callId)
    #expect(await eventually { await recorder.grantsAsked == [peer.ourDid] })
    #expect(await controller.state.question == nil)
  }

  @Test("a call on a main-socket DID holds no mailbox link")
  func mainSocketCallHoldsNothing() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let controller = makeController(recorder, holds: holds)

    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })

    #expect(holds.all.isEmpty)
  }

  @Test("a ring wake after a finished mailbox call holds no link")
  func ringWakeHoldsNothing() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let controller = makeController(recorder, mailboxes: [peer.ourDid], holds: holds)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })
    await controller.handle(.hangUp)
    #expect(await eventually { holds.all.count == 2 })

    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: "a0a1a2a3a4a5a6a7")

    #expect(await controller.state.phase == .pendingUnlock)
    #expect(holds.all == ["hold:\(peer.ourDid)", "release:\(peer.ourDid)"])
  }

  @Test(
    "a waiting mailbox call is held at once and, once answered, keeps its link while the old one is released"
  )
  func promotedWaitingCallMovesTheHold() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let other = CallPeer(
      conversationID: "c2", ourDid: "did:peer:2.mailbox", peerDid: "did:peer:2.theirs2",
      displayName: "Boris")
    let controller = makeController(
      recorder, mailboxes: [peer.ourDid, other.ourDid], holds: holds)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })
    await controller.handle(
      .offerReceived(
        peer: other,
        signal: CallSignal(
          callId: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1,
          payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer")), ageMs: 100))
    #expect(holds.all == ["hold:\(peer.ourDid)", "hold:\(other.ourDid)"])

    await controller.confirmMailboxWarning(callID: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e")
    await controller.handle(.endAndAnswerWaiting(callID: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"))

    #expect(await controller.state.peer == other)
    #expect(await eventually { holds.all.contains("release:\(peer.ourDid)") })
    #expect(!holds.all.contains("release:\(other.ourDid)"))
  }

  @Test("answering a mailbox call needs the warning, and no TURN is asked before it")
  func mailboxAnswerNeedsTheWarning() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [peer.ourDid])
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    #expect(await controller.needsMailboxWarning(controller.state.callID))

    await controller.handle(.accept(media: [.audio]))
    #expect(await recorder.grantsAsked.isEmpty)

    await controller.confirmMailboxWarning(callID: ringingOffer.callId)
    #expect(await !controller.needsMailboxWarning(controller.state.callID))
    await controller.handle(.accept(media: [.audio]))
    #expect(await eventually { await !recorder.grantsAsked.isEmpty })
  }

  @Test("the release of a call goes on the DID the call asked on, not on a later offer's")
  func releaseKeepsItsOwnDid() async {
    let recorder = Recorder()
    let other = CallPeer(
      conversationID: "c2", ourDid: "did:peer:2.other", peerDid: "did:peer:2.theirs2",
      displayName: "Boris")
    let controller = makeController(recorder)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })

    // A second offer arrives during the call
    await controller.handle(
      .offerReceived(
        peer: other,
        signal: CallSignal(
          callId: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1,
          payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer")), ageMs: 100))
    await controller.handle(.hangUp)

    #expect(await eventually { await !recorder.releasedFrom.isEmpty })
    #expect(await recorder.releasedFrom.allSatisfy { $0 == peer.ourDid })
  }

  @Test(
    "a linked device answers the call of a chat on its own mailbox: warned first, and everything goes from its own DID on that link"
  )
  func linkedDeviceAnswersOnItsMailbox() async {
    let recorder = Recorder()
    let holds = LinkHolds()
    let mailbox = MailboxWire()
    let main = FakeConnectionWriter()
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [ownDevice], holds: holds,
      signaling: linkedSignaling(mailbox: mailbox, main: main))
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: linkedPeer, signal: ringingOffer, ageMs: 100))
    #expect(await controller.needsMailboxWarning(controller.state.callID))

    await controller.handle(.accept(media: [.audio]))
    #expect(mailbox.types.isEmpty)
    await controller.confirmMailboxWarning(callID: ringingOffer.callId)
    await controller.handle(.accept(media: [.audio]))
    #expect(
      await eventually {
        mailbox.types == [CallRelay.typeIceServersRequest, CallRelay.typeRelay]
      })
    await controller.handle(.hangUp)

    #expect(await eventually { mailbox.types.contains(CallRelay.typeIceServersRelease) })
    #expect(await eventually { mailbox.types.filter { $0 == CallRelay.typeRelay }.count == 2 })
    #expect(mailbox.dids == [ownDevice])
    #expect(main.writes.isEmpty)
    #expect(await eventually { holds.all == ["hold:\(ownDevice)", "release:\(ownDevice)"] })
  }

  @Test("a system answer of a mailbox call is held: no TURN, no answer, a notice on a locked phone")
  func systemAnswerIsHeld() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(false), mailboxes: [peer.ourDid])
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await controller.handle(.accept(media: [.audio]))

    // Nothing to read or confirm while the session is closed
    #expect(await controller.state.question == nil)
    #expect(await recorder.grantsAsked.isEmpty)
    #expect(await controller.state.phase == .ringing)
    #expect(await eventually { await recorder.confirmNotices == [true] })
    await controller.handle(.sessionUsable(true))
    #expect(await heldMedia(controller) == [.audio])
  }

  @Test("the system's own Answer on a mailbox ring is held for the warning like the button's")
  func systemAnswerTappedIsHeld() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(false), mailboxes: [peer.ourDid])
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await controller.handle(.answerTapped)

    // Nothing to read or confirm while the session is closed
    #expect(await controller.state.question == nil)
    #expect(await recorder.grantsAsked.isEmpty)
    #expect(await eventually { await recorder.confirmNotices == [true] })
    await controller.handle(.sessionUsable(true))
    #expect(await heldMedia(controller) == [.audio])
  }

  @Test("Call anyway on a held answer asks for TURN and answers")
  func confirmingTheHeldAnswer() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [peer.ourDid])
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.handle(.accept(media: [.audio]))

    await controller.confirmMailboxWarning(callID: ringingOffer.callId)
    await controller.handle(.accept(media: [.audio]))

    #expect(await heldMedia(controller) == nil)
    #expect(await eventually { await !recorder.grantsAsked.isEmpty })
  }

  @Test("a held answer confirmed late waits out a slow link's bring-up instead of failing no grant")
  func confirmedHeldAnswerOutlastsTheBringUp() async {
    let recorder = Recorder()
    let clock = ScriptedCallClock()
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [peer.ourDid], clock: clock,
      grantGate: gate)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.handle(.accept(media: [.audio]))
    #expect(await heldMedia(controller) != nil)
    clock.advance(ms: 20_000)

    await controller.confirmMailboxWarning(callID: ringingOffer.callId)
    await controller.handle(.accept(media: [.audio]))
    #expect(await eventually { await !recorder.grantsAsked.isEmpty })
    clock.advance(ms: 40_000)
    release.yield()

    #expect(await eventually { await recorder.relayed.contains { $0.kind == .answer } })
    #expect(await controller.state.failure == nil)
    #expect(await controller.state.phase != .ended)
  }

  @Test("a decline from another device holds once the person takes their Answer back")
  func answerTakenBackAfterAWord() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [peer.ourDid])
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    #expect(await controller.askBeforeAnswer(callID: ringingOffer.callId, media: [.audio]))
    await controller.handle(
      .declinedElsewhere(callID: ringingOffer.callId, conversationID: peer.conversationID))
    #expect(await controller.state.phase == .ringing)

    await controller.cancelQuestion()

    #expect(await controller.state.outcome == .declined)
  }

  @Test("Cancel on a held answer declines the call and asks for nothing")
  func cancellingTheHeldAnswer() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [peer.ourDid])
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.handle(.accept(media: [.audio]))

    await controller.cancelQuestion()

    #expect(await heldMedia(controller) == nil)
    #expect(await controller.state.outcome == .declined)
    #expect(await recorder.grantsAsked.isEmpty)
  }

  /// The machine already times a grant request that is parked for the warning.
  @Test("an answer held for the IP warning is given up before the wait for its grant is")
  func heldAnswerEndsBeforeTheGrantWait() {
    #expect(CallController.heldAnswerMs < CallConstants.grantWaitMs)
  }

  @Test("a held answer nobody confirms is declined after the wait")
  func heldAnswerTimesOut() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [peer.ourDid], hasty: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await controller.handle(.accept(media: [.audio]))

    #expect(await eventually { await controller.state.outcome == .declined })
    #expect(await recorder.grantsAsked.isEmpty)
  }

  @Test("a held answer shows the system call as connecting, and a cancel ends it as declined")
  func heldAnswerKeepsTheSystemCall() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(false), mailboxes: [peer.ourDid])
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    let reported = await recorder.incoming
    #expect(reported.count == 1)

    await controller.handle(.accept(media: [.audio]))
    #expect(await recorder.connecting == reported)
    #expect(await recorder.relayed.isEmpty)

    await controller.cancelQuestion()
    #expect(await eventually { await recorder.endRequests == reported })
    #expect(await controller.state.outcome == .declined)
    // The system ended the call itself, so nothing is reported to it a second time
    #expect(await recorder.ended.isEmpty)
  }

  @Test("ending the running call and answering a waiting mailbox call needs that chat's warning")
  func waitingMailboxCallNeedsTheWarning() async {
    let recorder = Recorder()
    let other = CallPeer(
      conversationID: "c2", ourDid: "did:peer:2.mailbox", peerDid: "did:peer:2.theirs2",
      displayName: "Boris")
    let controller = makeController(recorder, mailboxes: [other.ourDid])
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]))
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })
    await controller.handle(
      .offerReceived(
        peer: other,
        signal: CallSignal(
          callId: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1,
          payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer")), ageMs: 100))
    #expect(await controller.needsMailboxWarning(controller.state.waiting?.callID))

    await controller.handle(.endAndAnswerWaiting(callID: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"))

    #expect(await controller.state.waiting?.peer == other)
    #expect(await controller.state.peer == peer)

    await controller.confirmMailboxWarning(callID: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e")
    #expect(await !controller.needsMailboxWarning(controller.state.waiting?.callID))
    await controller.handle(.endAndAnswerWaiting(callID: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"))
    #expect(await eventually { await recorder.grantsAsked.contains(other.ourDid) })
  }

  struct SecondCaller: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var placed = true
    var warned = true
    var locks = false
    var mailboxes: Set<String> = []
    let asked: Bool
  }

  @Test(
    "a second caller is asked about the address only where the call that is on does not cover them",
    arguments: [
      SecondCaller(testDescription: "beside a call placed with the warning", asked: false),
      SecondCaller(testDescription: "beside a call answered with it", placed: false, asked: false),
      SecondCaller(testDescription: "after a lock and the PIN", locks: true, asked: false),
      SecondCaller(
        testDescription: "beside a call that needed no warning", warned: false, asked: true),
      SecondCaller(
        testDescription: "beside a call of a mailbox chat", mailboxes: [peer.ourDid], asked: true),
      SecondCaller(
        testDescription: "from a mailbox chat", mailboxes: [otherChat.ourDid], asked: true),
    ])
  func secondCallerAndTheAddress(_ row: SecondCaller) async {
    let recorder = Recorder()
    // A call that needs no warning is one placed before the device took to Tor
    let tor = OSAllocatedUnfairLock(initialState: row.warned)
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: row.mailboxes,
      usesTor: { tor.withLock { $0 } })
    await controller.handle(.sessionUsable(true))
    if row.placed {
      await controller.handle(.start(peer: peer, media: [.audio]), warned: row.warned)
    } else {
      await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
      await controller.confirmMailboxWarning(callID: callID)
      await controller.handle(.accept(media: [.audio]))
    }
    #expect(await eventually { await recorder.grantsAsked.count == 1 })
    tor.withLock { $0 = true }
    await controller.handle(.offerReceived(peer: otherChat, signal: offer(secondID), ageMs: 100))
    if row.locks {
      await controller.handle(.sessionUsable(false))
      await controller.handle(.sessionUsable(true))
    }

    #expect(await controller.askBeforeAnswer(callID: secondID, media: [.audio]) == row.asked)
    await controller.handle(.endAndAnswerWaiting(callID: secondID))

    if row.asked {
      #expect(await controller.state.waiting?.peer == otherChat)
      #expect(await controller.state.question == .waitingIpWarning(callID: secondID))
    } else {
      #expect(await controller.state.peer == otherChat)
      #expect(await eventually { await recorder.grantsAsked.count == 2 })
      #expect(await controller.state.question == nil)
    }
  }

  @Test("a second caller answered without being asked is no word for a third")
  func thirdCallerIsAsked() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)
    #expect(await eventually { await recorder.grantsAsked.count == 1 })
    await controller.handle(.offerReceived(peer: otherChat, signal: offer(secondID), ageMs: 100))
    await controller.handle(.endAndAnswerWaiting(callID: secondID))
    #expect(await eventually { await recorder.grantsAsked.count == 2 })

    await controller.handle(.offerReceived(peer: thirdChat, signal: offer(thirdID), ageMs: 100))

    #expect(await controller.askBeforeAnswer(callID: thirdID, media: [.audio]))
    await controller.handle(.endAndAnswerWaiting(callID: thirdID))
    #expect(await controller.state.peer == otherChat)
    #expect(await controller.state.waiting?.peer == thirdChat)
  }

  @Test("a call that ends by its timer takes the accepted warning with it")
  func timerEndForgetsTheWarning() async {
    let recorder = Recorder()
    let clock = ManualCallClock()
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [peer.ourDid], clock: clock)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.confirmMailboxWarning(callID: ringingOffer.callId)
    #expect(await !controller.needsMailboxWarning(controller.state.callID))
    #expect(await eventually { clock.sleeping > 0 })

    clock.fire()
    #expect(await eventually { await controller.state.phase == .ended })
    // The next call is sent after the first one ended, not queued behind it
    clock.pass(ms: 5_000)

    let next = CallSignal(
      callId: "8b2d3b8f-4caf-4d62-8b1f-2e3a4c5d6e7f", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))
    await controller.handle(.offerReceived(peer: peer, signal: next, ageMs: 100))
    #expect(await controller.state.phase == .ringing)
    #expect(await controller.needsMailboxWarning(controller.state.callID))
  }

  @Test(
    "a push ring answered before its offer arrives asks for no TURN until the warning is accepted")
  func ringWakeAnswerWaitsForTheWarning() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: "a0a1a2a3a4a5a6a7")
    await controller.handle(.accept(media: [.audio]))
    #expect(await controller.state.phase == .fetching)

    await controller.handle(Self.offered)

    #expect(await eventually { await heldMedia(controller) != nil })
    #expect(await recorder.grantsAsked.isEmpty)

    await controller.confirmMailboxWarning(callID: ringingOffer.callId)
    #expect(await eventually { await recorder.grantsAsked == [peer.ourDid] })
    #expect(await heldMedia(controller) == nil)
  }

  @Test("a push ring answered through the PIN asks for no TURN until the warning is accepted")
  func ringWakePinAnswerWaitsForTheWarning() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), mailboxes: [peer.ourDid])
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: "a0a1a2a3a4a5a6a7")
    await controller.handle(.answerTapped)
    #expect(await controller.state.phase == .unlocking)
    await controller.handle(.pinSucceeded)
    await controller.handle(Self.offered)

    #expect(await eventually { await heldMedia(controller) != nil })
    #expect(await recorder.grantsAsked.isEmpty)
  }

  /// What happens to an answered push ring at a Tor level from its question on.
  struct AskedRing: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var leavesTor = true
    let steps: @Sendable (CallController) async -> Void
    let phase: CallPhase
    var asksNow = false
    /// Whether the call that is there by then still needs the person's word.
    var needsWarning = false
  }

  private static let offered = CallEvent.offerReceived(
    peer: peer, signal: ringingOffer, ageMs: 100, ringID: ringID)

  @Test(
    "an answered push ring asks before its call is read, once, and what is said goes to that call",
    arguments: [
      AskedRing(
        testDescription: "accepted before the offer",
        steps: {
          await $0.confirmMailboxWarning(callID: nil)
          await $0.handle(offered)
        }, phase: .connecting),
      AskedRing(
        testDescription: "accepted after it",
        steps: {
          await $0.handle(offered)
          #expect(await heldMedia($0) == [.audio])
          await $0.confirmMailboxWarning(callID: nil)
        }, phase: .connecting),
      AskedRing(
        testDescription: "a headset does not answer for the person",
        steps: {
          await $0.handle(.accept(media: [.audio]))
          await $0.handle(offered)
          await $0.handle(.accept(media: [.audio]))
        }, phase: .accepting, asksNow: true, needsWarning: true),
      AskedRing(
        testDescription: "turned down",
        steps: {
          await $0.cancelQuestion()
          await $0.handle(offered)
          #expect(await $0.ringOutcome(ringID: ringID)?.outcome == .declined)
        }, phase: .ended),
      AskedRing(
        testDescription: "the ring is over before it is answered",
        steps: {
          await $0.handle(.timerFired(.fetching))
          await $0.confirmMailboxWarning(callID: nil)
        }, phase: .ended),
      AskedRing(
        testDescription: "accepted, and the app locks before the offer",
        steps: {
          await $0.confirmMailboxWarning(callID: nil)
          await $0.handle(.sessionUsable(false))
          await $0.handle(.sessionUsable(true))
          await $0.handle(offered)
        }, phase: .ringing, needsWarning: true),
      AskedRing(
        testDescription: "the app locks while it is asked",
        steps: { await $0.handle(.sessionUsable(false)) }, phase: .pendingUnlock),
      AskedRing(
        testDescription: "accepted for a ring a group call takes, and an offer rings after it",
        steps: {
          await $0.confirmMailboxWarning(callID: nil)
          #expect(await $0.takeGenericRing(ringID: ringID)?.warned == true)
          await $0.handle(offered)
        }, phase: .ringing, needsWarning: true),
      AskedRing(
        testDescription: "a group call takes the ring while it is asked",
        steps: { #expect(await $0.takeGenericRing(ringID: ringID)?.warned == false) },
        phase: .idle),
      AskedRing(
        testDescription: "a level that needs no question", leavesTor: false,
        steps: { await $0.handle(offered) }, phase: .connecting),
    ])
  func answeredRingAsksAtOnce(_ row: AskedRing) async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), leavesTor: row.leavesTor)
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: "a0a1a2a3a4a5a6a7")
    await controller.handle(.answerTapped)
    #expect(await eventually { await controller.state.phase == .fetching })
    #expect(await eventually { await (heldMedia(controller) != nil) == row.leavesTor })

    await row.steps(controller)

    #expect(await eventually { await controller.state.phase == row.phase })
    #expect(await eventually { await (heldMedia(controller) != nil) == row.asksNow })
    #expect(await controller.needsMailboxWarning(controller.state.callID) == row.needsWarning)
    #expect(await recorder.grantsAsked.count == (row.phase == .connecting ? 1 : 0))
  }

  /// What happens to a push ring, and what the route to the mediator hears of it.
  struct RouteRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var takesPin = true
    let steps: @Sendable (CallController) async -> Void
    let wanted: [Bool]
  }

  @Test(
    "the route is wanted from the person's Answer until the call is read or the ring is over",
    arguments: [
      RouteRow(testDescription: "it only rings", steps: { _ in }, wanted: []),
      RouteRow(
        testDescription: "cancelled before an Answer",
        steps: { await $0.handle(.ringCancelled(id: ringID)) }, wanted: []),
      RouteRow(
        testDescription: "answered, before the PIN", takesPin: false,
        steps: { await $0.handle(.answerTapped) }, wanted: [true]),
      RouteRow(
        testDescription: "declined before the PIN", takesPin: false,
        steps: {
          await $0.handle(.answerTapped)
          await $0.handle(.decline)
        }, wanted: [true, false]),
      RouteRow(
        testDescription: "cancelled before the PIN", takesPin: false,
        steps: {
          await $0.handle(.answerTapped)
          await $0.handle(.ringCancelled(id: ringID))
        }, wanted: [true, false]),
      RouteRow(
        testDescription: "the deadline before the PIN", takesPin: false,
        steps: {
          await $0.handle(.answerTapped)
          await $0.handle(.timerFired(.ringDeadline))
        }, wanted: [true, false]),
      RouteRow(
        testDescription: "the offer is read",
        steps: { controller in
          await controller.handle(.answerTapped)
          #expect(await eventually { await controller.state.phase == .fetching })
          await controller.handle(offered)
        }, wanted: [true, false]),
      RouteRow(
        testDescription: "a group call takes it",
        steps: { controller in
          await controller.handle(.answerTapped)
          #expect(await eventually { await controller.state.phase == .fetching })
          _ = await controller.takeGenericRing(ringID: ringID)
        }, wanted: [true, false]),
      RouteRow(
        testDescription: "nothing is read",
        steps: { controller in
          await controller.handle(.answerTapped)
          #expect(await eventually { await controller.state.phase == .fetching })
          await controller.handle(.timerFired(.fetching))
        }, wanted: [true, false]),
      RouteRow(
        testDescription: "the app locks",
        steps: { controller in
          await controller.handle(.answerTapped)
          #expect(await eventually { await controller.state.phase == .fetching })
          await controller.handle(.sessionUsable(false))
        }, wanted: [true, false]),
    ])
  func routeOfAnAnsweredRing(_ row: RouteRow) async {
    let recorder = Recorder()
    let controller = makeController(recorder, takesPin: row.takesPin)
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: "a0a1a2a3a4a5a6a7")

    await row.steps(controller)

    #expect(await recorder.routes == row.wanted)
  }

  @Test("a held answer that is never confirmed declines the call and asks for nothing")
  func unconfirmedHeldGrantDeclines() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: "a0a1a2a3a4a5a6a7")
    await controller.handle(.accept(media: [.audio]))
    await controller.handle(Self.offered)
    #expect(await eventually { await heldMedia(controller) != nil })

    await controller.cancelQuestion()

    #expect(await controller.state.phase == .ended)
    #expect(await recorder.grantsAsked.isEmpty)
  }

  @Test("the warning of a call that is over gives the next call from the same chat no consent")
  func consentEndsWithItsCall() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)
    #expect(await eventually { await recorder.grantsAsked == [peer.ourDid] })
    await controller.handle(.hangUp)
    #expect(await eventually { await controller.state.phase == .ended })

    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    #expect(await controller.needsMailboxWarning(controller.state.callID))
    await controller.handle(.accept(media: [.audio]))
    #expect(await heldMedia(controller) != nil)
    #expect(await recorder.grantsAsked == [peer.ourDid])
  }

  @Test("a confirmation for another call's ID gives the ringing call no consent")
  func consentIsPerCall() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await controller.confirmMailboxWarning(callID: "8b2d3b8f-4caf-4d62-8b1f-2e3a4c5d6e7f")

    #expect(await controller.needsMailboxWarning(controller.state.callID))
    await controller.handle(.accept(media: [.audio]))
    #expect(await recorder.grantsAsked.isEmpty)
  }

  /// What happens to an open question: a tap's, or the one of an answer the system holds.
  struct QuestionRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var held = false
    let steps: @Sendable (CallController) async -> Void
    var stays = false
    var phase = CallPhase.ringing
  }

  private static let second = CallSignal(
    callId: "7a1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1,
    payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))

  private static let gaveUp = CallEvent.signalReceived(
    peer: peer, signal: CallSignal(callId: callID, seq: 2, payload: .end(.cancelled)))

  @Test(
    "a question lives as long as its call, and nothing is asked of the call server for it",
    arguments: [
      QuestionRow(
        testDescription: "the caller gives up", steps: { await $0.handle(gaveUp) }, phase: .ended),
      QuestionRow(
        testDescription: "the caller of a held answer gives up", held: true,
        steps: { await $0.handle(gaveUp) }, phase: .ended),
      QuestionRow(
        testDescription: "the app locks", steps: { await $0.handle(.sessionUsable(false)) },
        phase: .pendingUnlock),
      QuestionRow(
        testDescription: "the app locks on a held answer", held: true,
        steps: { await $0.handle(.sessionUsable(false)) }, phase: .pendingUnlock),
      QuestionRow(testDescription: "the account goes", steps: { await $0.forgetRings() }),
      QuestionRow(
        testDescription: "the account goes on a held answer", held: true,
        steps: { await $0.forgetRings() }),
      QuestionRow(testDescription: "the person says no", steps: { await $0.cancelQuestion() }),
      QuestionRow(
        testDescription: "the person says no to a held answer", held: true,
        steps: { await $0.cancelQuestion() }, phase: .ended),
      QuestionRow(
        testDescription: "another call is agreed to",
        steps: { await $0.confirmMailboxWarning(callID: "another") }, stays: true),
      QuestionRow(
        testDescription: "a second caller waits",
        steps: { await $0.handle(.offerReceived(peer: peer, signal: second, ageMs: 100)) },
        stays: true),
    ])
  func questionLivesWithItsCall(_ row: QuestionRow) async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    if row.held {
      await controller.handle(.accept(media: [.audio]))
    } else {
      #expect(await controller.askBeforeAnswer(callID: callID, media: [.audio]))
    }
    let asked = CallQuestion.ipWarning(callID: callID, media: [.audio], heldBySystem: row.held)
    #expect(await controller.state.question == asked)

    await row.steps(controller)

    #expect(await controller.state.question == (row.stays ? asked : nil))
    #expect(await controller.state.phase == row.phase)
    #expect(await recorder.grantsAsked.isEmpty)
  }

  @Test("the question of an answered ring survives its offer being read and dies with its call")
  func ringQuestionFollowsItsCall() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID)
    await controller.handle(.answerTapped)
    #expect(
      await controller.state.question
        == .ipWarning(callID: nil, media: [.audio], heldBySystem: true))

    await controller.handle(Self.offered)
    #expect(
      await controller.state.question
        == .ipWarning(callID: callID, media: [.audio], heldBySystem: true))

    await controller.handle(Self.gaveUp)
    #expect(await controller.state.question == nil)
  }

  @Test("the question about a second caller goes with them, and none is asked of another call")
  func waitingQuestion() async {
    let recorder = Recorder()
    let other = CallPeer(
      conversationID: "c2", ourDid: "did:peer:2.mailbox", peerDid: "did:peer:2.theirs2",
      displayName: "Boris")
    let controller = makeController(recorder, mailboxes: [other.ourDid])
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]))
    await controller.handle(.offerReceived(peer: other, signal: Self.second, ageMs: 100))

    // A tap meant for a call that is gone answers nothing and asks nothing
    #expect(await controller.askBeforeAnswer(callID: "gone", media: [.audio]))
    #expect(await controller.state.question == nil)
    #expect(await controller.askBeforeAnswer(callID: Self.second.callId, media: [.audio]))
    #expect(await controller.state.question == .waitingIpWarning(callID: Self.second.callId))

    await controller.handle(
      .signalReceived(
        peer: other,
        signal: CallSignal(callId: Self.second.callId, seq: 2, payload: .end(.cancelled))))

    #expect(await controller.state.question == nil)
  }

  @Test("a ring answered up to its warning rings as long as its caller does")
  func answeredRingWaitsForItsCaller() async {
    let recorder = Recorder()
    let clock = ScriptedCallClock()
    let controller = makeController(
      recorder, foreground: Foreground(true), clock: clock, leavesTor: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    #expect(await controller.askBeforeAnswer(callID: callID, media: [.audio]))
    #expect(await eventually { clock.deadlines.contains(59_900) })

    // Past the deadline of a ring nobody answered
    clock.advance(ms: 55_000)
    #expect(await controller.state.phase == .ringing)

    clock.advance(ms: 4_900)
    #expect(await eventually { await controller.state.phase == .ended })
    #expect(await controller.state.question == nil)
  }

  @Test("under a lock nothing is asked or accepted, and a lock takes back what was")
  func lockTakesTheWarningBack() async {
    let recorder = Recorder()
    let controller = makeController(
      recorder, foreground: Foreground(true), leavesTor: true, takesPin: false)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.confirmMailboxWarning(callID: callID)

    await controller.handle(.sessionUsable(false))
    #expect(await !controller.askBeforeAnswer(callID: callID, media: [.audio]))
    await controller.confirmMailboxWarning(callID: callID)
    // The button's Answer goes on to the PIN, with nothing asked before it
    await controller.handle(.accept(media: [.audio]))
    #expect(await controller.state.phase == .unlocking)
    #expect(await controller.state.question == nil)

    await controller.handle(.sessionUsable(true))
    #expect(await controller.askBeforeAnswer(callID: callID, media: [.audio]))
    #expect(await recorder.grantsAsked.isEmpty)
  }

  @Test("a lock leaves a call the person placed the warning they accepted")
  func lockKeepsThePlacedCallsWarning() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.start(peer: peer, media: [.audio]), warned: true)
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .offer } })

    await controller.handle(.sessionUsable(false))

    #expect(await !controller.needsMailboxWarning(controller.state.callID))
  }

  @Test("an Answer tapped as the caller gives up asks nothing and holds nothing")
  func answerAsTheCallerGivesUp() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true), leavesTor: true)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.handle(Self.gaveUp)

    #expect(await controller.askBeforeAnswer(callID: callID, media: [.audio]))
    await controller.handle(.accept(media: [.audio]))

    #expect(await controller.state.question == nil)
  }

  @Test("a call back that meets the declined offer answers it, with a system call for its audio")
  func calledBackIntoGlare() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true))
    _ = await controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID)
    await controller.handle(.decline)
    await controller.handle(.sessionUsable(true))
    let lower = "00000000-0000-4000-8000-000000000000"
    await controller.handle(
      .offerReceived(
        peer: peer,
        signal: CallSignal(
          callId: lower, seq: 1, payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer")),
        ageMs: 100, ringID: ringID))

    await controller.handle(.start(peer: peer, media: [.audio]))

    #expect(await controller.state.callID == lower)
    #expect(await recorder.outgoing.count == 1)
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .answer } })
  }

  @Test("a ring wake that rang nothing leaves nothing of itself to the next call")
  func wakeThatRangNothing() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true))
    await controller.handle(.sessionUsable(true))
    await controller.handle(.ringRead(id: ringID))
    #expect(
      await !controller.ringWake(uuid: UUID(), pushAgeMs: 1_000, id: ringID, opensApp: true))

    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.handle(.socketAuthenticated)

    #expect(await recorder.incoming.count == 1)
    #expect(await recorder.read.isEmpty)
  }

  @Test("a Decline here is told to the other devices, with the age of the call")
  func declineIsTold() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true))
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await controller.handle(.decline)

    #expect(
      await eventually {
        await recorder.turnedDown == ["\(ringingOffer.callId) c1 did:peer:2.ours 100"]
      })
  }

  @Test("declined on another device, the system's ring ends as such, with no missed call")
  func declinedElsewhere() async {
    let recorder = Recorder()
    let controller = makeController(recorder, foreground: Foreground(true))
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))

    await controller.handle(
      .declinedElsewhere(callID: ringingOffer.callId, conversationID: peer.conversationID))

    #expect(await eventually { await recorder.ended.map(\.1) == [.declinedElsewhere] })
    #expect(await recorder.missed == 0)
    #expect(await recorder.turnedDown.isEmpty)
  }

  @Test(
    "candidates reach the relay only once it has taken the answer", arguments: [true, false])
  func candidatesBehindTheAnswer(isTaken: Bool) async {
    let recorder = Recorder()
    let (answers, answer) = AsyncStream.makeStream(of: CallRelayResult.self)
    let controller = makeController(recorder, foreground: Foreground(true), answers: answers)
    await controller.handle(.sessionUsable(true))
    await controller.handle(.offerReceived(peer: peer, signal: ringingOffer, ageMs: 100))
    await controller.handle(.accept(media: [.audio]))
    #expect(await eventually { await recorder.relayed.contains { $0.kind == .answer } })
    await controller.handle(.localCandidates(ufrag: "a", candidates: [], complete: true))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(await !recorder.relayed.contains { $0.kind == .ice })

    answer.yield(isTaken ? .acked : .failed(.unavailable, mayBeQueued: true))

    if isTaken {
      #expect(await eventually { await recorder.relayed.contains { $0.kind == .ice } })
    } else {
      #expect(await eventually { await controller.state.phase == .ended })
      try? await Task.sleep(for: .milliseconds(50))
      #expect(await !recorder.relayed.contains { $0.kind == .ice })
    }
  }
}
