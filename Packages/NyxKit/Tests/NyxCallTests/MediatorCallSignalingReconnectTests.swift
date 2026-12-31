import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxCall
@testable import NyxNetwork

/// Which signals of a call wait for the next connection of the main socket, and for how long.
@Suite(.timeLimit(.minutes(1)))
struct MediatorCallSignalingReconnectTests {
  private static let peer = CallPeer(
    conversationID: "c1", ourDid: "did:peer:2.EzMain", peerDid: "did:peer:2.EzPeer",
    displayName: "Ana")
  private static let underWay: [CallSignal.Payload] = [
    .renegotiate(rev: 2, reason: .iceRestart, media: [.audio], sdp: "v=0"),
    .answer(rev: 2, media: [.audio], sdp: "v=0"),
    .ice(ufrag: "abcd", candidates: [], complete: true),
  ]

  private let correlator = ControlCorrelator()
  private let packer = FakeFramePacker()
  private let writer = FakeConnectionWriter()

  private static func signal(_ payload: CallSignal.Payload) -> CallSignal {
    CallSignal(callId: "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1, payload: payload)
  }

  private static func authenticate(_ correlator: ControlCorrelator, connection: Int) {
    correlator.onAuthenticated(
      connectionID: connection,
      session: MediatorSession(nonce: "nxOV5L-Q5IU1RQVVwZqaVg", features: [.call, .iceServers]))
  }

  private func signaling(clock: any Clock<Duration> = ContinuousClock()) -> MediatorCallSignaling {
    packer.answer { _ in .packed(#"{"protected":"p","ciphertext":"c"}"#) }
    let client = MediatorControlClient(
      correlator: correlator, writer: { [writer] in writer }, packer: packer,
      mediatorDidRepository: FakeMediatorDidRepository(did: Self.peer.ourDid),
      lockDeadlineCheck: FakeLockDeadlineCheck(), mediatorDID: "did:peer:2.EzMediator")
    return MediatorCallSignaling(
      client: client, packer: packer, ringAuthority: FakeCallRingAuthority(), clock: clock)
  }

  @Test(
    "a signal of a call under way whose connection is lost goes out on the next one with its id",
    arguments: underWay)
  func resentOnTheNextConnection(payload: CallSignal.Payload) async {
    Self.authenticate(correlator, connection: 1)
    writer.answer { [correlator, packer] write in
      if write.connectionID == 1 {
        correlator.onConnectionEnded(connectionID: 1)
        Self.authenticate(correlator, connection: 2)
      } else {
        correlator.onAck(connectionID: write.connectionID, ids: [packer.lastID])
      }
      return true
    }

    let result = await signaling().relay(Self.signal(payload), to: Self.peer)

    #expect(result == .acked)
    #expect(writer.writes.map(\.connectionID) == [1, 2])
    let relays = packer.plaintexts.filter { $0.optString("type") == CallRelay.typeRelay }
    #expect(relays.count == 2)
    #expect(Set(relays.map { $0.optString("id") }).count == 1)
  }

  @Test(
    "an offer asks for a dismiss and is answered once by its relay id, and no other relay asks")
  func offerAsksForDismiss() async {
    Self.authenticate(correlator, connection: 1)
    writer.answer { [correlator, packer] write in
      correlator.onAck(connectionID: write.connectionID, ids: [packer.lastID])
      return true
    }
    let calls = signaling()
    let offer = Self.signal(.offer(rev: 1, media: [.audio], sdp: "v=0"))

    _ = await calls.relay(offer, to: Self.peer)
    _ = await calls.relay(Self.signal(.end(.hangup)), to: Self.peer)

    let relays = packer.plaintexts.filter { $0.optString("type") == CallRelay.typeRelay }
    #expect(relays.map { $0.optJSONObject("body")?.has("dismiss") } == [true, false])
    #expect(relays.first?.optJSONObject("body")?.optBoolean("dismiss") == true)
    let relayID = relays.first?.optString("id") ?? ""
    #expect(calls.ringDismissed(connectionID: 2, requestID: relayID) == nil)
    #expect(calls.ringDismissed(connectionID: 1, requestID: "another") == nil)
    #expect(calls.ringDismissed(connectionID: 1, requestID: relayID) == offer.callId)
    #expect(calls.ringDismissed(connectionID: 1, requestID: relayID) == nil)
  }

  @Test("a signal that finds no connection is given up once the call may no longer reconnect")
  func waitIsBounded() async {
    let clock = TestClock()
    let calls = signaling(clock: clock)
    let relay = Task { await calls.relay(Self.signal(Self.underWay[0]), to: Self.peer) }
    // The whole wait, and the wait for a connection inside it
    #expect(await clock.waitForSleepers(2))

    clock.advance(by: .seconds(30))

    #expect(await relay.value == .failed(.unavailable, mayBeQueued: true))
    #expect(writer.writes.isEmpty)
  }

  @Test(
    "a call that is not set up yet, and an end, do not wait for a connection",
    arguments: [
      .offer(rev: 1, media: [.audio], sdp: "v=0"), .answer(rev: 1, media: [.audio], sdp: "v=0"),
      .end(.hangup),
    ] as [CallSignal.Payload])
  func setupDoesNotWait(payload: CallSignal.Payload) async {
    let result = await signaling(clock: TestClock()).relay(Self.signal(payload), to: Self.peer)
    #expect(result == .failed(.notSupported, mayBeQueued: false))
  }
}
