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
    "once the answer is out, ending the call tells the caller",
    arguments: [CallEvent.hangUp, .decline])
  func toldOnceAnswered(event: CallEvent) {
    var rig = Rig()
    _ = Self.ring(&rig)
    _ = Self.answer(&rig, upTo: .answerSent)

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
    #expect(rig.machine.keptOfferDid == nil)

    fx = rig.send(.decline, advance: 5_000)
    #expect(fx.contains(.startTimer(.keptOffer, afterMs: 44_000)))
    #expect(rig.machine.keptOfferDid == Self.alice.ourDid)

    // A later call's end leaves the timer running
    fx = Self.ring(&rig, call: Self.higher, from: Self.bob)
    fx += rig.send(.timerFired(.ringDeadline), advance: 10_000)
    #expect(!fx.contains(.cancelTimer(.keptOffer)))
    #expect(rig.machine.keptOfferDid == Self.alice.ourDid)

    rig.send(.timerFired(.keptOffer), advance: 34_000)
    #expect(rig.machine.keptOfferDid == nil)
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

    #expect(rig.machine.keptOfferDid == nil)
    rig.send(.start(peer: Self.alice, media: [.audio]))
    #expect(rig.phase == .preparing)
  }

  @Test("a ring that ran out keeps no offer, and a declined one read late is kept")
  func whichOffersAreKept() {
    var missed = Rig()
    _ = Self.ring(&missed)
    missed.send(.timerFired(.ringDeadline), advance: 50_000)
    #expect(missed.machine.keptOfferDid == nil)

    var late = Rig(usable: false)
    late.send(.ringWake(deadlineMs: 40_000, id: Self.ringID))
    late.send(.decline)
    late.send(.sessionUsable(true))
    let fx = Self.ring(&late, ageMs: 5_000, ringID: Self.ringID)

    #expect(fx.contains(where: Self.isKeptTimer))
    #expect(late.machine.keptOfferDid == Self.alice.ourDid)
  }
}
