import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxCall
@testable import NyxNetwork

private final class RelayLog: WhistleControl {
  private let asked = OSAllocatedUnfairLock(
    initialState: [(did: String, next: String, wake: String?)]())
  var relays: [(did: String, next: String, wake: String?)] { asked.withLock { $0 } }
  var nexts: [String] { relays.map(\.next) }
  var wakes: [String?] { relays.map(\.wake) }

  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    asked.withLock {
      $0.append(
        (whistleDid, members.optString("next"), members.optJSONObject("wake")?.optString("kind")))
    }
    return ControlReply(result: .acked, connectionId: 1)
  }

  func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}

private struct FixedDevices: CallDevices {
  let peers: [String]
  var allowed = true

  func peerDids(_ root: String) async -> [String] { peers }
  func ourDid(_ root: String) async -> String? { root }
  func mayCall(from wireDid: String) async -> Bool { allowed }
}

/// A call to a contact with several devices rings each of them, and the first answer takes it.
@Suite(.timeLimit(.minutes(1)))
struct MediatorCallSignalingDevicesTests {
  static let root = "did:peer:2.EzRoot"
  static let phone = "did:peer:2.EzPhone"
  static let laptop = "did:peer:2.EzLaptop"
  static let us = "did:peer:2.EzOurDevice"
  static let callId = "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"

  private let log = RelayLog()
  private let packer = FakeFramePacker()

  private let peer = CallPeer(
    conversationID: "c1", ourDid: "did:peer:2.EzOurRoot", peerDid: Self.root, displayName: "Ana",
    deviceDid: Self.us)

