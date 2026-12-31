import NyxCallProtocol
import NyxDomain
import Testing

@testable import NyxCallCore

/// A decline told between the devices of one account: what this one says of its own, and what
/// another's does to the call here.
struct CallMachineHandledElsewhereTests {
  typealias Rig = CallMachineTests.Rig

  private static let alice = CallMachineTests.alice
  private static let bob = CallMachineTests.bob
  private static let ringID = CallMachineTests.ringId
  private static let call = "ffffffff-ffff-4fff-8fff-ffffffffffff"
  private static let other = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"

  private static func offer(
    _ rig: inout Rig, _ id: String = call, from peer: CallPeer = alice, ageMs: Int64 = 0,
    ringID: String? = nil
  ) -> [CallEffect] {
    rig.send(
      .offerReceived(
        peer: peer, signal: CallMachineTests.offer(id), ageMs: ageMs, ringID: ringID))
  }

  private static func elsewhere(
    _ rig: inout Rig, _ id: String = call, conversation: String = alice.conversationID
  ) -> [CallEffect] {
    rig.send(.declinedElsewhere(callID: id, conversationID: conversation))
  }

  private static func told(_ effects: [CallEffect]) -> [String] {
    effects.compactMap {
      if case .tellOwnDevices(let callID, _, _) = $0 { callID } else { nil }
    }
  }

  private static func filed(_ effects: [CallEffect]) -> [CallOutcome] {
    effects.compactMap { if case .file(let record) = $0 { record.outcome } else { nil } }
  }

  private static func isNotice(_ effect: CallEffect) -> Bool {
    if case .notifyMissed = effect { true } else { false }
  }

