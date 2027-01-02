import NyxCallProtocol
import NyxDomain
import Testing

@testable import NyxCallCore

/// Every row of the transition table of `docs/protocols/calls.md`, "State machine" that the machine
/// owns, on a fake clock.
struct CallMachineTests {
  static let alice = CallPeer(
    conversationID: "c1", ourDid: "did:peer:2.Ez6ours", peerDid: "did:peer:2.Ez6alice",
    displayName: "Alice")
  static let bob = CallPeer(
    conversationID: "c2", ourDid: "did:peer:2.Ez6ours2", peerDid: "did:peer:2.Ez6bob",
    displayName: "Bob")
  static let grant = IceServersGrant(
    servers: [TurnServer(urls: ["turns:t.example:5349"], username: "u1", credential: "c")],
    ttlSeconds: 600)
  static let ringId = "a0a1a2a3a4a5a6a7"
  static let otherRingId = "b0b1b2b3b4b5b6b7"
  static let sdp = "v=0\r\na=ice-ufrag:Xy7q\r\n"
  static let ids = [
    "00000000-0000-4000-8000-000000000001", "00000000-0000-4000-8000-000000000002",
  ]

  /// A machine with a clock, a usable session, and a counter for the call ids it mints.
  struct Rig {
    var machine: CallMachine
    var now: Int64 = 1_000

    init(seen: [String: Bool] = [:], usable: Bool = true) {
      let counter = Counter()
      machine = CallMachine(seen: seen, makeCallID: { counter.next() })
      _ = machine.handle(.sessionUsable(usable), now: 0)
    }

    @discardableResult
    mutating func send(_ event: CallEvent, advance: Int64 = 0) -> [CallEffect] {
      now += advance
      return machine.handle(event, now: now)
    }

    var phase: CallPhase { machine.state.phase }
  }

  final class Counter: @unchecked Sendable {
    private var index = 0
    func next() -> String {
      defer { index += 1 }
      return CallMachineTests.ids[min(index, CallMachineTests.ids.count - 1)]
    }
  }

  static func offer(_ callID: String, seq: Int64 = 1, media: Set<CallMedia> = [.audio])
    -> CallSignal
  {
    CallSignal(callId: callID, seq: seq, payload: .offer(rev: 1, media: media, sdp: sdp))
  }

  static func sentSignals(_ effects: [CallEffect]) -> [CallSignal] {
    effects.compactMap { if case .send(_, _, let signal) = $0 { signal } else { nil } }
  }

  static func token(of effects: [CallEffect]) -> Int? {
    for effect in effects {
      if case .requestIceServers(let token) = effect { return token }
    }
    return nil
  }

  static func sendToken(of effects: [CallEffect]) -> Int? {
    for effect in effects {
      if case .send(let token, _, _) = effect { return token }
    }
    return nil
  }

  static func op(of effects: [CallEffect]) -> Int? {
    for effect in effects {
      switch effect {
      case .createOffer(_, let op, _, _, _), .createAnswer(_, let op, _, _, _, _),
        .createRenegotiation(let op, _, _), .applyRenegotiation(let op, _):
        return op
      default: continue
      }
    }
    return nil
  }

  static func isNotice(_ effect: CallEffect) -> Bool {
    if case .notifyMissed = effect { true } else { false }
  }

  /// Drives an outgoing call to `connecting`.
  static func outgoingToConnecting(_ rig: inout Rig, media: Set<CallMedia> = [.audio]) {
    var fx = rig.send(.start(peer: alice, media: media))
    let grantToken = token(of: fx)!
    fx = rig.send(.grantReceived(token: grantToken, grant: grant))
    fx = rig.send(.localDescriptionReady(op: op(of: fx)!, sdp: sdp))
    let callID = rig.machine.state.callID!
    rig.send(
      .signalReceived(
        peer: alice,
        signal: CallSignal(
          callId: callID, seq: 1, payload: .answer(rev: 1, media: [.audio], sdp: sdp))))
  }

  // MARK: - Outgoing