  private func signaling(introduced: Bool = true, allowed: Bool = true) -> MediatorCallSignaling {
    let correlator = ControlCorrelator()
    correlator.onAuthenticated(
      connectionID: 1,
      session: MediatorSession(nonce: "nxOV5L-Q5IU1RQVVwZqaVg", features: [.call, .iceServers]))
    let dids = FakeMediatorDidRepository()
    dids.did = "did:peer:2.EzSocket"
    let client = MediatorControlClient(
      correlator: correlator, writer: { FakeConnectionWriter() }, packer: packer,
      mediatorDidRepository: dids, lockDeadlineCheck: FakeLockDeadlineCheck(),
      mediatorDID: "did:peer:2.EzMediator")
    packer.answer { _ in .packed(#"{"protected":"p","ciphertext":"c"}"#) }
    return MediatorCallSignaling(
      client: client, packer: packer, ringAuthority: FakeCallRingAuthority(),
      firstWriteHeld: { _ in false }, introduced: { _ in introduced },
      isMailbox: { _ in true }, mailboxControl: log,
      devices: FixedDevices(peers: [Self.root, Self.phone, Self.laptop], allowed: allowed))
  }

  private static func signal(_ payload: CallSignal.Payload, seq: Int64 = 1) -> CallSignal {
    CallSignal(callId: callId, seq: seq, payload: payload)
  }

  private static let offer = signal(.offer(rev: 1, media: [.audio], sdp: "v=0"))
  private static let answer = signal(.answer(rev: 1, media: [.audio], sdp: "v=0"), seq: 2)

  @Test("an offer is relayed once to each device of the contact, from this device's own DID")
  func offerRingsEveryDevice() async {
    let result = await signaling().relay(Self.offer, to: peer)

    #expect(result == .acked)
    #expect(Set(log.nexts) == [Self.root, Self.phone, Self.laptop])
    #expect(log.nexts.count == 3)
    #expect(Set(log.relays.map(\.did)) == [Self.us])
    #expect(Set(packer.calls.map(\.from)) == [Self.us])
  }

  @Test("an offer to a contact that cannot know this device yet fails, and nothing is relayed")
  func offerWaitsForTheContactToKnowUs() async {
    let result = await signaling(introduced: false).relay(Self.offer, to: peer)

    #expect(result == .failed(.unavailable, mayBeQueued: false))
    #expect(log.relays.isEmpty)
    #expect(packer.calls.isEmpty)
  }

  @Test("from a DID no call is taken from, nothing is relayed and no TURN server is asked for")
  func refusedDeviceSendsNothing() async {
    let calls = signaling(allowed: false)
    let decline = Self.signal(.end(.declined), seq: 2)
    let busy = Self.signal(.end(.busy), seq: 2)

    for signal in [Self.offer, Self.answer, decline, busy] {
      #expect(
        await calls.relay(signal, to: peer) == .failed(.unavailable, mayBeQueued: false))
    }
    let grant = await calls.requestIceServers(from: Self.us)

    #expect(grant == .refused(.unavailable))
    #expect(log.relays.isEmpty)
    #expect(packer.calls.isEmpty)
  }

  @Test("the first answer wins: the others are told elsewhere and a second answer is dropped")
  func firstAnswerWins() async {
    let calls = signaling()
    _ = await calls.relay(Self.offer, to: peer)
    let rung = log.relays.count

    let first = await calls.admit(Self.answer, from: Self.phone, peer: peer)
    let second = await calls.admit(Self.answer, from: Self.laptop, peer: peer)

    #expect(first)
    #expect(!second)
    #expect(Set(log.nexts.dropFirst(rung)) == [Self.root, Self.laptop])
  }

  @Test("after an answer a signal goes only to the device that answered, and others are dropped")
  func callRunsWithTheAnsweringDevice() async {
    let calls = signaling()
    _ = await calls.relay(Self.offer, to: peer)
    _ = await calls.admit(Self.answer, from: Self.phone, peer: peer)
    let before = log.relays.count

    _ = await calls.relay(Self.signal(.end(.hangup), seq: 3), to: peer)
    let ice = Self.signal(.ice(ufrag: "abcd", candidates: [], complete: true), seq: 4)
    let fromOther = await calls.admit(ice, from: Self.laptop, peer: peer)
    let fromAnswerer = await calls.admit(ice, from: Self.phone, peer: peer)

    #expect(Array(log.nexts.dropFirst(before)) == [Self.phone])
    #expect(!fromOther)
    #expect(fromAnswerer)
  }

  @Test("a decline from one ringing device ends the call on all of them")
  func declineEndsEverywhere() async {
    let calls = signaling()
    _ = await calls.relay(Self.offer, to: peer)
    let rung = log.relays.count

    let decline = Self.signal(.end(.declined), seq: 2)
    let declined = await calls.admit(decline, from: Self.laptop, peer: peer)

    #expect(declined)
    #expect(Set(log.nexts.dropFirst(rung)) == [Self.root, Self.phone])
  }

  @Test("another end from a ringing device is only that device's and does not end the call")
  func otherEndsAreDropped() async {
    let calls = signaling()
    _ = await calls.relay(Self.offer, to: peer)

    let failure = Self.signal(.end(.failed), seq: 2)
    let failed = await calls.admit(failure, from: Self.laptop, peer: peer)

    #expect(!failed)
  }

  @Test(
    "an offer asks for a ring, and the end of the call before any answer for a cancel, on each device"
  )
  func unansweredEndCancels() async {
    let calls = signaling()
    _ = await calls.relay(Self.offer, to: peer)
    #expect(log.wakes == ["ring", "ring", "ring"])

    _ = await calls.relay(Self.signal(.end(.cancelled), seq: 2), to: peer)

    #expect(log.wakes.dropFirst(3) == ["cancel", "cancel", "cancel"])
  }

  @Test("the end of an answered call asks for no cancel, the elsewhere end to the others does")
  func settledDeviceIsNotCancelled() async {
    let calls = signaling()
    _ = await calls.relay(Self.offer, to: peer)
    _ = await calls.admit(Self.answer, from: Self.phone, peer: peer)
    let afterAnswer = log.relays.count
    #expect(log.wakes.dropFirst(3) == ["cancel", "cancel"])

    _ = await calls.relay(Self.signal(.end(.hangup), seq: 3), to: peer)

    #expect(log.relays.dropFirst(afterAnswer).map(\.next) == [Self.phone])
    #expect(log.wakes.dropFirst(afterAnswer) == [nil])
  }

  @Test("a call that arrived is answered only to the device that sent its offer")
  func incomingCallRepliesToItsDevice() async {
    let calls = signaling()

    let admitted = await calls.admit(Self.offer, from: Self.laptop, peer: peer)
    _ = await calls.relay(Self.answer, to: peer)
    let stray = await calls.admit(Self.signal(.end(.hangup), seq: 3), from: Self.phone, peer: peer)

    #expect(admitted)
    #expect(log.nexts == [Self.laptop])
    #expect(log.wakes == [nil])
    #expect(!stray)
  }
}