  struct Decline: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var telling = true
    let steps: @Sendable (inout Rig) -> [CallEffect]
  }

  @Test(
    "the person's decline is told to the other devices, and no other end is",
    arguments: [
      Decline(testDescription: "Decline") { $0.send(.decline) },
      Decline(testDescription: "the system's End of a ring") { $0.send(.hangUp) },
      Decline(testDescription: "Decline of the waiting call") { rig in
        _ = offer(&rig, other, from: bob)
        return rig.send(.declineWaiting)
      },
      Decline(testDescription: "the ring runs out", telling: false) {
        $0.send(.timerFired(.ringDeadline), advance: 50_000)
      },
      Decline(testDescription: "another call takes it", telling: false) { $0.send(.systemEnded) },
    ])
  func declineIsTold(row: Decline) {
    var rig = Rig()
    _ = Self.offer(&rig, ageMs: 500)

    let fx = row.steps(&rig)

    #expect(Self.told(fx).count == (row.telling ? 1 : 0))
  }

  @Test("the start is told with the age the offer came with")
  func toldWithItsStart() {
    var rig = Rig()
    _ = Self.offer(&rig, ageMs: 500)

    let fx = rig.send(.decline, advance: 3_000)

    #expect(
      fx.contains(
        .tellOwnDevices(callID: Self.call, peer: Self.alice, startedAtMs: rig.now - 3_500)))
  }

  @Test("a decline without keys is told when its offer is read, once the session is open")
  func lockedDeclineIsToldLater() {
    var rig = Rig(usable: false)
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringID))
    #expect(Self.told(rig.send(.decline)).isEmpty)
    rig.send(.sessionUsable(true))

    let fx = Self.offer(&rig, ringID: Self.ringID)

    #expect(Self.told(fx) == [Self.call])
    #expect(Self.filed(fx) == [.declined])
  }

  @Test("a ringing call declined elsewhere ends as declined, sends nothing and is kept")
  func stopsTheRing() {
    var rig = Rig()
    _ = Self.offer(&rig)

    let fx = Self.elsewhere(&rig)

    #expect(rig.phase == .ended)
    #expect(rig.machine.state.outcome == .declined)
    #expect(Self.filed(fx) == [.declined])
    #expect(CallMachineTests.sentSignals(fx).isEmpty)
    #expect(!fx.contains(where: Self.isNotice) && Self.told(fx).isEmpty)
    // A call back from here may cross it
    #expect(rig.machine.keptOfferDids == [Self.alice.ourDid])
  }

  @Test("the waiting call declined elsewhere is filed so, and the call that is on stays")
  func stopsTheWaitingCall() {
    var rig = Rig()
    _ = Self.offer(&rig)
    _ = Self.offer(&rig, Self.other, from: Self.bob)

    let fx = Self.elsewhere(&rig, Self.other, conversation: Self.bob.conversationID)

    #expect(rig.machine.state.waiting == nil && rig.phase == .ringing)
    #expect(Self.filed(fx) == [.declined])
  }

  @Test(
    "a call answered here, or of another chat, is left alone",
    arguments: [true, false])
  func leftAlone(answered: Bool) {
    var rig = Rig()
    _ = Self.offer(&rig)
    if answered { rig.send(.accept(media: [.audio])) }
    let phase = rig.phase

    let fx = Self.elsewhere(
      &rig, conversation: answered ? Self.alice.conversationID : Self.bob.conversationID)

    // A notice of the call is taken back all the same; an answered call has none
    #expect(fx == (answered ? [.withdrawMissed(callID: Self.call)] : []))
    #expect(rig.phase == phase)
  }

  @Test("told before its offer is read, the call never rings and is filed declined")
  func beforeItsOffer() {
    var rig = Rig()
    #expect(Self.elsewhere(&rig) == [.withdrawMissed(callID: Self.call)])

    let fx = Self.offer(&rig)

    #expect(rig.phase == .idle)
    #expect(Self.filed(fx) == [.declined])
    #expect(!fx.contains(where: Self.isNotice))
    #expect(Self.offer(&rig).isEmpty)
  }

  @Test("told before the offer of a push's ring is read, that ring ends as declined with it")
  func beforeTheOfferOfAPushRing() {
    var rig = Rig()
    rig.send(.ringWake(deadlineMs: 40_000, id: Self.ringID))
    _ = Self.elsewhere(&rig)

    let fx = Self.offer(&rig, ringID: Self.ringID)

    #expect(rig.phase == .ended && rig.machine.state.outcome == .declined)
    #expect(!fx.contains(where: Self.isNotice))
  }

  @Test("a missed call's notice names its call, and a decline told for it withdraws it")
  func withdrawsTheNotice() {
    var rig = Rig()
    _ = Self.offer(&rig)
    #expect(
      rig.send(.timerFired(.ringDeadline), advance: 50_000).contains(
        .notifyMissed(media: [.audio], peer: Self.alice, callID: Self.call)))

    #expect(Self.elsewhere(&rig) == [.withdrawMissed(callID: Self.call)])
  }

  @Test("the candidates that came while a drained offer was held answer a call back with it")
  func heldCandidates() {
    var rig = Rig()
    let theirs = "00000000-0000-4000-8000-000000000000"
    _ = Self.offer(&rig, theirs, ageMs: 4_000)
    #expect(rig.phase == .idle)
    let candidate = CallCandidate(candidate: "candidate:held", sdpMid: "0", sdpMLineIndex: 0)
    rig.send(
      .signalReceived(
        peer: Self.alice,
        signal: CallSignal(
          callId: theirs, seq: 2,
          payload: .ice(ufrag: "Xy7q", candidates: [candidate], complete: false))))
    _ = Self.elsewhere(&rig, theirs)

    var fx = rig.send(.start(peer: Self.alice, media: [.audio]), advance: 1_000)
    let token = CallMachineTests.token(of: fx)!
    fx = rig.send(.grantReceived(token: token, grant: CallMachineTests.grant))

    let added = fx.flatMap { effect -> [CallCandidate] in
      guard case .addRemoteCandidates(_, let candidates, _) = effect else { return [] }
      return candidates
    }
    #expect(added == [candidate])
  }

  @Test("an erase forgets what other devices said")
  func forgotten() {
    var rig = Rig()
    _ = Self.elsewhere(&rig)
    rig.machine.forgetRings()
    rig.send(.sessionUsable(true))

    _ = Self.offer(&rig)

    #expect(rig.phase == .ringing)
  }
}
