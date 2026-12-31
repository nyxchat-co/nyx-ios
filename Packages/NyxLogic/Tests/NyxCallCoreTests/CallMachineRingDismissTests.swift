import NyxCallProtocol
import NyxDomain
import Testing

@testable import NyxCallCore

/// The ring dismiss of `docs/protocols/calls.md`: which end of a ring asks for one, and that the
/// token of its wake is wiped by every other way the ring can go.
struct CallMachineRingDismissTests {
  typealias Rig = CallMachineTests.Rig

  private static let alice = CallMachineTests.alice
  private static let ringId = CallMachineTests.ringId
  private static let otherId = CallMachineTests.otherRingId
  private static let callID = CallMachineTests.ids[0]

  private static func token(_ first: UInt8 = 1) -> DismissToken {
    DismissToken((first..<(first + 16)).map { $0 })!
  }

  private static func wake(_ id: String?, _ token: DismissToken?) -> CallEvent {
    .ringWake(deadlineMs: 40_000, id: id, dismiss: token)
  }

  private static func dismisses(_ effects: [CallEffect]) -> [DismissToken] {
    effects.compactMap { if case .dismissRing(let token) = $0 { token } else { nil } }
  }

  @Test(
    "a Decline on a push ring asks once for the dismiss of its wake", arguments: [true, false])
  func declineDismisses(usable: Bool) {
    var rig = Rig(usable: usable)
    let token = Self.token()
    rig.send(Self.wake(Self.ringId, token))

    let fx = rig.send(.declineTapped, advance: 3_000)

    #expect(Self.dismisses(fx) == [Self.token()])
    #expect(!token.isWiped, "whoever posts it wipes it")
    #expect(rig.machine.state.outcome == .declined)
    #expect(fx.contains(.ringFinished(id: Self.ringId)))
    #expect(Self.dismisses(rig.send(.declineTapped)).isEmpty)
  }

  @Test("a lock over a ringing push keeps its token for the Decline")
  func lockKeepsToken() {
    var rig = Rig()
    rig.send(Self.wake(Self.ringId, Self.token()))
    rig.send(.sessionUsable(false))

    #expect(Self.dismisses(rig.send(.declineTapped)) == [Self.token()])
  }

  enum Way: CaseIterable {
    case appMadeDecline, hangUp, systemEnded, deadline, cancelled, takenByGroup, frameRead,
      answered, offerRead, erased
  }

  @Test(
    "every other end of a push ring asks for no dismiss and wipes the token",
    arguments: Way.allCases)
  func noDismiss(way: Way) {
    var rig = Rig(usable: way != .answered)
    let token = Self.token()
    rig.send(Self.wake(Self.ringId, token))
    var fx: [CallEffect] = []

    switch way {
    case .appMadeDecline: fx = rig.send(.decline)
    case .hangUp: fx = rig.send(.hangUp)
    case .systemEnded: fx = rig.send(.systemEnded)
    case .deadline: fx = rig.send(.timerFired(.ringDeadline), advance: 40_000)
    case .cancelled: fx = rig.send(.ringCancelled(id: Self.ringId))
    case .takenByGroup: fx = rig.send(.ringTaken)
    case .frameRead: fx = rig.send(.ringRead(id: Self.ringId))
    case .answered:
      fx = rig.send(.answerTapped)
      fx += rig.send(.declineTapped)
    case .offerRead:
      fx = rig.send(
        .offerReceived(
          peer: Self.alice, signal: CallMachineTests.offer(Self.callID), ageMs: 0,
          ringID: Self.ringId))
      fx += rig.send(.declineTapped)
    case .erased:
      rig.machine.forgetRings()
      fx = rig.send(.declineTapped)
    }

    #expect(Self.dismisses(fx).isEmpty)
    #expect(token.isWiped)
  }

  @Test("only the wake that started the ring can be dismissed, and not once its caller gave up")
  func startingWakeOnly() {
    var rig = Rig()
    let first = Self.token()
    let second = Self.token(40)
    rig.send(Self.wake(Self.ringId, first))

    rig.send(Self.wake(Self.otherId, second))
    #expect(second.isWiped)

    rig.send(.ringCancelled(id: Self.ringId))
    #expect(first.isWiped)
    #expect(Self.dismisses(rig.send(.declineTapped)).isEmpty)
  }

  @Test("a wake that starts no ring wipes its token")
  func wakeThatRingsNothing() {
    var rig = Rig()
    rig.send(.ringCancelled(id: Self.otherId))
    let cancelledFirst = Self.token()
    rig.send(Self.wake(Self.otherId, cancelledFirst))
    #expect(cancelledFirst.isWiped)

    rig.send(.start(peer: Self.alice, media: [.audio]))
    let duringCall = Self.token()
    rig.send(Self.wake(Self.ringId, duringCall))
    #expect(duringCall.isWiped)
  }

  @Test("a Decline right after an Answer that sent nothing yet declines, and does not cancel")
  func declineAfterAnswer() {
    var rig = Rig()
    rig.send(
      .offerReceived(
        peer: Self.alice, signal: CallMachineTests.offer(Self.callID), ageMs: 0))
    rig.send(.accept(media: [.audio]))
    #expect(rig.phase == .accepting)

    let fx = rig.send(.declineTapped)

    #expect(CallMachineTests.sentSignals(fx).map(\.payload) == [.end(.declined)])
    #expect(rig.machine.state.outcome == .declined)
  }

  @Test("the system ending a named ring tells the caller nothing and leaves a missed call")
  func systemEndOfNamedRing() {
    var rig = Rig()
    rig.send(
      .offerReceived(
        peer: Self.alice, signal: CallMachineTests.offer(Self.callID), ageMs: 0))

    let fx = rig.send(.systemEnded)

    #expect(CallMachineTests.sentSignals(fx).isEmpty)
    #expect(rig.machine.state.outcome == .missed)
    #expect(fx.contains(where: CallMachineTests.isNotice))
  }

  @Test("the system ending a call that is on hangs it up")
  func systemEndOfCall() {
    var rig = Rig()
    CallMachineTests.outgoingToConnecting(&rig)

    let fx = rig.send(.systemEnded)

    #expect(CallMachineTests.sentSignals(fx).map(\.payload) == [.end(.cancelled)])
  }

  @Test("a dismissed ring of our offer ends like a ring timeout, once")
  func ringDismissed() {
    var rig = Rig()
    var fx = rig.send(.start(peer: Self.alice, media: [.audio]))
    fx = rig.send(
      .grantReceived(token: CallMachineTests.token(of: fx)!, grant: CallMachineTests.grant))
    rig.send(.localDescriptionReady(op: CallMachineTests.op(of: fx)!, sdp: CallMachineTests.sdp))
    #expect(rig.send(.ringDismissed(callID: Self.otherId)).isEmpty)

    fx = rig.send(.ringDismissed(callID: Self.callID))

    #expect(CallMachineTests.sentSignals(fx).map(\.payload) == [.end(.timeout)])
    #expect(rig.machine.state.outcome == .missed)
    #expect(rig.machine.state.endReason == .timeout)
    #expect(rig.send(.ringDismissed(callID: Self.callID)).isEmpty)
  }

  @Test("a dismiss of a call that is answered already changes nothing")
  func ringDismissedLate() {
    var rig = Rig()
    CallMachineTests.outgoingToConnecting(&rig)

    #expect(rig.send(.ringDismissed(callID: Self.callID)).isEmpty)
    #expect(rig.phase == .connecting)
  }
}
