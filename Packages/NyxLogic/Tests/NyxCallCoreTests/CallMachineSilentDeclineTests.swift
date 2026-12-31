import NyxCallProtocol
import NyxDomain
import Testing

@testable import NyxCallCore

/// Until its answer has gone out an incoming call sends its caller nothing, so a Decline looks as
/// a ring that ran out does (`docs/protocols/calls.md`, "State machine").
struct CallMachineSilentDeclineTests {
  typealias Rig = CallMachineTests.Rig

  private static let alice = CallMachineTests.alice
  private static let bob = CallMachineTests.bob
  private static let ringID = CallMachineTests.ringId
  /// Below and above the first id our machine mints, so theirs wins or loses a glare.
  private static let lower = "00000000-0000-4000-8000-000000000000"
  private static let higher = "ffffffff-ffff-4fff-8fff-ffffffffffff"

  private static func ring(
    _ rig: inout Rig, call: String = lower, from peer: CallPeer = alice, ageMs: Int64 = 0,
    ringID: String? = nil
  ) -> [CallEffect] {
    rig.send(
      .offerReceived(
        peer: peer, signal: CallMachineTests.offer(call), ageMs: ageMs, ringID: ringID))
  }

  private static func candidate(_ name: String) -> CallCandidate {
    CallCandidate(candidate: "candidate:\(name)", sdpMid: "0", sdpMLineIndex: 0)
  }

  private static func ice(
    _ rig: inout Rig, _ name: String, seq: Int64, call: String = lower, from peer: CallPeer = alice
  ) -> [CallEffect] {
    let payload = CallSignal.Payload.ice(
      ufrag: "Xy7q", candidates: [candidate(name)], complete: false)
    return rig.send(
      .signalReceived(peer: peer, signal: CallSignal(callId: call, seq: seq, payload: payload)))
  }

  private static func end(_ rig: inout Rig, _ reason: EndReason, seq: Int64 = 9) -> [CallEffect] {
    rig.send(
      .signalReceived(
        peer: alice, signal: CallSignal(callId: lower, seq: seq, payload: .end(reason))))
  }

  private static func added(_ effects: [CallEffect]) -> [CallCandidate] {
    effects.flatMap { effect -> [CallCandidate] in
      guard case .addRemoteCandidates(_, let candidates, _) = effect else { return [] }
      return candidates
    }
  }

  private static func isKeptTimer(_ effect: CallEffect) -> Bool {
    if case .startTimer(.keptOffer, _) = effect { true } else { false }
  }

  /// Accepts the ringing call as far as `upTo`.
  private static func answer(_ rig: inout Rig, upTo step: AnswerStep) -> [CallEffect] {
    var fx = rig.send(.accept(media: [.audio]))
    guard step != .grantAsked else { return fx }
    let token = CallMachineTests.token(of: fx)!
    fx += rig.send(.grantReceived(token: token, grant: CallMachineTests.grant))
    guard step != .answerBeingMade else { return fx }
    let op = CallMachineTests.op(of: fx)!
    return fx + rig.send(.localDescriptionReady(op: op, sdp: CallMachineTests.sdp))
  }

  enum AnswerStep {
    case grantAsked, answerBeingMade, answerSent
  }