  @Test("an outgoing call goes preparing, offered, connecting, active and ends with a hangup")
  func outgoingHappyPath() {
    var rig = Rig()
    var fx = rig.send(.start(peer: Self.alice, media: [.audio, .video]))
    #expect(rig.phase == .preparing)
    #expect(fx.contains(.startTimer(.grant, afterMs: CallConstants.grantWaitMs)))
    let grantToken = Self.token(of: fx)!

    fx = rig.send(.grantReceived(token: grantToken, grant: Self.grant))
    #expect(fx.contains(.cancelTimer(.grant)))
    guard
      case .createOffer(let callID, let op, let media, let camera, _) = fx.first(where: {
        if case .createOffer = $0 { true } else { false }
      })!
    else { return }
    #expect(callID == Self.ids[0])
    #expect(media == [.audio, .video])
    #expect(camera)

    fx = rig.send(.localDescriptionReady(op: op, sdp: Self.sdp))
    #expect(rig.phase == .offered)
    let offer = Self.sentSignals(fx).first!
    #expect(offer.kind == .offer)
    #expect(offer.seq == 1)
    #expect(fx.contains(.startTimer(.ring, afterMs: 60_000)))

    fx = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: callID, seq: 1, payload: .answer(rev: 1, media: [.audio], sdp: Self.sdp))))
    #expect(rig.phase == .connecting)
    #expect(fx.contains(.applyRemoteAnswer(sdp: Self.sdp)))
    #expect(fx.contains(.startTimer(.connect, afterMs: 20_000)))
    // Answered by voice: the callee's camera is off, ours stays on and the call stays a video call
    #expect(rig.machine.state.media == [.audio, .video])
    #expect(!rig.machine.state.remoteVideo)

    fx = rig.send(.iceState(.connected), advance: 2_000)
    #expect(rig.phase == .active)
    #expect(fx.contains(.runStatsGuard))

    fx = rig.send(.hangUp, advance: 5_000)
    #expect(rig.phase == .ended)
    #expect(rig.machine.state.outcome == .answered)
    #expect(Self.sentSignals(fx).first?.payload == .end(.hangup))
    #expect(fx.contains(.releaseIceServers(usernames: ["u1"])))
    #expect(fx.contains(.closeMedia))
    let record = fx.compactMap { if case .file(let r) = $0 { r } else { nil } }.first
    #expect(record?.connectedDurationMs == 5_000)
    #expect(record?.outcome == .answered)
    #expect(record?.media == [.audio, .video])
  }

  @Test("an unanswered offer ends as a timeout after 60 seconds and tells the callee")
  func ringTimeout() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    var other = Rig()
    var fx = other.send(.start(peer: Self.alice, media: [.audio]))
    fx = other.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
    other.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
    fx = other.send(.timerFired(.ring), advance: 60_000)
    #expect(other.phase == .ended)
    #expect(Self.sentSignals(fx).first?.payload == .end(.timeout))
    #expect(other.machine.state.outcome == .missed)
  }

  @Test("no grant in time ends the call as failed with nothing queued")
  func grantTimeout() {
    var rig = Rig()
    rig.send(.start(peer: Self.alice, media: [.audio]))
    let fx = rig.send(.timerFired(.grant), advance: CallConstants.grantWaitMs)
    #expect(rig.phase == .ended)
    #expect(rig.machine.state.failure == .noGrant)
    #expect(Self.sentSignals(fx).isEmpty)
  }

  @Test("a refused grant ends the call with the mediator's failure")
  func grantRefused() {
    var rig = Rig()
    let token = Self.token(of: rig.send(.start(peer: Self.alice, media: [.audio])))!
    rig.send(.grantRefused(token: token, failure: .unavailable))
    #expect(rig.machine.state.outcome == .failed)
    #expect(rig.machine.state.failure == .unavailable)
  }

  @Test("a NACKed offer ends failed and sends no end, a lost one cancels")
  func relayFailure() {
    for (queued, expectSend) in [(false, false), (true, true)] {
      var rig = Rig()
      var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
      fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
      fx = rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
      let token = Self.sendToken(of: fx)!
      fx = rig.send(.relayFailed(token: token, failure: .notCallable, mayBeQueued: queued))
      #expect(rig.machine.state.failure == .notCallable)
      #expect(rig.phase == .ended)
      #expect(Self.sentSignals(fx).isEmpty != expectSend)
    }
  }

  @Test("the callee declining ends the outgoing call as declined")
  func remoteDecline() {
    var rig = Rig()
    var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
    fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
    rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
    rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(callId: Self.ids[0], seq: 1, payload: .end(.declined))))
    #expect(rig.machine.state.outcome == .declined)
  }

  // MARK: - Incoming

  @Test("a fresh offer on a usable session rings named and accept answers it")
  func incomingNamed() {
    var rig = Rig()
    let callID = "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"
    var fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer(callID, media: [.audio, .video]), ageMs: 1_840))
    #expect(rig.phase == .ringing)
    #expect(rig.machine.state.isNamed)
    #expect(rig.machine.state.media == [.audio, .video])
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 48_160)))

    fx = rig.send(.accept(media: [.audio]))
    #expect(rig.phase == .accepting)
    fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
    guard
      case .createAnswer(_, let op, let offerSdp, _, let camera, _) = fx.first(where: {
        if case .createAnswer = $0 { true } else { false }
      })!
    else { return }
    #expect(offerSdp == Self.sdp)
    #expect(!camera)
    fx = rig.send(.localDescriptionReady(op: op, sdp: Self.sdp))
    let answer = Self.sentSignals(fx).first!
    #expect(answer.payload == .answer(rev: 1, media: [.audio], sdp: Self.sdp))
    fx = rig.send(.relayAcked(token: Self.sendToken(of: fx)!))
    #expect(rig.phase == .connecting)
    #expect(fx.contains(.startTimer(.connect, afterMs: 20_000)))
  }

  @Test(
    "a call the system will not start ends as unavailable, telling only who was told of it",
    arguments: [CallPhase.preparing, .offered, .accepting])
  func systemRefusesTheCall(at phase: CallPhase) {
    var rig = Rig()
    if phase == .accepting {
      rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
      rig.send(.accept(media: [.audio]))
    } else {
      var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
      if phase == .offered {
        fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
        rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
      }
    }
    #expect(rig.phase == phase)

    let fx = rig.send(.systemRefused)

    #expect(rig.phase == .ended)
    #expect(rig.machine.state.failure == .unavailable)
    let told: [CallSignal.Payload] = phase == .offered ? [.end(.failed)] : []
    #expect(Self.sentSignals(fx).map(\.payload) == told)
    #expect(rig.send(.systemRefused).isEmpty)
  }

  /// CallKit's reset, and an end the system makes on its own, such as a phone call taken over ours.
  @Test(
    "the system ending a call that is on releases the media and tells the peer",
    arguments: [CallPhase.offered, .connecting, .active, .reconnecting])
  func systemEndsACallThatIsOn(at phase: CallPhase) {
    var rig = Rig()
    if phase == .offered {
      var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
      fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
      rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
    } else {
      Self.outgoingToConnecting(&rig)
      if phase != .connecting { rig.send(.iceState(.connected)) }
      if phase == .reconnecting { rig.send(.networkChanged) }
    }
    #expect(rig.phase == phase)

    let fx = rig.send(.systemEnded)

    #expect(rig.phase == .ended)
    #expect(fx.contains(.closeMedia))
    let reason: EndReason = phase == .offered || phase == .connecting ? .cancelled : .hangup
    #expect(Self.sentSignals(fx).map(\.payload) == [.end(reason)])
  }

  /// Drives an incoming call to `accepting` with its answer on the way.
  ///
  /// - Returns: the token of the answer's relay.
  private static func incomingToAnswerSent(_ rig: inout Rig) -> Int {
    rig.send(.offerReceived(peer: alice, signal: offer(ids[0]), ageMs: 0))
    var fx = rig.send(.accept(media: [.audio]))
    fx = rig.send(.grantReceived(token: token(of: fx)!, grant: grant))
    fx = rig.send(.localDescriptionReady(op: op(of: fx)!, sdp: sdp))
    return sendToken(of: fx)!
  }

  @Test(
    "ICE that connects before the answer's relay is settled makes the call active for good",
    arguments: [true, false])
  func connectedBeforeTheAck(acked: Bool) {
    var rig = Rig()
    let answer = Self.incomingToAnswerSent(&rig)

    var fx = rig.send(.iceState(.connected), advance: 400)
    #expect(rig.phase == .active)
    #expect(rig.machine.state.connectedAtMs == rig.now)
    #expect(fx.contains(.runStatsGuard))

    fx = rig.send(
      acked
        ? .relayAcked(token: answer)
        : .relayFailed(token: answer, failure: .unavailable, mayBeQueued: true), advance: 400)
    #expect(rig.phase == .active)
    #expect(fx.isEmpty)
  }

  @Test("ICE that fails before the answer's relay is acknowledged leaves the call to its timer")
  func iceFailsBeforeTheAck() {
    var rig = Rig()
    let answer = Self.incomingToAnswerSent(&rig)
    rig.send(.iceState(.failed))
    #expect(rig.phase == .accepting)
    let fx = rig.send(.relayAcked(token: answer))
    #expect(fx.contains(.startTimer(.connect, afterMs: 20_000)))
  }

  @Test("an offer at 50 seconds of age is filed as missed and never rings")
  func staleOffer() {
    var rig = Rig()
    let fx = rig.send(
      .offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 50_000))
    #expect(rig.phase == .idle)
    #expect(fx.contains { if case .file(let r) = $0 { r.outcome == .missed } else { false } })
    #expect(fx.contains(where: Self.isNotice))
  }

  // MARK: - A drained offer's hold

  static func endSignal(_ callID: String, _ reason: EndReason, seq: Int64 = 2) -> CallSignal {
    CallSignal(callId: callID, seq: seq, payload: .end(reason))
  }

  static func isFile(_ outcome: CallOutcome) -> (CallEffect) -> Bool {
    { if case .file(let record) = $0 { record.outcome == outcome } else { false } }
  }

  @Test("a drained offer is held, and rings with its original deadline when nothing follows")
  func drainedOfferRingsAfterTheHold() {
    var rig = Rig()
    var fx = rig.send(
      .offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 4_000))
    #expect(rig.phase == .idle)
    #expect(fx.contains(.startTimer(.offerHold, afterMs: 1_500)))
    #expect(!fx.contains(.startTimer(.ringDeadline, afterMs: 46_000)))

    fx = rig.send(.timerFired(.offerHold), advance: 1_500)
    #expect(rig.phase == .ringing)
    #expect(rig.machine.state.callID == Self.ids[0])
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 44_500)))
  }

  @Test("an offer under two seconds old rings at once")
  func liveOfferIsNotHeld() {
    var rig = Rig()
    let fx = rig.send(
      .offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 1_999))
    #expect(rig.phase == .ringing)
    #expect(!fx.contains(.startTimer(.offerHold, afterMs: 1_500)))
  }

  @Test("the end of a held offer's call files it missed, never rings and keeps the offer seen")
  func endDuringTheHold() {
    var rig = Rig()
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 4_000))
    var fx = rig.send(
      .signalReceived(peer: Self.alice, signal: Self.endSignal(Self.ids[0], .cancelled)),
      advance: 100)
    #expect(rig.phase == .idle)
    #expect(fx.contains(where: Self.isFile(.missed)))
    #expect(fx.contains(where: Self.isNotice))
    #expect(fx.contains(.markSeen(callID: Self.ids[0], ended: true)))
    #expect(fx.contains(.cancelTimer(.offerHold)))

    fx = rig.send(.timerFired(.offerHold), advance: 1_400)
    #expect(rig.phase == .idle)
    fx = rig.send(
      .offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 5_000))
    #expect(fx.isEmpty)
  }

  @Test("an end elsewhere during the hold files the call cancelled with no notice")
  func endElsewhereDuringTheHold() {
    var rig = Rig()
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 4_000))
    let fx = rig.send(
      .signalReceived(peer: Self.alice, signal: Self.endSignal(Self.ids[0], .elsewhere)))
    #expect(rig.phase == .idle)
    #expect(fx.contains(where: Self.isFile(.cancelled)))
    #expect(!fx.contains(where: Self.isNotice))
  }

  @Test("the hold files the offer at once, so a process death leaves a missed call")
  func holdFilesTheOfferAtOnce() {
    var rig = Rig()
    let fx = rig.send(
      .offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 4_000))
    #expect(fx.contains(where: Self.isFile(.missed)))
    #expect(fx.contains(.markSeen(callID: Self.ids[0], ended: false)))
    #expect(!fx.contains(where: Self.isNotice))
  }

  @Test("signals of the held call wait for the ring, and an offer seen again does not ring twice")
  func signalsDuringTheHoldAreKept() {
    var rig = Rig()
    let offer = Self.offer(Self.ids[0])
    rig.send(.offerReceived(peer: Self.alice, signal: offer, ageMs: 4_000))
    let ice = CallSignal(
      callId: Self.ids[0], seq: 2, payload: .ice(ufrag: "Xy7q", candidates: [], complete: true))
    var fx = rig.send(.signalReceived(peer: Self.alice, signal: ice), advance: 100)
    #expect(fx.isEmpty)
    fx = rig.send(.offerReceived(peer: Self.alice, signal: offer, ageMs: 4_000))
    #expect(fx.isEmpty)

    fx = rig.send(.timerFired(.offerHold), advance: 1_400)
    #expect(rig.phase == .ringing)
    rig.send(.accept(media: [.audio]))
    #expect(rig.machine.state.callID == Self.ids[0])
  }

  @Test("a second offer during the hold rings the held one now and waits behind it")
  func secondOfferDuringTheHold() {
    var rig = Rig()
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 4_000))
    let fx = rig.send(
      .offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 100), advance: 200)
    #expect(rig.phase == .ringing)
    #expect(rig.machine.state.callID == Self.ids[0])
    #expect(rig.machine.state.waiting?.callID == Self.ids[1])
    #expect(fx.contains(.cancelTimer(.offerHold)))
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 45_800)))
  }

  @Test("a ring wake during the hold rings the held offer now")
  func ringWakeDuringTheHold() {
    var rig = Rig()
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 4_000))
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId), advance: 300)
    #expect(rig.phase == .ringing)
    #expect(rig.machine.state.callID == Self.ids[0])
    #expect(rig.send(.decline).contains(.ringFinished(id: Self.ringId)))
  }

  @Test("a cancel wake of the held offer's ring files it missed with no notice")
  func cancelWakeDuringTheHold() {
    var rig = Rig()
    rig.send(Self.ringOffer(Self.ringId, ageMs: 4_000))
    let fx = rig.send(.ringCancelled(id: Self.ringId), advance: 200)
    #expect(rig.phase == .idle)
    #expect(fx.contains(where: Self.isFile(.missed)))
    #expect(!fx.contains(where: Self.isNotice))
    #expect(fx.contains(.markSeen(callID: Self.ids[0], ended: true)))
  }

  @Test("the held offer counts once towards the ring spam limit")
  func holdCountsOnceForSpam() {
    var rig = Rig()
    for index in 0..<3 {
      let id = "00000000-0000-4000-8000-00000000010\(index)"
      rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(id), ageMs: 3_000))
      rig.send(.timerFired(.offerHold), advance: 1_500)
      rig.send(.decline, advance: 100)
    }
    let fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer("00000000-0000-4000-8000-000000000199"),
        ageMs: 3_000))
    #expect(rig.phase == .ended)
    #expect(fx.contains(where: Self.isFile(.missed)))
    #expect(!fx.contains(.startTimer(.offerHold, afterMs: 1_500)))
  }

  @Test("a call id that was seen never rings again")
  func seenOffer() {
    var rig = Rig(seen: [Self.ids[0]: true])
    let fx = rig.send(
      .offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 10))
    #expect(rig.phase == .idle)
    #expect(fx.isEmpty)
  }

  @Test("the fourth ring from one peer within two minutes is a silent missed call")
  func ringSpam() {
    var rig = Rig()
    for index in 0..<3 {
      let id = "00000000-0000-4000-8000-00000000010\(index)"
      rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(id), ageMs: 0), advance: 1_000)
      #expect(rig.phase == .ringing)
      rig.send(.decline)
    }
    let fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer("00000000-0000-4000-8000-000000000199"), ageMs: 0),
      advance: 1_000)
    #expect(rig.phase == .ended)
    #expect(fx.contains { if case .file(let r) = $0 { r.outcome == .missed } else { false } })
    #expect(!fx.contains(where: Self.isNotice))
  }

  @Test("the caller's end on a ringing call files a missed call with a notification")
  func remoteCancelWhileRinging() {
    var rig = Rig()
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
    let fx = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(callId: Self.ids[0], seq: 2, payload: .end(.cancelled))))
    #expect(rig.machine.state.outcome == .missed)
    #expect(fx.contains(where: Self.isNotice))
  }

  @Test("an end elsewhere on a ringing call stops it with no missed call filed or posted")
  func answeredOnAnotherDevice() {
    var rig = Rig()
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
    let fx = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(callId: Self.ids[0], seq: 2, payload: .end(.elsewhere))))
    #expect(rig.machine.state.phase == .ended)
    #expect(rig.machine.state.endReason == .elsewhere)
    #expect(!fx.contains { if case .file = $0 { true } else { false } })
    #expect(!fx.contains(where: Self.isNotice))
  }

  // MARK: - Push-woken, no keys

  @Test("a ring wake without keys rings generic until the local deadline, then it is missed")
  func genericDeadline() {
    var rig = Rig(usable: false)
    var fx = rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    #expect(rig.phase == .pendingUnlock)
    #expect(!rig.machine.state.isNamed)
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 40_000)))
    fx = rig.send(.timerFired(.ringDeadline), advance: 40_000)
    #expect(rig.machine.state.outcome == .missed)
    #expect(fx.contains(where: Self.isNotice))
    #expect(!fx.contains { if case .file = $0 { true } else { false } })
  }

  @Test("a group call takes a generic ring that holds no offer, silently, rung or answered")
  func groupTakesTheGenericRing() {
    for answered in [false, true] {
      var rig = Rig(usable: true)
      rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
      if answered { rig.send(.answerTapped) }
      #expect(rig.machine.ringsGenerically)
      let fx = rig.send(.ringTaken, advance: 2_000)
      #expect(rig.phase == .idle)
      #expect(fx.contains(.ringFinished(id: Self.ringId)))
      #expect(fx.contains(.cancelTimer(.ringDeadline)))
      #expect(!fx.contains { if case .file = $0 { true } else { false } })
      #expect(!fx.contains(where: Self.isNotice))
    }

    var rig = Rig(usable: true)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 1_000))
    #expect(!rig.machine.ringsGenerically)
    rig.send(.ringTaken)
    #expect(rig.phase == .ringing)
  }

  private static func wake(_ ringID: String?) -> CallEvent {
    .ringWake(deadlineMs: 40_000, id: ringID)
  }

  /// The offer of the call `ids[call]`, `ageMs` old, of the ring `ringID`.
  private static func ringOffer(
    _ ringID: String?, call: Int = 0, peer: CallPeer = alice, ageMs: Int64 = 100
  ) -> CallEvent {
    .offerReceived(peer: peer, signal: offer(ids[call]), ageMs: ageMs, ringID: ringID)
  }

  /// One way a wake, its frame and its cancel meet, on a machine with a usable session.
  struct Meeting: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let steps: @Sendable (inout Rig) -> Void
  }

  @Test(
    "a wake and its frame are tied by the ring id, in whatever order they come",
    arguments: [
      Meeting(testDescription: "the wake first") { rig in
        rig.send(wake(ringId))
        #expect(rig.phase == .pendingUnlock)
        rig.send(ringOffer(ringId))
        #expect(rig.phase == .ringing)
        #expect(rig.send(wake(ringId)).isEmpty)
        rig.send(.decline)
        #expect(rig.send(wake(ringId)) == [.ringFinished(id: ringId)])
        #expect(rig.phase == .ended)
      },
      Meeting(testDescription: "the frame first, and the session closes before the wake") { rig in
        rig.send(ringOffer(ringId))
        rig.send(.decline)
        rig.send(.sessionUsable(false))
        #expect(rig.send(wake(ringId)) == [.ringFinished(id: ringId)])
        #expect(rig.phase == .ended)
        rig.send(wake(otherRingId))
        #expect(rig.phase == .pendingUnlock)
      },
      Meeting(testDescription: "a read id is kept for 60 s") { rig in
        rig.send(ringOffer(ringId))
        rig.send(.decline)
        rig.send(wake(ringId), advance: 60_001)
        #expect(rig.phase == .pendingUnlock)
      },
      Meeting(testDescription: "the cancel first") { rig in
        rig.send(.ringCancelled(id: ringId))
        // Not "finished": the cancel's own alert says what became of it
        #expect(rig.send(wake(ringId)).isEmpty)
        let fx = rig.send(ringOffer(ringId), advance: 40_000)
        #expect(rig.phase == .idle)
        #expect(fx.contains { isFile($0, .missed) })
        #expect(!fx.contains(where: isNotice))
      },
      Meeting(testDescription: "declined, then read") { rig in
        rig.send(.sessionUsable(false))
        rig.send(wake(ringId))
        #expect(sentSignals(rig.send(.decline, advance: 5_000)).isEmpty)
        // A cancel after it does not make it a missed call
        rig.send(.ringCancelled(id: ringId))
        #expect(rig.machine.outcome(ringID: ringId, now: rig.now)?.outcome == .declined)
        #expect(rig.machine.outcome(ringID: otherRingId, now: rig.now)?.outcome != .declined)
        rig.send(.sessionUsable(true))
        #expect(rig.send(ringOffer(ringId)).contains { isFile($0, .declined) })
        #expect(rig.phase == .ended)
        rig.send(ringOffer(otherRingId, call: 1))
        #expect(rig.phase == .ringing)
      },
      Meeting(testDescription: "ran out, then read") { rig in
        rig.send(wake(ringId))
        rig.send(.timerFired(.ringDeadline), advance: 40_000)
        let fx = rig.send(ringOffer(ringId))
        #expect(rig.phase == .ended)
        #expect(fx.contains { isFile($0, .missed) })
        #expect(!fx.contains(where: isNotice))
      },
      Meeting(testDescription: "an ended id is kept as long as a queued offer") { rig in
        rig.send(.ringCancelled(id: ringId))
        rig.send(wake(ringId), advance: CallConstants.longTtlSeconds * 1_000 + 1)
        #expect(rig.phase == .pendingUnlock)
      },
      Meeting(testDescription: "taken by a group call") { rig in
        rig.send(wake(ringId))
        rig.send(.ringTaken)
        #expect(rig.send(wake(ringId)) == [.ringFinished(id: ringId)])
        rig.send(ringOffer(ringId))
        #expect(rig.phase == .ringing)
      },
      Meeting(testDescription: "a stale offer closes only the id it names") { rig in
        rig.send(.sessionUsable(false))
        rig.send(wake(ringId))
        rig.send(wake(otherRingId))
        rig.send(.answerTapped)
        rig.send(.sessionUsable(true))
        rig.send(.pinSucceeded)
        var fx = rig.send(ringOffer(ringId, ageMs: 61_000))
        #expect(rig.phase == .fetching)
        #expect(fx.contains { isFile($0, .missed) })
        #expect(fx.contains(.ringFinished(id: ringId)))
        #expect(!fx.contains(.ringFinished(id: otherRingId)))
        fx = rig.send(ringOffer(otherRingId, call: 1, peer: bob, ageMs: 61_000))
        #expect(rig.phase == .ended)
        #expect(fx.contains(.ringFinished(id: otherRingId)))
      },
      Meeting(testDescription: "a second entry of one call, its frame first") { rig in
        rig.send(ringOffer(ringId))
        #expect(rig.send(ringOffer(otherRingId)).isEmpty)
        rig.send(.decline)
        #expect(rig.send(wake(otherRingId)) == [.ringFinished(id: otherRingId)])
        #expect(rig.phase == .ended)
      },
      Meeting(testDescription: "a second entry of one call, its wake first") { rig in
        rig.send(ringOffer(ringId))
        rig.send(.decline)
        rig.send(wake(otherRingId))
        #expect(rig.phase == .pendingUnlock)
        let fx = rig.send(ringOffer(otherRingId))
        #expect(rig.phase == .ended)
        #expect(fx.contains(.ringFinished(id: otherRingId)))
        #expect(!fx.contains(where: isNotice))
      },
      Meeting(testDescription: "an offer that takes the ring leaves the other caller's to ring") {
        rig in
        rig.send(wake(ringId))
        rig.send(wake(otherRingId))
        rig.send(ringOffer(ringId))
        rig.send(.decline)
        rig.send(ringOffer(otherRingId, call: 1, peer: bob))
        #expect(rig.phase == .ringing)
      },
      Meeting(testDescription: "a cancel of the only ring while its offer is fetched") { rig in
        rig.send(wake(ringId))
        rig.send(.answerTapped)
        rig.send(.pinSucceeded)
        rig.send(.ringCancelled(id: ringId))
        #expect(rig.phase == .fetching)
        let fx = rig.send(ringOffer(ringId))
        #expect(rig.phase == .ended)
        #expect(fx.contains { isFile($0, .missed) })
        #expect(!fx.contains(where: isNotice))
      },
      Meeting(testDescription: "a caller who gives up leaves the answered ring to the other") {
        rig in
        rig.send(wake(ringId))
        rig.send(wake(otherRingId))
        rig.send(.answerTapped)
        rig.send(.pinSucceeded)
        rig.send(.ringCancelled(id: ringId))
        #expect(rig.phase == .fetching)
        #expect(!rig.machine.ringHolds(ringId))
        #expect(rig.send(ringOffer(ringId)).contains { isFile($0, .missed) })
        #expect(rig.phase == .fetching)
        rig.send(ringOffer(otherRingId, call: 1, peer: bob))
        #expect(rig.phase == .accepting)
      },
      Meeting(testDescription: "a cancel of another ring leaves the held offer to ring") { rig in
        rig.send(ringOffer(ringId, ageMs: 4_000))
        rig.send(.ringCancelled(id: otherRingId))
        rig.send(.timerFired(.offerHold), advance: 1_500)
        #expect(rig.phase == .ringing)
      },
      Meeting(testDescription: "an end read before its offer") { rig in
        rig.send(wake(ringId))
        rig.send(.signalReceived(peer: alice, signal: endSignal(ids[0], .cancelled)))
        let fx = rig.send(ringOffer(ringId))
        #expect(rig.phase == .ended)
        #expect(fx.contains { isFile($0, .missed) })
        #expect(fx.contains(where: isNotice))
        // The caller's cancel alert, if it is still to come, must not say "Call ended"
        #expect(!fx.contains(.ringFinished(id: ringId)))
        #expect(rig.send(wake(ringId)).isEmpty)
      },
      Meeting(testDescription: "an end read before its offer, after the cancel") { rig in
        rig.send(.ringCancelled(id: ringId))
        rig.send(.signalReceived(peer: alice, signal: endSignal(ids[0], .cancelled)))
        let fx = rig.send(ringOffer(ringId))
        #expect(fx.contains { isFile($0, .missed) })
        #expect(!fx.contains(where: isNotice))
      },
      Meeting(testDescription: "a frame with no id silences no wake") { rig in
        rig.send(ringOffer(nil))
        rig.send(.decline)
        rig.send(wake(ringId))
        #expect(rig.phase == .pendingUnlock)
      },
      Meeting(testDescription: "a stale offer with no id closes nothing") { rig in
        rig.send(wake(nil))
        rig.send(.answerTapped)
        rig.send(ringOffer(nil, ageMs: 61_000))
        #expect(rig.phase == .fetching)
      },
      Meeting(testDescription: "a group ring: read first, or closing its own id") { rig in
        rig.send(.ringRead(id: ringId))
        #expect(rig.send(wake(ringId)) == [.ringFinished(id: ringId)])
        rig.send(wake(otherRingId))
        rig.send(wake("c0c1c2c3c4c5c6c7"))
        rig.send(.ringRead(id: "c0c1c2c3c4c5c6c7"))
        #expect(rig.phase == .pendingUnlock)
        let fx = rig.send(.ringRead(id: otherRingId))
        #expect(rig.phase == .ended)
        #expect(fx.contains(.ringFinished(id: otherRingId)))
        #expect(!fx.contains(where: isNotice))
      },
      Meeting(testDescription: "the last 64 ids are kept") { rig in
        let ids = (0...64).map { "a0a1a2a3a4a5\(1_000 + $0)" }
        for id in ids { rig.send(.ringRead(id: id)) }
        #expect(rig.send(wake(ids[1])) == [.ringFinished(id: ids[1])])
        rig.send(wake(ids[0]))
        #expect(rig.phase == .pendingUnlock)
      },
      Meeting(testDescription: "signed out") { rig in
        rig.send(.ringCancelled(id: ringId))
        rig.machine.forgetRings()
        rig.send(wake(ringId))
        #expect(rig.phase == .pendingUnlock)
      },
    ])
  func wakeMeetsFrame(_ row: Meeting) {
    var rig = Rig()
    row.steps(&rig)
  }

  @Test(
    "an end read before its offer leaves a missed call, unless it was glare or another device's",
    arguments: [
      (EndReason.cancelled, true), (.timeout, true), (.glare, false), (.elsewhere, false),
    ])
  func endBeforeItsOffer(reason: EndReason, isMissed: Bool) {
    var rig = Rig()
    rig.send(.signalReceived(peer: Self.alice, signal: Self.endSignal(Self.ids[0], reason)))

    let fx = rig.send(Self.ringOffer(nil))

    #expect(rig.phase == .idle)
    #expect(fx.contains(where: Self.isFile(.missed)) == isMissed)
    #expect(fx.contains(where: Self.isNotice) == isMissed)
    // Once, however often the offer comes
    #expect(rig.send(Self.ringOffer(nil)).isEmpty)
  }

  static let lowerId = "00000000-0000-4000-8000-000000000000"
  static let higherId = "ffffffff-ffff-4fff-8fff-ffffffffffff"

  @Test(
    "a ring declined before it was read still meets our call back to that peer in glare",
    arguments: [(lowerId, CallPhase.accepting), (higherId, .preparing)])
  func declinedThenCalledBack(theirs: String, phase: CallPhase) {
    var rig = Rig(usable: false)
    rig.send(Self.wake(Self.ringId))
    rig.send(.decline)
    rig.send(.sessionUsable(true))
    rig.send(.start(peer: Self.alice, media: [.audio]))

    let fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer(theirs), ageMs: 5_000, ringID: Self.ringId))

    #expect(rig.phase == phase)
    #expect(!fx.contains(where: Self.isFile(.declined)))
  }

  enum FiledOffer: CaseIterable {
    case wins, loses, gaveUp, stale, locked, forgotten

    var theirs: String {
      self == .loses ? CallMachineTests.higherId : CallMachineTests.lowerId
    }
  }

  @Test(
    "a declined offer read before our call back is answered in its place while it still may be",
    arguments: FiledOffer.allCases)
  func calledBackAfterTheOfferWasRead(_ row: FiledOffer) {
    var rig = Rig(usable: false)
    rig.send(Self.wake(Self.ringId))
    rig.send(.decline)
    rig.send(.sessionUsable(true))
    rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer(row.theirs), ageMs: 5_000, ringID: Self.ringId))
    switch row {
    case .wins, .loses: break
    case .gaveUp:
      let gaveUp = Self.endSignal(row.theirs, .cancelled)
      rig.send(.signalReceived(peer: Self.alice, signal: gaveUp))
    case .stale: rig.now += 45_000
    case .locked:
      rig.send(.sessionUsable(false))
      rig.send(.sessionUsable(true))
    case .forgotten: rig.machine.forgetRings()
    }

    let fx = rig.send(.start(peer: Self.alice, media: [.audio]))

    #expect(rig.phase == (row == .wins ? .accepting : .preparing))
    #expect(rig.machine.state.callID == (row == .wins ? row.theirs : Self.ids[0]))
    // The two that cross are one row: ours is neither filed nor sent when theirs is answered
    let ours = fx.contains {
      if case .file(let record) = $0 { record.callID == Self.ids[0] } else { false }
    }
    #expect(ours == (row != .wins))
    #expect(Self.sentSignals(fx).isEmpty)
  }

  @Test("an Answer tapped before its offer arrived gives the caller's ring its whole minute")
  func answeredBeforeItsOfferRunsAsLongAsTheRing() {
    var rig = Rig(usable: false)
    rig.send(Self.wake(Self.ringId))
    rig.send(.answerTapped)
    #expect(rig.phase == .unlocking)

    let fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 5_000, ringID: Self.ringId))

    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 55_000)))
  }

  @Test(
    "a dropped offer ends the ring it woke with the missed-call notice, a blocked one quietly",
    arguments: [true, false])
  func droppedOfferEndsItsRing(missed: Bool) {
    var rig = Rig(usable: false)
    rig.send(Self.wake(Self.ringId))

    let fx = rig.send(.ringRead(id: Self.ringId, missed: missed))

    #expect(rig.phase == .ended)
    #expect(fx.contains(where: Self.isNotice) == missed)
  }

  @Test("a dropped offer that ends no ring leaves its wake, still to come, to ring")
  func droppedBeforeItsWake() {
    var rig = Rig(usable: false)
    rig.send(.ringRead(id: Self.ringId, missed: true))

    rig.send(Self.wake(Self.ringId))

    #expect(rig.phase == .pendingUnlock)
  }

  @Test(
    "our call back is left alone by a declined ring whose caller gave up, and by another peer's",
    arguments: [true, false])
  func declinedOfferBesideOurCall(gaveUp: Bool) {
    var rig = Rig(usable: false)
    rig.send(Self.wake(Self.ringId))
    rig.send(.decline)
    if gaveUp { rig.send(.ringCancelled(id: Self.ringId)) }
    rig.send(.sessionUsable(true))
    rig.send(.start(peer: Self.alice, media: [.audio]))

    let fx = rig.send(
      .offerReceived(
        peer: gaveUp ? Self.alice : Self.bob, signal: Self.offer(Self.lowerId), ageMs: 5_000,
        ringID: Self.ringId))

    #expect(rig.phase == .preparing)
    #expect(rig.machine.state.waiting == nil)
    #expect(fx.contains(where: Self.isFile(.declined)))
  }

  @Test(
    "a cancel ends the generic ring waiting on the PIN with no notice, and the offer drained later is filed missed",
    arguments: [CallPhase.pendingUnlock, .unlocking])
  func cancelEndsTheGenericRing(phase: CallPhase) {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    if phase == .unlocking { rig.send(.answerTapped) }
    #expect(rig.phase == phase)

    var fx = rig.send(.ringCancelled(id: Self.ringId), advance: 2_000)
    #expect(rig.phase == .ended)
    #expect(rig.machine.state.outcome == .missed)
    #expect(fx.contains(.ringFinished(id: Self.ringId)))
    #expect(!fx.contains(where: Self.isNotice))

    rig.send(.sessionUsable(true), advance: 5_000)
    fx = rig.send(Self.ringOffer(Self.ringId, ageMs: 8_000), advance: 1_000)
    #expect(rig.phase == .ended)
    #expect(fx.contains { if case .file(let r) = $0 { r.outcome == .missed } else { false } })
    #expect(!fx.contains(where: Self.isNotice))
  }

  @Test(
    "a cancel of another ring, or one while an offer is fetched or rings, changes nothing on screen"
  )
  func cancelIsIgnoredOutsideItsRing() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.ringCancelled(id: "b0b1b2b3b4b5b6b7"))
    #expect(rig.phase == .pendingUnlock)

    var fetching = Rig(usable: true)
    fetching.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    fetching.send(.answerTapped)
    fetching.send(.pinSucceeded)
    #expect(fetching.phase == .fetching)
    fetching.send(.ringCancelled(id: Self.ringId))
    #expect(fetching.phase == .fetching)

    var ringing = Rig(usable: true)
    ringing.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 1_000))
    ringing.send(.ringCancelled(id: Self.ringId))
    #expect(ringing.phase == .ringing)
  }

  /// A ring answered without keys, or with them and waiting for its offer.
  private static func answered(usable: Bool) -> Rig {
    var rig = Rig(usable: usable)
    rig.send(wake(ringId))
    rig.send(.answerTapped)
    return rig
  }

  @Test(
    "an Answer is taken by the offer of a ring it was given to, and any other rings and asks",
    arguments: [
      (ringId, false, true), (otherRingId, true, false), (otherRingId, false, false),
      (nil, false, false),
    ] as [(String?, Bool, Bool)], [true, false])
  func whoseAnswer(offer: (ring: String?, pushedSince: Bool, takes: Bool), fetching: Bool) {
    var rig = Self.answered(usable: fetching)
    #expect(rig.phase == (fetching ? .fetching : .unlocking))
    if offer.pushedSince { rig.send(Self.wake(Self.otherRingId)) }

    var fx = rig.send(Self.ringOffer(offer.ring))
    fx += rig.send(.pinSucceeded)

    #expect(rig.phase == (offer.takes ? .accepting : .ringing))
    #expect(fx.contains(.systemCallReplaced) == !offer.takes)
    #expect((Self.token(of: fx) != nil) == offer.takes)
    if !offer.takes {
      // Its own Answer, which asks for the PIN where the app has no keys
      rig.send(.accept(media: [.audio]))
      if !fetching { rig.send(.pinSucceeded) }
      #expect(rig.phase == .accepting)
    }
  }

  @Test(
    "once no caller the Answer was given to still calls, it is withdrawn and the ring goes on",
    arguments: [
      CallEvent.ringCancelled(id: ringId), .ringRead(id: ringId),
    ], [true, false])
  func answerWithdrawn(givenUp: CallEvent, fetching: Bool) {
    var rig = Self.answered(usable: fetching)
    rig.send(Self.wake(Self.otherRingId))

    let fx = rig.send(givenUp)

    #expect(rig.phase == .pendingUnlock)
    #expect(!rig.machine.wantsRoute)
    #expect(fx.contains(.systemCallReplaced))
    #expect(rig.machine.ringIsFor(Self.otherRingId))
    rig.send(.answerTapped)
    #expect(rig.machine.wantsRoute)
    if !fetching { rig.send(.pinSucceeded) }
    rig.send(Self.ringOffer(Self.otherRingId))
    #expect(rig.phase == .accepting)
  }

  @Test("a call placed again after the answered one was given up rings on its own deadline")
  func calledAgainWhileFetching() {
    var rig = Self.answered(usable: true)
    rig.send(.ringCancelled(id: Self.ringId), advance: 2_000)

    let fx = rig.send(Self.wake(Self.otherRingId), advance: 3_000)

    #expect(rig.phase == .pendingUnlock)
    #expect(fx.contains(.systemCallReplaced))
    #expect(fx.contains(.cancelTimer(.fetching)))
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 40_000)))
    let over = rig.send(.timerFired(.ringDeadline), advance: 40_000)
    #expect(rig.machine.state.outcome == .missed)
    #expect(over.contains(where: Self.isNotice))
  }

  @Test("when the answered fetch ends with nothing, who called since rings on for an Answer")
  func fetchRunsOutBesideAnother() {
    var rig = Self.answered(usable: true)
    rig.send(Self.wake(Self.otherRingId), advance: 5_000)

    let fx = rig.send(.timerFired(.fetching), advance: 10_000)

    #expect(rig.phase == .pendingUnlock)
    #expect(fx.contains(.systemCallReplaced))
    #expect(fx.contains(.ringFinished(id: Self.ringId)))
    #expect(!fx.contains(.ringFinished(id: Self.otherRingId)))
    #expect(fx.filter(Self.isNotice).count == 1)
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 30_000)))
    #expect(rig.machine.ringIsFor(Self.otherRingId))
    #expect(!rig.machine.ringIsFor(Self.ringId))
    // The offer of the call given up, read late, is not told a second time
    #expect(!rig.send(Self.ringOffer(Self.ringId, ageMs: 16_000)).contains(where: Self.isNotice))
    #expect(rig.phase == .pendingUnlock)
    rig.send(.answerTapped)
    #expect(rig.phase == .fetching)
  }

  @Test(
    "hanging up an answered ring declines who was answered, and who called since rings on",
    arguments: [true, false])
  func declineBesideAnother(fetching: Bool) {
    var rig = Self.answered(usable: fetching)
    rig.send(Self.wake(Self.otherRingId), advance: 5_000)

    let fx = rig.send(.hangUp)

    #expect(rig.phase == .pendingUnlock)
    #expect(fx.contains(.systemCallReplaced))
    #expect(fx.contains(.ringFinished(id: Self.ringId)))
    #expect(!fx.contains(.ringFinished(id: Self.otherRingId)))
    #expect(rig.machine.outcome(ringID: Self.ringId, now: rig.now)?.outcome == .declined)
    #expect(rig.machine.outcome(ringID: Self.otherRingId, now: rig.now)?.outcome != .declined)
    // Unanswered, so the next decline takes all of it
    rig.send(.decline)
    #expect(rig.phase == .ended)
    #expect(rig.machine.outcome(ringID: Self.otherRingId, now: rig.now)?.outcome == .declined)
  }

  @Test(
    "a declined caller keeps that outcome however the ring that goes on ends",
    arguments: [CallEvent.timerFired(.ringDeadline), .ringTaken, .ringCancelled(id: ringId)])
  func declinedKeepsItsOutcome(then: CallEvent) {
    var rig = Self.answered(usable: true)
    rig.send(Self.wake(Self.otherRingId))
    rig.send(.hangUp)

    rig.send(then, advance: 40_000)

    #expect(rig.machine.outcome(ringID: Self.ringId, now: rig.now)?.outcome == .declined)
    #expect(rig.machine.outcome(ringID: Self.otherRingId, now: rig.now)?.outcome != .declined)
    // Its group call takes nothing of a ring that goes on for another
    #expect(!rig.machine.ringIsFor(Self.ringId))
  }

  @Test("a group call still takes the answered ring its caller gave up while it is fetched")
  func cancelledRingIsStillTaken() {
    var rig = Self.answered(usable: true)
    rig.send(.ringCancelled(id: Self.ringId))

    #expect(rig.machine.ringIsFor(Self.ringId))
    #expect(rig.machine.wantsRoute)
  }

  @Test("a lock before the answered call is read puts the ring back to waiting for its Answer")
  func lockWhileFetching() {
    var rig = Self.answered(usable: true)

    let fx = rig.send(.sessionUsable(false), advance: 5_000)

    #expect(rig.phase == .pendingUnlock)
    #expect(!rig.machine.wantsRoute)
    #expect(fx.contains(.systemCallReplaced))
    #expect(fx.contains(.cancelTimer(.fetching)))
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 35_000)))
    rig.send(.answerTapped)
    #expect(rig.phase == .unlocking)
  }

  @Test("a lock does not ring again for a caller who gave up while the call was fetched")
  func lockAfterTheCallerGaveUp() {
    var rig = Self.answered(usable: true)
    rig.send(.ringCancelled(id: Self.ringId))

    let fx = rig.send(.sessionUsable(false))

    #expect(rig.phase == .ended)
    // The alert of the cancel is the notice
    #expect(!fx.contains(where: Self.isNotice))
  }

  @Test("a second push for a waiting ring keeps it until both are cancelled")
  func twoPushesOneRing() {
    var rig = Rig(usable: false)
    let other = "b0b1b2b3b4b5b6b7"
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.ringWake(deadlineMs: 40_000, id: other))

    rig.send(.ringCancelled(id: Self.ringId))
    #expect(rig.phase == .pendingUnlock)

    let fx = rig.send(.ringCancelled(id: other))
    #expect(rig.phase == .ended)
    #expect(fx.contains(.ringFinished(id: other)))
  }

  @Test(
    "a ring no offer came for lasts until the last push behind it would stop, less the cancelled ones",
    arguments: [(nil, 40_000), (0, 40_000), (1, 10_000)] as [(Int?, Int64)])
  func lastPushSetsTheDeadline(cancelled: Int?, leftMs: Int64) {
    var rig = Rig(usable: false)
    let ids = [Self.ringId, "b0b1b2b3b4b5b6b7"]
    rig.send(.ringWake(deadlineMs: 40_000, id: ids[0]))
    var fx = rig.send(.ringWake(deadlineMs: 40_000, id: ids[1]), advance: 30_000)
    if let cancelled { fx += rig.send(.ringCancelled(id: ids[cancelled])) }

    let deadlines = fx.compactMap { effect -> Int64? in
      if case .startTimer(.ringDeadline, let ms) = effect { ms } else { nil }
    }
    #expect(deadlines.last == leftMs)
    #expect(rig.phase == .pendingUnlock)
  }

  @Test(
    "an old offer closes the push that came for it, and an answered ring goes on for the newer call",
    arguments: [true, false])
  func oldOfferBesideANewerPush(oldCallRang: Bool) {
    var rig = Rig(usable: false)
    if oldCallRang { rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId)) }
    let second = "b0b1b2b3b4b5b6b7"
    rig.send(.ringWake(deadlineMs: 40_000, id: second), advance: 35_000)
    rig.send(.answerTapped)
    rig.send(.sessionUsable(true), advance: 24_500)
    rig.send(.pinSucceeded)

    let old = rig.send(Self.ringOffer(Self.ringId, ageMs: 60_500), advance: 500)
    #expect(rig.phase == .fetching)
    #expect(old.contains { Self.isFile($0, .missed) })
    #expect(old.contains(.ringFinished(id: Self.ringId)) == oldCallRang)

    rig.send(Self.ringOffer(second, call: 1, peer: Self.bob, ageMs: 25_500))
    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.peer == Self.bob)
  }

  @Test("a call read after an old offer ended the ring rings, whenever it was made")
  func callAfterAnOldOffer() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.answerTapped)
    rig.send(.sessionUsable(true), advance: 60_000)
    rig.send(.pinSucceeded)
    rig.send(Self.ringOffer(Self.ringId, ageMs: 61_000))
    #expect(rig.phase == .ended)

    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 1_000))
    #expect(rig.phase == .ringing)
  }

  @Test("an offer of a cancelled ring is filed missed while the redial's live offer still rings")
  func redialAfterCancel() {
    var rig = Rig(usable: false)
    rig.send(.ringCancelled(id: Self.ringId), advance: 1_000)
    let second = "b0b1b2b3b4b5b6b7"
    rig.send(.ringWake(deadlineMs: 40_000, id: second), advance: 4_000)
    rig.send(.answerTapped)
    rig.send(.sessionUsable(true))
    rig.send(.pinSucceeded)
    #expect(rig.phase == .fetching)

    var fx = rig.send(Self.ringOffer(Self.ringId, ageMs: 6_000), advance: 1_000)
    #expect(rig.phase == .fetching)
    #expect(fx.contains { if case .file(let r) = $0 { r.outcome == .missed } else { false } })

    fx = rig.send(Self.ringOffer(second, call: 1, ageMs: 1_000))
    #expect(rig.phase == .accepting)
  }

  @Test("every way a push ring ends records its id once")
  func endedRingIsRecorded() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    let fx = rig.send(.timerFired(.ringDeadline), advance: 40_000)
    #expect(fx.filter { $0 == .ringFinished(id: Self.ringId) }.count == 1)
  }

  @Test("answering a generic ring needs the PIN, then drains and rings the first fresh offer")
  func genericAnswerFlow() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    var fx = rig.send(.answerTapped)
    #expect(rig.phase == .unlocking)
    #expect(fx.contains(.requestPin))

    rig.send(.sessionUsable(true))
    fx = rig.send(.pinSucceeded)
    #expect(rig.phase == .fetching)
    #expect(fx.contains(.drain))
    #expect(fx.contains(.startTimer(.fetching, afterMs: 15_000)))

    fx = rig.send(Self.ringOffer(Self.ringId, ageMs: 3_000))
    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.isNamed)

    // A second fresh offer from someone else is call waiting.
    rig.send(
      .offerReceived(
        peer: Self.bob, signal: Self.offer("00000000-0000-4000-8000-000000000555"), ageMs: 100))
    #expect(rig.machine.state.waiting?.peer == Self.bob)
  }

  @Test(
    "the Answer of a ring that waits for its offer or the PIN ends a group ring beside it",
    arguments: [true, false])
  func answerMissesGroupRings(usable: Bool) {
    var push = Rig(usable: usable)
    push.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    let tapped = push.send(.answerTapped)
    #expect(tapped.contains(.missGroupRings))

    // A ring with a name is answered at once, and one with no name only through the PIN
    var named = Rig(usable: true)
    named.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
    if !usable { named.send(.sessionUsable(false)) }
    let accepted = named.send(.accept(media: [.audio]))
    let endsGroupRing = accepted.contains(.missGroupRings)
    #expect(endsGroupRing != usable)
  }

  @Test("a ring that ran out says whether the person had answered it", arguments: [true, false])
  func ranOutAnswered(answered: Bool) {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    if answered {
      rig.send(.answerTapped)
      rig.send(.sessionUsable(true))
      rig.send(.pinSucceeded)
      rig.send(.timerFired(.fetching), advance: 30_000)
    } else {
      rig.send(.timerFired(.ringDeadline), advance: 40_000)
    }

    let over = rig.machine.outcome(ringID: Self.ringId, now: rig.now)
    #expect(over == RingOutcome(outcome: .missed, answered: answered))
  }

  @Test("a PIN that Answer asked for answers the call with audio, from a held offer")
  func pinFromAnswerAnswers() {
    var rig = Rig(usable: true)
    rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer(Self.ids[0], media: [.audio, .video]), ageMs: 0))
    rig.send(.sessionUsable(false))
    #expect(rig.phase == .pendingUnlock)
    let asked = rig.send(.accept(media: [.audio]))
    #expect(rig.phase == .unlocking)
    #expect(asked.contains(.requestPin))

    rig.send(.sessionUsable(true))
    let fx = rig.send(.pinSucceeded)
    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.isNamed)
    #expect(Self.token(of: fx) != nil)
  }

  @Test("a PIN that Answer asked for answers the call once the fetched offer arrives")
  func pinFromAnswerAnswersAfterFetch() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.accept(media: [.audio]))
    rig.send(.sessionUsable(true))
    rig.send(.pinSucceeded)
    #expect(rig.phase == .fetching)
    let fx = rig.send(Self.ringOffer(Self.ringId, ageMs: 1_000))
    #expect(rig.phase == .accepting)
    #expect(Self.token(of: fx) != nil)
  }

  @Test("the PIN has until the caller gives up once the app is in front, and only after an Answer")
  func timeForThePin() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    #expect(rig.send(.appInFront).isEmpty)
    rig.send(.answerTapped, advance: 10_000)
    #expect(
      rig.send(.appInFront, advance: 2_000) == [.startTimer(.ringDeadline, afterMs: 48_000)])
    #expect(rig.send(.appInFront, advance: 5_000).isEmpty)

    // The push of another call has a caller of its own
    #expect(
      rig.send(.ringWake(deadlineMs: 40_000, id: "b0b1b2b3b4b5b6b7"), advance: 5_000)
        == [.startTimer(.ringDeadline, afterMs: 60_000)])

    let fx = rig.send(.timerFired(.ringDeadline), advance: 60_000)
    #expect(rig.phase == .ended)
    #expect(fx.contains { if case .notifyMissed = $0 { true } else { false } })
  }

  @Test(
    "a call its caller still rings for is taken after the PIN of an Answer, and never rings that late",
    arguments: [(true, 47_000, .accepting), (true, 57_000, .ended), (false, 47_000, .ended)]
      as [(Bool, Int64, CallPhase)])
  func callReadLate(answered: Bool, readAfterMs: Int64, phase: CallPhase) {
    var rig = Rig(usable: !answered)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    if answered {
      rig.send(.answerTapped)
      rig.send(.appInFront)
    }
    rig.send(.pinSucceeded, advance: readAfterMs)

    // The push came 3 s after its offer
    rig.send(Self.ringOffer(Self.ringId, ageMs: readAfterMs + 3_000))

    #expect(rig.phase == phase)
  }

  @Test("Answer takes the offer a ring kept over a lock, and a second caller waits behind it")
  func ringThatKeptItsOffer() {
    var rig = Rig(usable: true)
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
    rig.send(.sessionUsable(false))
    rig.send(.sessionUsable(true))
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 0))
    #expect(rig.machine.state.callID == Self.ids[0])
    #expect(rig.machine.state.waiting?.callID == Self.ids[1])

    let fx = rig.send(.answerTapped)

    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.isNamed)
    #expect(Self.token(of: fx) != nil)
  }

  @Test("the answer given before the PIN takes a video call without our camera")
  func cameraOfALockedAnswer() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.accept(media: [.audio]))
    rig.send(.pinSucceeded)
    let asked = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer(Self.ids[0], media: [.audio, .video]), ageMs: 3_000,
        ringID: Self.ringId))
    let fx = rig.send(.grantReceived(token: Self.token(of: asked) ?? 0, grant: Self.grant))
    let cameras = fx.compactMap {
      if case .createAnswer(_, _, _, _, let cameraEnabled, _) = $0 { cameraEnabled } else { nil }
    }
    #expect(cameras == [false])
  }

  @Test("unlocking the phone before the PIN leaves the answer standing")
  func phoneUnlockedBeforeThePin() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.accept(media: [.audio]))
    rig.send(.sessionUsable(false))
    rig.send(.sessionUsable(true))
    rig.send(.pinSucceeded)
    rig.send(Self.ringOffer(Self.ringId, ageMs: 1_000))
    #expect(rig.phase == .accepting)
  }

  @Test(
    "an answered ring waits longer for the connection over Tor, and as long as ever for its call",
    arguments: [(false, 15_000), (true, 30_000)] as [(Bool, Int64)])
  func fetchingWaits(overTor: Bool, wait: Int64) {
    var rig = Rig(usable: false)
    rig.machine.dialsOverTor = overTor
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.accept(media: [.audio]))

    #expect(rig.send(.pinSucceeded).contains(.startTimer(.fetching, afterMs: wait)))
    #expect(
      rig.send(.socketAuthenticated).contains(.startTimer(.fetching, afterMs: 15_000)))
  }

  @Test("CallKit's Answer on a named ring accepts with audio only")
  func systemAnswerOnNamedRing() {
    var rig = Rig(usable: true)
    rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer(Self.ids[0], media: [.audio, .video]), ageMs: 0))
    let fx = rig.send(.accept(media: [.audio]))
    #expect(rig.phase == .accepting)
    #expect(Self.token(of: fx) != nil)
  }

  @Test("CallKit's Answer on an unnamed ring with a usable session answers it")
  func systemAnswerOnUnnamedRing() {
    var rig = Rig(usable: false)
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
    rig.send(.sessionUsable(true))
    #expect(rig.phase == .ringing)
    #expect(!rig.machine.state.isNamed)
    let fx = rig.send(.accept(media: [.audio]))
    #expect(rig.phase == .accepting)
    #expect(Self.token(of: fx) != nil)
  }

  @Test("CallKit's Answer on a pending ring with a usable session answers the fetched offer")
  func systemAnswerOnPendingRing() {
    var rig = Rig(usable: true)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.accept(media: [.audio]))
    #expect(rig.phase == .fetching)
    let fx = rig.send(Self.ringOffer(Self.ringId, ageMs: 1_000))
    #expect(rig.phase == .accepting)
    #expect(Self.token(of: fx) != nil)
  }

  @Test("CallKit's Answer answers the call after the PIN")
  func systemAnswerAfterPin() {
    var rig = Rig(usable: true)
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
    rig.send(.sessionUsable(false))
    rig.send(.accept(media: [.audio]))
    rig.send(.sessionUsable(true))
    let fx = rig.send(.pinSucceeded)
    #expect(rig.phase == .accepting)
    #expect(Self.token(of: fx) != nil)
  }

  @Test("answering a generic ring with a usable session skips the PIN")
  func genericAnswerNoPin() {
    var rig = Rig(usable: true)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    let fx = rig.send(.answerTapped)
    #expect(rig.phase == .fetching)
    #expect(fx.contains(.drain))
  }

  @Test("nothing arriving within 15 seconds of the drain ends the call as missed, with a notice")
  func fetchingTimeout() {
    var rig = Rig(usable: true)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.answerTapped)
    let fx = rig.send(.timerFired(.fetching), advance: 15_000)
    #expect(rig.phase == .ended)
    #expect(rig.machine.state.outcome == .missed)
    #expect(fx.filter(Self.isNotice).count == 1)
  }

  @Test("a fresh offer over a live socket continues a generic ring as a named one")
  func offerDuringGenericRing() {
    var rig = Rig(usable: true)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 500))
    #expect(rig.phase == .ringing)
  }

  @Test("the session closing drops a ringing call back to the generic ring and keeps its offer")
  func lockWhileRinging() {
    var rig = Rig(usable: true)
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
    rig.send(.sessionUsable(false))
    #expect(rig.phase == .pendingUnlock)
    rig.send(.answerTapped)
    #expect(rig.phase == .unlocking)
    rig.send(.sessionUsable(true))
    rig.send(.pinSucceeded)
    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.isNamed)
    #expect(rig.machine.state.peer == Self.alice)
  }

  @Test("the local ring deadline follows the push age and clamps")
  func ringDeadline() {
    #expect(CallRingDeadline.ms(pushAgeMs: nil) == 40_000)
    #expect(CallRingDeadline.ms(pushAgeMs: 0) == 50_000)
    #expect(CallRingDeadline.ms(pushAgeMs: 4_000) == 46_000)
    #expect(CallRingDeadline.ms(pushAgeMs: 90_000) == 10_000)
    #expect(CallRingDeadline.ms(pushAgeMs: -5_000) == 50_000)
  }

  // MARK: - Glare

  @Test("simultaneous offers: the lower call id keeps its call and sends nothing")
  func glareWinner() {
    var rig = Rig()
    var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
    fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
    rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
    // Our id is 0...01; theirs is higher.
    fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer("ffffffff-ffff-4fff-8fff-ffffffffffff"), ageMs: 100))
    #expect(rig.phase == .offered)
    #expect(Self.sentSignals(fx).isEmpty)
  }

  @Test("simultaneous offers: the loser ends with glare and answers at once")
  func glareLoser() {
    var rig = Rig()
    var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
    fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
    rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
    let winning = "00000000-0000-4000-8000-000000000000"
    fx = rig.send(
      .offerReceived(peer: Self.alice, signal: Self.offer(winning), ageMs: 100))
    #expect(Self.sentSignals(fx).first?.payload == .end(.glare))
    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.callID == winning)
    #expect(Self.token(of: fx) != nil)
  }

  // MARK: - Call waiting

  @Test(
    "a second offer during a call waits, and its Answer hangs up an answered first one only",
    arguments: [(FirstCall.active, [CallSignal.Payload.end(.hangup)]), (.ringing, [])])
  func callWaiting(first: FirstCall, told: [CallSignal.Payload]) {
    var rig = Rig()
    first.play(&rig)
    let phase = rig.phase
    rig.send(
      .offerReceived(
        peer: Self.bob, signal: Self.offer("00000000-0000-4000-8000-000000000555"), ageMs: 10))
    #expect(rig.machine.state.waiting?.peer == Self.bob)
    #expect(rig.phase == phase)

    // A caller who took the tapped one's place is not answered
    #expect(rig.send(.endAndAnswerWaiting(callID: Self.ids[1])).isEmpty)
    let fx = rig.send(.endAndAnswerWaiting(callID: "00000000-0000-4000-8000-000000000555"))
    #expect(Self.sentSignals(fx).map(\.payload) == told)
    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.peer == Self.bob)
    #expect(Self.token(of: fx) != nil)
    #expect(!fx.contains { Self.isFile($0, .missed) || Self.isNotice($0) })
  }

  @Test("Answer on a waiting call does nothing while a nameless first call only rings")
  func callWaitingBehindANamelessRing() {
    var rig = Rig(usable: false)
    FirstCall.ringing.play(&rig)
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 10))
    #expect(rig.send(.endAndAnswerWaiting(callID: Self.ids[1])).isEmpty)
    #expect(rig.machine.state.waiting?.peer == Self.bob)
  }

  /// The ways a waiting call ends with nobody taking it.
  enum WaitingEnd: CaseIterable {
    case callerGaveUp, deadline

    var event: CallEvent {
      switch self {
      case .callerGaveUp: CallMachineTests.endFromBob(.cancelled)
      case .deadline: .timerFired(.waiting)
      }
    }
  }

  /// What the first call was doing when it ended.
  enum FirstCall: CaseIterable {
    case active, ringing

    func play(_ rig: inout Rig) {
      switch self {
      case .active:
        CallMachineTests.outgoingToConnecting(&rig)
        rig.send(.iceState(.connected))
      case .ringing:
        rig.send(
          .offerReceived(
            peer: CallMachineTests.alice, signal: CallMachineTests.offer(CallMachineTests.ids[0]),
            ageMs: 0))
      }
    }
  }

  @Test(
    "a waiting call rings for the time it has left once the first one ends",
    arguments: FirstCall.allCases)
  func waitingCallRingsNext(first: FirstCall) {
    var rig = Rig()
    first.play(&rig)
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 1_000))
    let fx = rig.send(.hangUp, advance: 9_000)

    #expect(rig.phase == .ringing)
    #expect(rig.machine.state.peer == Self.bob)
    #expect(rig.machine.state.waiting == nil)
    #expect(!fx.contains(where: Self.isNotice))
    let cleared = fx.lastIndex(of: .cancelTimer(.ringDeadline))
    let started = fx.firstIndex(of: .startTimer(.ringDeadline, afterMs: 40_000))
    #expect(cleared != nil && started != nil && cleared! < started!)
    rig.send(.accept(media: [.audio]))
    #expect(rig.phase == .accepting)
  }

  @Test("a waiting call whose time is up is missed as the first one ends")
  func waitingCallTooLate() {
    var rig = Rig()
    FirstCall.active.play(&rig)
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 1_000))
    let fx = rig.send(.hangUp, advance: 49_000)
    #expect(rig.phase == .ended)
    #expect(
      fx.filter(Self.isNotice)
        == [.notifyMissed(media: [.audio], peer: Self.bob, callID: Self.ids[1])])
  }

  @Test("a waiting call goes on waiting when the first peer calls anew")
  func waitingCallOutlivesANewCallOfThePeer() {
    var rig = Rig()
    FirstCall.active.play(&rig)
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 1_000))
    let fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer("00000000-0000-4000-8000-000000000777"), ageMs: 0),
      advance: 9_000)
    #expect(rig.phase == .ringing)
    #expect(rig.machine.state.peer == Self.alice)
    #expect(rig.machine.state.waiting?.peer == Self.bob)
    #expect(
      fx.last { if case .startTimer(.waiting, _) = $0 { true } else { false } }
        == .startTimer(.waiting, afterMs: 40_000))
  }

  @Test("a ring answered at the PIN pad can be answered for as long as its caller rings")
  func answeredRingLastsAsLongAsItsCaller() {
    var rig = Rig(usable: false)
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 1_000))

    let fx = rig.send(.answerTapped, advance: 5_000)

    #expect(rig.phase == .unlocking)
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 54_000)))
  }

  @Test("a second caller answered at the PIN pad lasts as long as that caller rings")
  func answeredWaitingCallLastsAsLongAsItsCaller() {
    var rig = Rig()
    FirstCall.active.play(&rig)
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 1_000))

    #expect(
      rig.send(.answerPending(callID: Self.ids[1]), advance: 5_000)
        == [.startTimer(.waiting, afterMs: 54_000)])

    // The first call ends after the 50 s an unanswered one would have had
    let fx = rig.send(.hangUp, advance: 46_000)
    #expect(rig.phase == .ringing)
    #expect(rig.machine.state.peer == Self.bob)
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 8_000)))
  }

  @Test(
    "a call that takes the place of one still on says so, and glare does not",
    arguments: Replacement.allCases)
  func replacedCall(_ row: Replacement) {
    var rig = Rig()
    if row == .glare {
      rig.send(.start(peer: Self.alice, media: [.audio]))
    } else {
      FirstCall.active.play(&rig)
    }
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 1_000))

    let fx = rig.send(row.event)

    #expect(fx.filter { $0 == .systemCallReplaced }.count == (row == .glare ? 0 : 1))
    #expect(rig.machine.state.peer == (row == .answered || row == .rang ? Self.bob : Self.alice))
  }

  /// The ways a call takes the place of the one that is on, with Bob waiting behind Alice.
  enum Replacement: CaseIterable {
    case answered, rang, lostState, glare

    var event: CallEvent {
      switch self {
      case .answered: .endAndAnswerWaiting(callID: CallMachineTests.ids[1])
      case .rang: .hangUp
      case .lostState:
        .offerReceived(
          peer: CallMachineTests.alice,
          signal: CallMachineTests.offer("00000000-0000-4000-8000-000000000777"), ageMs: 0)
      case .glare:
        .offerReceived(
          peer: CallMachineTests.alice,
          signal: CallMachineTests.offer(CallMachineTests.lowerId), ageMs: 0)
      }
    }
  }

  @Test("an offer during a group call is a missed one: no ring, and nothing goes back")
  func offerDuringAGroupCall() {
    var rig = Rig()
    let fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0, inGroupCall: true))
    #expect(rig.phase == .idle)
    #expect(Self.sentSignals(fx).isEmpty)
    #expect(fx.filter { Self.isFile($0, .missed) }.count == 1)
    #expect(
      fx.filter(Self.isNotice)
        == [.notifyMissed(media: [.audio], peer: Self.alice, callID: Self.ids[0])])
  }

  private static func endFromBob(_ reason: EndReason) -> CallEvent {
    .signalReceived(
      peer: bob, signal: CallSignal(callId: ids[1], seq: 2, payload: .end(reason)))
  }

  @Test(
    "a waiting call nobody took leaves one missed row and one notice, whatever comes after",
    arguments: WaitingEnd.allCases)
  func waitingCallMissed(first: WaitingEnd) {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    var fx = rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 10))
    #expect(fx.contains(.startTimer(.waiting, afterMs: 49_990)))

    fx = rig.send(first.event)
    #expect(rig.machine.state.waiting == nil)
    for later in WaitingEnd.allCases where later != first { fx += rig.send(later.event) }

    #expect(
      fx.filter(Self.isNotice)
        == [.notifyMissed(media: [.audio], peer: Self.bob, callID: Self.ids[1])])
    let rows = fx.compactMap { effect -> CallRecord? in
      if case .file(let record) = effect, record.callID == Self.ids[1] { record } else { nil }
    }
    #expect(rows.map(\.outcome) == [.missed])
  }

  @Test("a waiting call answered on another device leaves no row and no notice")
  func waitingCallAnsweredElsewhere() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 10))
    let fx = rig.send(Self.endFromBob(.elsewhere))
    #expect(rig.machine.state.waiting == nil)
    #expect(!fx.contains { Self.isFile($0, .missed) || Self.isNotice($0) })
  }

  @Test("a call that waits goes on waiting when the first one is taken over by glare")
  func waitingCallOutlivesGlare() {
    var rig = Rig()
    var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
    fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
    rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
    rig.send(.offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 10))

    rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer("00000000-0000-4000-8000-000000000000"), ageMs: 100))

    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.waiting?.peer == Self.bob)
    #expect(rig.send(.timerFired(.waiting)).contains(where: Self.isNotice))
  }

  @Test("declining the waiting call sends nothing and leaves the call alone")
  func declineWaiting() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    rig.send(
      .offerReceived(
        peer: Self.bob, signal: Self.offer("00000000-0000-4000-8000-000000000555"), ageMs: 10))
    let fx = rig.send(.declineWaiting)
    #expect(Self.sentSignals(fx).isEmpty)
    #expect(rig.machine.state.waiting == nil)
    #expect(rig.phase == .active)
  }

  // MARK: - Media

  @Test("ice before the remote description is buffered, and a stale ufrag is dropped")
  func iceBuffering() {
    var rig = Rig()
    var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
    fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
    rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
    let callID = rig.machine.state.callID!
    let candidate = CallCandidate(candidate: "candidate:1", sdpMid: "0", sdpMLineIndex: 0)
    var early = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: callID, seq: 1,
          payload: .ice(ufrag: "Xy7q", candidates: [candidate], complete: false))))
    #expect(early.isEmpty)
    early = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: callID, seq: 2, payload: .answer(rev: 1, media: [.audio], sdp: Self.sdp))))
    #expect(
      early.contains(.addRemoteCandidates(ufrag: "Xy7q", candidates: [candidate], complete: false)))
    let stale = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: callID, seq: 3,
          payload: .ice(ufrag: "other", candidates: [candidate], complete: false))))
    #expect(stale.isEmpty)
  }

  @Test("a redelivered seq is dropped")
  func duplicateSeq() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    let callID = rig.machine.state.callID!
    let candidate = CallCandidate(candidate: "candidate:1", sdpMid: "0", sdpMLineIndex: 0)
    let signal = CallSignal(
      callId: callID, seq: 5, payload: .ice(ufrag: "Xy7q", candidates: [candidate], complete: false)
    )
    #expect(!rig.send(.signalReceived(peer: Self.alice, signal: signal)).isEmpty)
    #expect(rig.send(.signalReceived(peer: Self.alice, signal: signal)).isEmpty)
  }

  @Test("disconnected for three seconds restarts ICE, and three restarts in a minute fail the call")
  func reconnectLimits() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    for _ in 0..<3 {
      var fx = rig.send(.iceState(.disconnected))
      #expect(fx.contains(.startTimer(.disconnected, afterMs: 3_000)))
      fx = rig.send(.timerFired(.disconnected), advance: 3_000)
      #expect(rig.phase == .reconnecting)
      #expect(fx.contains(.startTimer(.reconnecting, afterMs: 30_000)))
      rig.send(.iceState(.connected), advance: 1_000)
      #expect(rig.phase == .active)
    }
    rig.send(.iceState(.failed), advance: 1_000)
    #expect(rig.phase == .ended)
    #expect(rig.machine.state.outcome == .failed)
  }

  @Test("thirty seconds without a connection ends the call as failed and says so")
  func reconnectTimeout() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    rig.send(.iceState(.failed))
    let fx = rig.send(.timerFired(.reconnecting), advance: 30_000)
    #expect(Self.sentSignals(fx).first?.payload == .end(.failed))
    #expect(rig.machine.state.outcome == .failed)
  }

  @Test("a failed relay guard ends the call")
  func statsGuardFails() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    let fx = rig.send(.statsGuard(passed: false))
    #expect(Self.sentSignals(fx).first?.payload == .end(.failed))
    #expect(rig.phase == .ended)
  }

  @Test("the connect timer fails a call that never connects")
  func connectTimeout() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    let fx = rig.send(.timerFired(.connect), advance: 20_000)
    #expect(Self.sentSignals(fx).first?.payload == .end(.failed))
  }

  @Test("the TURN credentials are refreshed, ICE restarts and the old username is released")
  func turnRefresh() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    var fx = rig.send(.timerFired(.turnRefresh), advance: 480_000)
    let token = Self.token(of: fx)!
    let fresh = IceServersGrant(
      servers: [TurnServer(urls: ["turns:t.example:5349"], username: "u2", credential: "c2")],
      ttlSeconds: 600)
    fx = rig.send(.grantReceived(token: token, grant: fresh))
    #expect(fx.contains(.updateTurnServers(fresh)))
    #expect(Self.op(of: fx) != nil)
    #expect(fx.contains(.releaseIceServers(usernames: ["u1"])))
    #expect(fx.contains(.startTimer(.turnRefresh, afterMs: 480_000)))
  }

  @Test("a renegotiate with a newer rev is applied and answered, an older one is dropped")
  func renegotiate() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    let callID = rig.machine.state.callID!
    let applied = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: callID, seq: 7,
          payload: .renegotiate(rev: 2, reason: .iceRestart, media: [.audio], sdp: Self.sdp))))
    let op = Self.op(of: applied)!
    let answer = rig.send(.localDescriptionReady(op: op, sdp: Self.sdp))
    #expect(
      Self.sentSignals(answer).first?.payload == .answer(rev: 2, media: [.audio], sdp: Self.sdp))
    let stale = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: callID, seq: 8,
          payload: .renegotiate(rev: 2, reason: .media, media: [.audio], sdp: Self.sdp))))
    #expect(stale.isEmpty)
    #expect(rig.machine.state.media == [.audio])
    rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: callID, seq: 9,
          payload: .renegotiate(rev: 3, reason: .media, media: [.audio, .video], sdp: Self.sdp))))
    // The peer's camera turned an audio call into a video call, ours stays off
    #expect(rig.machine.state.media == [.audio, .video])
    #expect(rig.machine.state.remoteVideo)
  }

  // MARK: - A restart of ours

  private static func renegotiationOp(_ effects: [CallEffect]) -> Int? {
    for effect in effects {
      if case .createRenegotiation(let op, .iceRestart, _) = effect { return op }
    }
    return nil
  }

  private static func rev(sentBy effects: [CallEffect]) -> Int64? {
    for signal in sentSignals(effects) {
      if case .renegotiate(let rev, _, _, _) = signal.payload { return rev }
    }
    return nil
  }

  private static func fromAlice(_ rig: Rig, seq: Int64, _ payload: CallSignal.Payload) -> CallEvent
  {
    .signalReceived(
      peer: alice,
      signal: CallSignal(callId: rig.machine.state.callID!, seq: seq, payload: payload))
  }

  /// Drives an active call through a network change to a restart that is on its way.
  ///
  /// - Returns: the token of the restart's relay.
  private static func restartSent(_ rig: inout Rig) -> Int {
    outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    let changed = rig.send(.networkChanged)
    return sendToken(
      of: rig.send(.localDescriptionReady(op: renegotiationOp(changed)!, sdp: sdp)))!
  }

  @Test("a network change makes an unanswered restart again, and a late answer is not taken")
  func restartAgainOnNetworkChange() {
    var rig = Rig()
    let first = Self.restartSent(&rig)
    #expect(rig.phase == .reconnecting)
    rig.send(.relayAcked(token: first))

    var fx = rig.send(.networkChanged)
    fx = rig.send(.localDescriptionReady(op: Self.renegotiationOp(fx)!, sdp: Self.sdp))
    #expect(Self.rev(sentBy: fx) == 3)

    fx = rig.send(
      Self.fromAlice(rig, seq: 20, .answer(rev: 2, media: [.audio], sdp: Self.sdp)))
    #expect(fx.isEmpty)
    fx = rig.send(
      Self.fromAlice(rig, seq: 21, .answer(rev: 3, media: [.audio], sdp: Self.sdp)))
    #expect(fx.contains(.applyRemoteAnswer(sdp: Self.sdp)))
  }

  @Test("the candidates of the peer's answer to our restart are taken, and the old ones are not")
  func candidatesAfterAnsweredRestart() {
    var rig = Rig()
    let token = Self.restartSent(&rig)
    rig.send(.relayAcked(token: token))
    rig.send(
      Self.fromAlice(
        rig, seq: 20, .answer(rev: 2, media: [.audio], sdp: "v=0\r\na=ice-ufrag:New2\r\n")))

    let candidate = CallCandidate(candidate: "candidate:1", sdpMid: "0", sdpMLineIndex: 0)
    let fresh = rig.send(
      Self.fromAlice(rig, seq: 21, .ice(ufrag: "New2", candidates: [candidate], complete: false)))
    let stale = rig.send(
      Self.fromAlice(rig, seq: 22, .ice(ufrag: "Xy7q", candidates: [candidate], complete: false)))

    #expect(
      fresh == [.addRemoteCandidates(ufrag: "New2", candidates: [candidate], complete: false)])
    #expect(stale.isEmpty)
  }

  @Test(
    "a new socket makes an unanswered restart again, unless its answer comes with the queue",
    arguments: [true, false])
  func restartAgainOnNewSocket(answered: Bool) {
    var rig = Rig()
    let first = Self.restartSent(&rig)
    rig.send(.relayAcked(token: first))

    let fx = rig.send(.socketAuthenticated)
    #expect(fx.contains(.startTimer(.restartAnswer, afterMs: 2_000)))
    #expect(Self.renegotiationOp(fx) == nil)

    if answered {
      let taken = rig.send(
        Self.fromAlice(rig, seq: 20, .answer(rev: 2, media: [.audio], sdp: Self.sdp)))
      #expect(taken.contains(.cancelTimer(.restartAnswer)))
    }
    let fired = rig.send(.timerFired(.restartAnswer), advance: 2_000)
    #expect((Self.renegotiationOp(fired) == nil) == answered)
  }

  @Test("no second restart is made while one is being made or relayed")
  func oneRestartAtATime() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    let op = Self.renegotiationOp(rig.send(.networkChanged))!
    let events: [CallEvent] = [
      .networkChanged, .socketAuthenticated, .iceState(.failed), .timerFired(.restartAnswer),
    ]
    for event in events { #expect(Self.renegotiationOp(rig.send(event)) == nil) }
    rig.send(.localDescriptionReady(op: op, sdp: Self.sdp))
    for event in events { #expect(Self.renegotiationOp(rig.send(event)) == nil) }
  }

  @Test("a restart that could not be relayed is taken back and made again on the next socket")
  func restartThatDidNotGoOut() {
    var rig = Rig()
    let token = Self.restartSent(&rig)
    var fx = rig.send(.relayFailed(token: token, failure: .unavailable, mayBeQueued: true))
    #expect(fx == [.rollbackLocalDescription])
    #expect(rig.phase == .reconnecting)

    // With nothing of ours pending, a restart of the peer's is answered, by the caller too
    fx = rig.send(
      Self.fromAlice(
        rig, seq: 20,
        .renegotiate(rev: 2, reason: .iceRestart, media: [.audio], sdp: Self.sdp)))
    #expect(Self.op(of: fx) != nil)

    #expect(Self.renegotiationOp(rig.send(.socketAuthenticated)) != nil)
  }

  @Test("ICE that fails after an answered restart restarts again until the time to reconnect is up")
  func failedAfterRestart() {
    var rig = Rig()
    _ = Self.restartSent(&rig)
    rig.send(Self.fromAlice(rig, seq: 20, .answer(rev: 2, media: [.audio], sdp: Self.sdp)))

    #expect(Self.renegotiationOp(rig.send(.iceState(.failed))) != nil)
    #expect(rig.phase == .reconnecting)

    rig.send(.timerFired(.reconnecting), advance: 30_000)
    #expect(rig.machine.state.outcome == .failed)
  }

  @Test(
    "a restart of the peer's that meets ours still being made wins only against the callee",
    arguments: [true, false])
  func restartsMeet(outgoing: Bool) {
    var rig = Rig()
    if outgoing {
      Self.outgoingToConnecting(&rig)
    } else {
      _ = Self.incomingToAnswerSent(&rig)
    }
    rig.send(.iceState(.connected))
    let ours = Self.renegotiationOp(rig.send(.networkChanged))!

    let fx = rig.send(
      Self.fromAlice(
        rig, seq: 20,
        .renegotiate(rev: 2, reason: .iceRestart, media: [.audio], sdp: Self.sdp)))
    let sent = rig.send(.localDescriptionReady(op: ours, sdp: Self.sdp))

    if outgoing {
      #expect(fx.isEmpty)
      #expect(Self.rev(sentBy: sent) == 2)
    } else {
      #expect(fx.first == .rollbackLocalDescription)
      #expect(sent.isEmpty)
      let answered = rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
      #expect(Self.renegotiationOp(answered) != nil)
    }
  }

  @Test("a call to a second peer is refused while one is going on")
  func oneCallAtATime() {
    var rig = Rig()
    rig.send(.start(peer: Self.alice, media: [.audio]))
    let fx = rig.send(.start(peer: Self.bob, media: [.audio]))
    #expect(fx.isEmpty)
    #expect(rig.machine.state.peer == Self.alice)
  }

  // MARK: - Review fixes

  private static func isFile(_ effect: CallEffect, _ outcome: CallOutcome) -> Bool {
    if case .file(let record) = effect { record.outcome == outcome } else { false }
  }

  @Test("a call that ends after the lock is filed at the next usable session")
  func endedAfterLockIsFiledLater() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    rig.send(.sessionUsable(false))
    #expect(!rig.machine.state.isNamed)

    let ended = rig.send(.hangUp, advance: 5_000)
    #expect(!ended.contains { if case .file = $0 { true } else { false } })
    #expect(!ended.contains { if case .markSeen = $0 { true } else { false } })

    let reopened = rig.send(.sessionUsable(true))
    #expect(reopened.contains { Self.isFile($0, .answered) })
    #expect(reopened.contains(.markSeen(callID: Self.ids[0], ended: true)))
  }

  @Test("a call that begins files an in-progress row, which its end replaces")
  func inProgressRow() {
    var rig = Rig()
    let started = rig.send(.start(peer: Self.alice, media: [.audio]))
    #expect(started.contains { Self.isFile($0, .inProgress) })
    let ended = rig.send(.hangUp, advance: 1_000)
    #expect(ended.contains { Self.isFile($0, .cancelled) })
  }

  @Test("a failed TURN refresh is asked again after a pause and when the socket is back, once")
  func turnRefreshRetry() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    var fx = rig.send(.timerFired(.turnRefresh), advance: 480_000)
    let token = Self.token(of: fx)!

    fx = rig.send(.grantRefused(token: token, failure: .unavailable))
    #expect(fx.contains(.startTimer(.turnRefresh, afterMs: CallConstants.turnRefreshRetryMs)))

    // The socket coming back asks at once and cancels the pause
    fx = rig.send(.socketAuthenticated)
    #expect(Self.token(of: fx) != nil)
    #expect(fx.contains(.cancelTimer(.turnRefresh)))

    // A second trigger while that request is out asks for nothing more
    fx = rig.send(.timerFired(.turnRefresh))
    #expect(Self.token(of: fx) == nil)
  }

  @Test("an engine that refuses the refreshed servers makes the refresh be retried")
  func turnServersRejected() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    let fx = rig.send(.turnServersRejected)
    #expect(fx.contains(.startTimer(.turnRefresh, afterMs: CallConstants.turnRefreshRetryMs)))
  }

  @Test("an ICE restart without a reconnecting phase checks the relay again once connected")
  func guardAfterRefreshRestart() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    var fx = rig.send(.timerFired(.turnRefresh), advance: 480_000)
    let token = Self.token(of: fx)!
    rig.send(.grantReceived(token: token, grant: Self.grant))
    fx = rig.send(.iceState(.connected))
    #expect(fx.contains(.runStatsGuard))
    fx = rig.send(.iceState(.connected))
    #expect(!fx.contains(.runStatsGuard))
  }

  @Test("a stale offer ends the ring its push woke at once, announced once")
  func staleOfferEndsTheGenericRing() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.sessionUsable(true), advance: 55_000)
    rig.send(.answerTapped)
    #expect(rig.phase == .fetching)

    let fx = rig.send(Self.ringOffer(Self.ringId, ageMs: 60_000))
    #expect(rig.phase == .ended)
    #expect(fx.filter(Self.isNotice).count == 1)
    #expect(fx.filter { Self.isFile($0, .missed) }.count == 1)
  }

  @Test("a spam offer ends the push-woken ring without a second notification")
  func spamOfferEndsTheGenericRing() {
    var rig = Rig()
    for index in 0..<3 {
      let id = "00000000-0000-4000-8000-00000000010\(index)"
      rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(id), ageMs: 0), advance: 100)
      rig.send(.decline)
    }
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    let fx = rig.send(
      .offerReceived(
        peer: Self.alice, signal: Self.offer("00000000-0000-4000-8000-000000000200"), ageMs: 0,
        ringID: Self.ringId))
    #expect(rig.phase == .ended)
    #expect(!fx.contains(where: Self.isNotice))
  }

  @Test("turning the camera on in an audio call renegotiates, and starts it once answered")
  func videoUpgrade() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    var fx = rig.send(.cameraToggled(true))
    guard
      let op = fx.compactMap({ effect -> Int? in
        if case .createRenegotiation(let op, .media, let media) = effect, media.contains(.video) {
          op
        } else {
          nil
        }
      }).first
    else {
      Issue.record("no media renegotiation")
      return
    }
    #expect(!fx.contains(.setCameraEnabled(true)))

    fx = rig.send(.localDescriptionReady(op: op, sdp: Self.sdp))
    #expect(
      Self.sentSignals(fx).first.map {
        if case .renegotiate(2, .media, _, _) = $0.payload { true } else { false }
      } == true)

    fx = rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: rig.machine.state.callID!, seq: 9,
          payload: .answer(rev: 2, media: [.audio, .video], sdp: Self.sdp))))
    #expect(fx.contains(.setCameraEnabled(true)))
  }

  @Test("the presentation turns generic when the session closes and named again when it opens")
  func presentationFollowsTheSession() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    #expect(rig.machine.state.isNamed)
    rig.send(.sessionUsable(false))
    #expect(!rig.machine.state.isNamed)
    rig.send(.sessionUsable(true))
    #expect(rig.machine.state.isNamed)
  }

  @Test("a stale offer leaves a generic ring that holds an offer alone, announced once")
  func staleOfferBesideAHeldOne() {
    var rig = Rig(usable: false)
    rig.send(.offerReceived(peer: Self.alice, signal: Self.offer(Self.ids[0]), ageMs: 0))
    #expect(rig.phase == .ringing)
    #expect(!rig.machine.state.isNamed)

    let fx = rig.send(
      .offerReceived(peer: Self.bob, signal: Self.offer(Self.ids[1]), ageMs: 60_000))
    #expect(rig.phase == .ringing)
    #expect(fx.filter(Self.isNotice).count == 1)
  }

  @Test(
    "the ended call of an answered push ring keeps its peer, and names it until the session closes"
  )
  func endedKeepsThePeer() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringId))
    rig.send(.answerTapped)
    rig.send(.sessionUsable(true))
    rig.send(.pinSucceeded)
    rig.send(Self.ringOffer(Self.ringId, ageMs: 3_000))
    #expect(rig.phase == .accepting)

    rig.send(.hangUp)
    #expect(rig.machine.state.isNamed)
    rig.send(.sessionUsable(false))

    #expect(rig.phase == .ended)
    #expect(rig.machine.state.peer == Self.alice)
    #expect(!rig.machine.state.isNamed)
  }

  // MARK: - Screen share

  private static func screenShare(_ seq: Int64, _ sharing: Bool) -> CallEvent {
    .signalReceived(
      peer: alice,
      signal: CallSignal(callId: ids[0], seq: seq, payload: .screenShare(sharing: sharing)))
  }

  @Test("the peer's screen share shows while it says so, and a repeated seq changes nothing")
  func peerScreenShare() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)

    rig.send(Self.screenShare(2, true))
    #expect(rig.machine.state.remoteScreenSharing)

    rig.send(Self.screenShare(2, false))
    #expect(rig.machine.state.remoteScreenSharing)

    rig.send(Self.screenShare(3, false))
    #expect(!rig.machine.state.remoteScreenSharing)
  }

  @Test("a screen share that arrives after a newer one is dropped")
  func screenShareOutOfOrder() {
    var rig = Rig()
    Self.outgoingToConnecting(&rig)

    rig.send(Self.screenShare(5, false))
    rig.send(Self.screenShare(4, true))
    #expect(!rig.machine.state.remoteScreenSharing)
  }

  @Test("a screen share before the call is engaged changes nothing")
  func screenShareBeforeEngaged() {
    var rig = Rig()
    var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
    fx = rig.send(.grantReceived(token: Self.token(of: fx)!, grant: Self.grant))
    rig.send(.localDescriptionReady(op: Self.op(of: fx)!, sdp: Self.sdp))
    #expect(rig.phase == .offered)

    rig.send(Self.screenShare(2, true))

    #expect(!rig.machine.state.remoteScreenSharing)
  }
}