  struct Unanswered: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var outcome = CallOutcome.declined
    let steps: @Sendable (inout Rig) -> [CallEffect]
  }

  static let unanswered = [
    Unanswered(testDescription: "the ring runs out", outcome: .missed) { rig in
      rig.send(.timerFired(.ringDeadline), advance: 50_000)
    },
    Unanswered(testDescription: "Decline") { rig in rig.send(.decline) },
    Unanswered(testDescription: "the system's end of the call") { rig in rig.send(.hangUp) },
    Unanswered(testDescription: "Decline on a locked phone") { rig in
      rig.send(.sessionUsable(false)) + rig.send(.decline)
    },
    Unanswered(testDescription: "Decline before the grant") { rig in
      answer(&rig, upTo: .grantAsked) + rig.send(.decline)
    },
    Unanswered(testDescription: "hang-up before the grant") { rig in
      answer(&rig, upTo: .grantAsked) + rig.send(.hangUp)
    },
    Unanswered(testDescription: "hang-up while the answer is made") { rig in
      answer(&rig, upTo: .answerBeingMade) + rig.send(.hangUp)
    },
    Unanswered(testDescription: "the system takes a call being answered") { rig in
      answer(&rig, upTo: .answerBeingMade) + rig.send(.systemEnded)
    },
    Unanswered(testDescription: "candidates of this phone are ready before its answer") { rig in
      answer(&rig, upTo: .answerBeingMade)
        + rig.send(
          .localCandidates(ufrag: "Xy7q", candidates: [candidate("mine")], complete: false))
        + rig.send(.hangUp)
    },
    Unanswered(testDescription: "a media check fails before the answer", outcome: .failed) { rig in
      answer(&rig, upTo: .answerBeingMade) + rig.send(.statsGuard(passed: false))
    },
  ]

  @Test(
    "an incoming call that ends before its answer went out sends its caller nothing",
    arguments: unanswered)
  func nothingBeforeTheAnswer(row: Unanswered) {
    var rig = Rig()
    _ = Self.ring(&rig)

    let fx = row.steps(&rig)

    #expect(rig.phase == .ended)
    #expect(rig.machine.state.outcome == row.outcome)
    #expect(CallMachineTests.sentSignals(fx).isEmpty)
  }

  @Test(
    "once the relay has the answer, ending the call tells the caller",
    arguments: [CallEvent.hangUp, .systemEnded])
  func toldOnceAnswered(event: CallEvent) {
    var rig = Rig()
    _ = Self.ring(&rig)
    let answered = Self.answer(&rig, upTo: .answerSent)
    rig.send(.relayAcked(token: CallMachineTests.sendToken(of: answered)!))

    let fx = rig.send(event)

    #expect(CallMachineTests.sentSignals(fx).map(\.payload) == [.end(.cancelled)])
  }

  @Test("after a Decline the caller's offer, wake, candidates and end ring and post nothing")
  func quietAfterADecline() {
    var rig = Rig()
    _ = Self.ring(&rig, ringID: Self.ringID)
    rig.send(.decline)

    var fx = Self.ring(&rig, ringID: Self.ringID)
    fx += rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringID))
    fx += Self.ice(&rig, "a", seq: 2)
    fx += Self.end(&rig, .timeout)

    #expect(rig.phase == .ended)
    #expect(rig.machine.state.outcome == .declined)
    #expect(CallMachineTests.sentSignals(fx).isEmpty)
    #expect(!fx.contains(where: CallMachineTests.isNotice))
    #expect(!fx.contains(where: CallMachineTests.isFile(.missed)))
  }

  /// How far the ring had come when the person turned it down.
  enum TurnedDown: CaseIterable {
    case ringing, beingAnswered
  }

  @Test(
    "a call back that crosses a declined ring answers it with all its caller sent, or places ours",
    arguments: TurnedDown.allCases, [lower, higher])
  func calledBack(when: TurnedDown, theirs: String) {
    var rig = Rig()
    _ = Self.ring(&rig, call: theirs)
    _ = Self.ice(&rig, "before", seq: 2, call: theirs)
    switch when {
    case .ringing: rig.send(.decline)
    case .beingAnswered:
      _ = Self.answer(&rig, upTo: .answerBeingMade)
      rig.send(.hangUp)
    }
    _ = Self.ice(&rig, "after", seq: 3, call: theirs)

    var fx = rig.send(.start(peer: Self.alice, media: [.audio]), advance: 5_000)

    #expect(rig.phase == (theirs == Self.lower ? .accepting : .preparing))
    #expect(CallMachineTests.sentSignals(fx).isEmpty)
    guard theirs == Self.lower else { return }
    #expect(rig.machine.state.callID == theirs)
    let token = CallMachineTests.token(of: fx)!
    fx = rig.send(.grantReceived(token: token, grant: CallMachineTests.grant))
    #expect(Self.added(fx) == [Self.candidate("before"), Self.candidate("after")])
  }

  @Test("a declined second caller is answered by a call back, and hears nothing before it")
  func calledBackAfterDecliningTheSecond() {
    var rig = Rig()
    CallMachineTests.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    _ = Self.ring(&rig, from: Self.bob)

    var fx = rig.send(.declineWaiting)
    #expect(CallMachineTests.sentSignals(fx).isEmpty)
    #expect(rig.phase == .active)
    rig.send(.hangUp)
    fx = rig.send(.start(peer: Self.bob, media: [.audio]))

    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.callID == Self.lower)
  }

  @Test("candidates that came for a waiting call are applied when it is answered")
  func waitingCandidates() {
    var rig = Rig()
    CallMachineTests.outgoingToConnecting(&rig)
    rig.send(.iceState(.connected))
    _ = Self.ring(&rig, from: Self.bob)
    _ = Self.ice(&rig, "waiting", seq: 2, from: Self.bob)

    var fx = rig.send(.endAndAnswerWaiting(callID: Self.lower))
    let token = CallMachineTests.token(of: fx)!
    fx = rig.send(.grantReceived(token: token, grant: CallMachineTests.grant))

    #expect(Self.added(fx) == [Self.candidate("waiting")])
  }

  @Test("a declined ring's offer is kept for as long as its ring would have run")
  func keptAsLongAsTheRing() {
    var rig = Rig()
    var fx = Self.ring(&rig, ageMs: 1_000)
    #expect(fx.contains(.startTimer(.ringDeadline, afterMs: 49_000)))
    #expect(rig.machine.keptOfferDids.isEmpty)

    fx = rig.send(.decline, advance: 5_000)
    #expect(fx.contains(.startTimer(.keptOffer, afterMs: 44_000)))
    #expect(rig.machine.keptOfferDids == [Self.alice.ourDid])

    // A later call's end leaves the timer running
    fx = Self.ring(&rig, call: Self.higher, from: Self.bob)
    fx += rig.send(.timerFired(.ringDeadline), advance: 10_000)
    #expect(!fx.contains(.cancelTimer(.keptOffer)))
    #expect(rig.machine.keptOfferDids == [Self.alice.ourDid])

    rig.send(.timerFired(.keptOffer), advance: 34_000)
    #expect(rig.machine.keptOfferDids.isEmpty)
  }

  /// What drops a kept offer before its time.
  enum Dropped: CaseIterable {
    case callerEnded, sessionClosed, signedOut
  }

  @Test(
    "a kept offer goes with its caller's end, a closed session and a sign-out",
    arguments: Dropped.allCases)
  func keptOfferDropped(by: Dropped) {
    var rig = Rig()
    _ = Self.ring(&rig)
    rig.send(.decline)

    switch by {
    case .callerEnded: _ = Self.end(&rig, .cancelled)
    case .sessionClosed:
      rig.send(.sessionUsable(false))
      rig.send(.sessionUsable(true))
    case .signedOut: rig.machine.forgetRings()
    }

    #expect(rig.machine.keptOfferDids.isEmpty)
    rig.send(.start(peer: Self.alice, media: [.audio]))
    #expect(rig.phase == .preparing)
  }

  @Test("a ring that ran out keeps no offer, and a declined one read late is kept")
  func whichOffersAreKept() {
    var missed = Rig()
    _ = Self.ring(&missed)
    missed.send(.timerFired(.ringDeadline), advance: 50_000)
    #expect(missed.machine.keptOfferDids.isEmpty)

    var late = Rig(usable: false)
    late.send(.ringWake(deadlineMs: 40_000, id: Self.ringID))
    late.send(.decline)
    late.send(.sessionUsable(true))
    let fx = Self.ring(&late, ageMs: 5_000, ringID: Self.ringID)

    #expect(fx.contains(where: Self.isKeptTimer))
    #expect(late.machine.keptOfferDids == [Self.alice.ourDid])
  }

  private static func peer(_ number: Int) -> CallPeer {
    CallPeer(
      conversationID: "chat\(number)", ourDid: "did:peer:2.Ez6ours\(number)",
      peerDid: "did:peer:2.Ez6peer\(number)", displayName: "Peer \(number)")
  }

  private static func call(_ number: Int) -> String {
    "00000000-0000-4000-8000-00000000000\(number)"
  }

  @Test("every chat keeps its own offer, each for its own time")
  func oneKeptOfferPerChat() {
    var rig = Rig()
    _ = Self.ring(&rig, call: Self.call(1), from: Self.peer(1))
    rig.send(.decline, advance: 5_000)
    _ = Self.ring(&rig, call: Self.call(2), from: Self.peer(2))
    rig.send(.decline, advance: 5_000)
    #expect(rig.machine.keptOfferDids == [Self.peer(1).ourDid, Self.peer(2).ourDid])

    // The first one's time: the timer goes on to the second
    let fx = rig.send(.timerFired(.keptOffer), advance: 40_000)
    #expect(rig.machine.keptOfferDids == [Self.peer(2).ourDid])
    #expect(fx.contains(.startTimer(.keptOffer, afterMs: 5_000)))

    rig.send(.timerFired(.keptOffer), advance: 5_000)
    #expect(rig.machine.keptOfferDids.isEmpty)
  }

  @Test("a call back to the first of two callers turned down answers it")
  func calledBackToTheFirstOfTwo() {
    var rig = Rig()
    _ = Self.ring(&rig, call: Self.lower, from: Self.peer(1))
    rig.send(.decline)
    _ = Self.ring(&rig, call: Self.call(2), from: Self.peer(2))
    rig.send(.decline)

    rig.send(.start(peer: Self.peer(1), media: [.audio]))

    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.callID == Self.lower)
    #expect(rig.machine.keptOfferDids == [Self.peer(2).ourDid])
  }

  @Test("only a few offers are kept, and the one kept longest goes first")
  func keptOffersAreCapped() {
    var rig = Rig()
    for number in 1...5 {
      _ = Self.ring(&rig, call: Self.call(number), from: Self.peer(number))
      rig.send(.decline, advance: 1_000)
    }

    #expect(rig.machine.keptOfferDids == Set((2...5).map { Self.peer($0).ourDid }))
  }

  @Test("a ring declined under a lock keeps no offer")
  func declinedUnderALockKeepsNothing() {
    var rig = Rig()
    _ = Self.ring(&rig)
    rig.send(.sessionUsable(false))

    let fx = rig.send(.decline)

    #expect(rig.machine.keptOfferDids.isEmpty)
    #expect(!fx.contains(where: Self.isKeptTimer))
  }

  @Test("a newer call of that chat that waits drops the kept offer")
  func newerWaitingCallDropsTheOffer() {
    var rig = Rig()
    _ = Self.ring(&rig, from: Self.bob)
    rig.send(.decline)
    CallMachineTests.outgoingToConnecting(&rig)
    #expect(rig.machine.keptOfferDids == [Self.bob.ourDid])

    _ = Self.ring(&rig, call: Self.higher, from: Self.bob)

    #expect(rig.machine.keptOfferDids.isEmpty)
  }

  @Test(
    "a call back that takes their offer sends the camera its state says", arguments: [true, false])
  func callBackCarriesItsCamera(video: Bool) {
    var rig = Rig()
    _ = Self.ring(&rig)
    rig.send(.decline)

    rig.send(.start(peer: Self.alice, media: video ? [.audio, .video] : [.audio]))

    #expect(rig.phase == .accepting)
    #expect(rig.machine.state.isCameraEnabled == video)
  }

  /// How the relay of an answer ended.
  enum Relayed: CaseIterable {
    case taken, queued, lost
  }

  @Test(
    "a call ended while its answer is on the way is told only once the relay has the answer",
    arguments: Relayed.allCases, [CallEvent.hangUp, .decline, .systemEnded])
  func toldBehindTheAnswer(relayed: Relayed, event: CallEvent) {
    var rig = Rig()
    _ = Self.ring(&rig)
    let answered = Self.answer(&rig, upTo: .answerSent)
    let token = CallMachineTests.sendToken(of: answered)!

    #expect(CallMachineTests.sentSignals(rig.send(event)).isEmpty)

    let fx =
      switch relayed {
      case .taken: rig.send(.relayAcked(token: token))
      case .queued, .lost:
        rig.send(
          .relayFailed(token: token, failure: .unavailable, mayBeQueued: relayed == .queued))
      }
    #expect(
      CallMachineTests.sentSignals(fx).map(\.payload)
        == (relayed == .lost ? [] : [.end(.cancelled)]))
  }

  @Test("candidates held for the caller's description are capped")
  func pendingCandidatesAreCapped() {
    var rig = Rig()
    _ = Self.ring(&rig)
    for seq in Int64(2)..<50 { _ = Self.ice(&rig, "c\(seq)", seq: seq) }

    let fx = Self.answer(&rig, upTo: .answerBeingMade)

    #expect(Self.added(fx).count == 32)
  }

  @Test("nothing of a call that is over stays over a lock", arguments: [true, false])
  func nothingStaysOverALock(lockedFirst: Bool) {
    var rig = Rig()
    _ = Self.ring(&rig)

    if lockedFirst { rig.send(.sessionUsable(false)) }
    rig.send(.decline)
    if !lockedFirst { rig.send(.sessionUsable(false)) }

    #expect(!rig.machine.holdsOffer)
  }

  private static func isWrite(_ effect: CallEffect) -> Bool {
    switch effect {
    case .file, .markSeen: true
    default: false
    }
  }

  @Test("a sign-out leaves nothing of a call, and writes nothing into the next account")
  func signOutLeavesNothing() {
    var rig = Rig()
    _ = Self.ring(&rig)
    rig.send(.sessionUsable(false))
    rig.send(.decline)

    rig.machine.forgetRings()

    #expect(!rig.machine.holdsOffer)
    #expect(rig.machine.state.peer == nil)
    #expect(!rig.send(.sessionUsable(true)).contains(where: Self.isWrite))
  }

  @Test("a ring that is on at a sign-out ends without a write")
  func signOutUnderARing() {
    var rig = Rig()
    _ = Self.ring(&rig)
    rig.send(.sessionUsable(false))

    rig.machine.forgetRings()
    var fx = rig.send(.timerFired(.ringDeadline), advance: 50_000)
    fx += rig.send(.sessionUsable(true))

    #expect(!fx.contains(where: Self.isWrite))
    #expect(!fx.contains(where: CallMachineTests.isNotice))
    // The next account's log is written again
    let next = rig.send(
      .signalReceived(
        peer: Self.peer(3),
        signal: CallSignal(callId: Self.call(3), seq: 1, payload: .end(.cancelled))))
    #expect(next.contains(where: Self.isWrite))
  }

  @Test("a sign-out drops the call that waits")
  func signOutDropsTheWaitingCall() {
    var rig = Rig()
    _ = Self.ring(&rig)
    _ = Self.answer(&rig, upTo: .answerSent)
    _ = Self.ring(&rig, call: Self.call(2), from: Self.peer(2))
    #expect(rig.machine.state.waiting != nil)

    rig.machine.forgetRings()

    #expect(rig.machine.state.waiting == nil)
    #expect(Set(CallMachineTests.sentSignals(rig.send(.hangUp)).map(\.callId)).count <= 1)
    #expect(rig.phase == .ended)
  }
}
