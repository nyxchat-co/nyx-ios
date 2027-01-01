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

private final class MarkRecorder: PayFunding {
  private let answer: PayFundResult
  private let marks = OSAllocatedUnfairLock(initialState: [PayMark]())
  var asked: [PayMark] { marks.withLock { $0 } }

  init(answer: PayFundResult = .funded) { self.answer = answer }

  func fund(required: [PayMark], optional: [PayMark]) async -> PayFundResult { .funded }

  func fundIfMissing(_ wanted: [PayMark], on socket: MarkSocket) async -> PayFundResult {
    marks.withLock { $0 += wanted }
    return answer
  }
}

private final class RecordingControl: WhistleControl {
  private let asked = OSAllocatedUnfairLock(
    initialState: [(did: String, type: String, members: JSONObject)]())
  var requests: [(did: String, type: String, members: JSONObject)] { asked.withLock { $0 } }

  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    asked.withLock { $0.append((whistleDid, type, members)) }
    return ControlReply(result: .acked, connectionId: 1)
  }

  func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}

/// The mailbox's own pack of a call signal, which `NaviaManager.packDirect` refuses for a mailbox
/// DID, and the mailbox's link, which closes while idle and comes up when a signal waits for it.
private final class MailboxSide: MailboxPeerPacking {
  private let state = OSAllocatedUnfairLock(initialState: (packed: [String](), linkUp: true))
  var packedFrom: [String] { state.withLock { $0.packed } }
  var linkComesUp: Bool {
    get { state.withLock { $0.linkUp } }
    set { state.withLock { $0.linkUp = newValue } }
  }

  func packMailboxPeerDirect(_ plaintext: String, from: String, to: String) async throws
    -> MediatorPack
  {
    state.withLock { $0.packed.append(from) }
    return .packed(#"{"protected":"p","ciphertext":"c"}"#)
  }
}

/// A call signal from a mailbox DID is packed by the mailbox's own pack and goes on that mailbox's
/// own link once it is up, and a DID that is not a mailbox never does.
@Suite(.timeLimit(.minutes(1)))
struct MediatorCallSignalingMailboxTests {
  static let mailbox = "did:peer:2.EzMailbox"
  static let main = "did:peer:2.EzMain"
  static let peerDid = "did:peer:2.EzPeer"

  private let control = RecordingControl()
  private let mailboxSide = MailboxSide()
  private static func signal(_ payload: CallSignal.Payload) -> CallSignal {
    CallSignal(callId: "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1, payload: payload)
  }

  private let packer = FakeFramePacker()

  private let writer = FakeConnectionWriter()

  private func signaling(
    ringAuthority: any CallRingAuthority = FakeCallRingAuthority(),
    isMailbox: @escaping @Sendable (String) async throws -> Bool = { $0 == Self.mailbox },
    funding: (any PayFunding)? = nil, isPayEnforced: @escaping @Sendable () -> Bool = { true },
    held: String? = nil
  ) -> MediatorCallSignaling {
    let correlator = ControlCorrelator()
    correlator.onAuthenticated(
      connectionID: 1,
      session: MediatorSession(nonce: "nxOV5L-Q5IU1RQVVwZqaVg", features: [.call, .iceServers]))
    let dids = FakeMediatorDidRepository()
    dids.did = "did:peer:2.EzSocket"
    let client = MediatorControlClient(
      correlator: correlator, writer: { [writer] in writer }, packer: packer,
      mediatorDidRepository: dids, lockDeadlineCheck: FakeLockDeadlineCheck(),
      mediatorDID: "did:peer:2.EzMediator")
    return MediatorCallSignaling(
      client: client, packer: packer, ringAuthority: ringAuthority,
      firstWriteHeld: { $0 == held }, introduced: { _ in true }, funding: funding,
      isPayEnforced: isPayEnforced,
      isMailbox: isMailbox, mailboxControl: control,
      mailboxPacker: mailboxSide, bringUpMailbox: { [mailboxSide] _ in mailboxSide.linkComesUp })
  }

  @Test("the TURN request and the release leave on the mailbox's link, a main DID's do not")
  func iceRequestsFollowTheirDid() async {
    let calls = signaling()

    _ = await calls.requestIceServers(from: Self.mailbox)
    await calls.release(usernames: ["u"], from: Self.mailbox)
    _ = await calls.requestIceServers(from: Self.main)
    await calls.release(usernames: ["u"], from: Self.main)

    #expect(control.requests.map(\.did) == [Self.mailbox, Self.mailbox])
  }

  @Test("nothing of a call leaves a mailbox that may not be written from yet")
  func heldMailboxSendsNothing() async {
    let peer = CallPeer(
      conversationID: "c1", ourDid: Self.mailbox, peerDid: Self.peerDid, displayName: "Ana")
    let marks = MarkRecorder()
    let calls = signaling(funding: marks, held: Self.mailbox)

    let offer = await calls.relay(
      Self.signal(.offer(rev: 1, media: [.audio], sdp: "v=0 offer")), to: peer)
    let ringing = await calls.relay(Self.signal(.ringing), to: peer)
    let grant = await calls.requestIceServers(from: Self.mailbox)
    await calls.release(usernames: ["u"], from: Self.mailbox)

    #expect(offer == .failed(.unavailable, mayBeQueued: false))
    #expect(ringing == .failed(.unavailable, mayBeQueued: false))
    #expect(grant == .refused(.notSupported))
    #expect(control.requests.isEmpty)
    #expect(marks.asked.isEmpty)
    #expect(writer.writes.isEmpty)
  }

  @Test(
    "the offer and the answer of a mailbox chat are packed by the mailbox and relayed on its link")
  func relayLeavesOnTheMailbox() async {
    let peer = CallPeer(
      conversationID: "c1", ourDid: Self.mailbox, peerDid: Self.peerDid, displayName: "Ana")
    let calls = signaling()

    let offer = await calls.relay(
      Self.signal(.offer(rev: 1, media: [.audio], sdp: "v=0 offer")), to: peer)
    let answer = await calls.relay(
      Self.signal(.answer(rev: 1, media: [.audio], sdp: "v=0 answer")), to: peer)

    #expect(offer == .acked)
    #expect(answer == .acked)
    #expect(mailboxSide.packedFrom == [Self.mailbox, Self.mailbox])
    #expect(packer.calls.isEmpty, "the main socket's pack, which refuses a mailbox, is not asked")
    #expect(control.requests.map(\.did) == [Self.mailbox, Self.mailbox])
  }

  @Test("a mailbox signal whose link does not come up is not sent, on no socket")
  func linkThatStaysDownSendsNothing() async {
    let peer = CallPeer(
      conversationID: "c1", ourDid: Self.mailbox, peerDid: Self.peerDid, displayName: "Ana")
    mailboxSide.linkComesUp = false

    let result = await signaling().relay(
      Self.signal(.offer(rev: 1, media: [.audio], sdp: "v=0 offer")), to: peer)
    let grant = await signaling().requestIceServers(from: Self.mailbox)

    #expect(result == .failed(.notSupported, mayBeQueued: false))
    #expect(grant == .refused(.notSupported))
    #expect(control.requests.isEmpty)
    #expect(writer.writes.isEmpty)
  }

  @Test("an offer marks the caller's own DID for `in`, enforced or not, and nothing else does")
  func offerFundsTheCallersMark() async {
    let peer = CallPeer(
      conversationID: "c1", ourDid: Self.mailbox, peerDid: Self.peerDid, displayName: "Ana")
    let marks = MarkRecorder()
    let free = signaling(funding: marks, isPayEnforced: { false })

    _ = await free.relay(Self.signal(.ringing), to: peer)
    #expect(marks.asked.isEmpty)

    let result = await free.relay(
      Self.signal(.offer(rev: 1, media: [.audio], sdp: "v=0")), to: peer)
    #expect(marks.asked == [PayMark(did: Self.mailbox, kind: .in)])
    #expect(result == .acked)
  }

  @Test("an offer is not relayed when the own mark cannot be put on where payments are enforced")
  func unfundedOwnDidFailsBeforeRinging() async {
    let peer = CallPeer(
      conversationID: "c1", ourDid: Self.mailbox, peerDid: Self.peerDid, displayName: "Ana")
    let offer = Self.signal(.offer(rev: 1, media: [.audio], sdp: "v=0"))

    let noToken = await signaling(funding: MarkRecorder(answer: .noToken)).relay(offer, to: peer)
    #expect(noToken == .failed(.needsSubscription, mayBeQueued: false))
    let down = await signaling(funding: MarkRecorder(answer: .unavailable)).relay(offer, to: peer)
    #expect(down == .failed(.unavailable, mayBeQueued: false))
    #expect(control.requests.isEmpty)

    let free = signaling(funding: MarkRecorder(answer: .noToken), isPayEnforced: { false })
    #expect(await free.relay(offer, to: peer) == .acked)
  }

  @Test("a relay carries the ring token as auth and names no sender")
  func relayCarriesTheRingToken() async throws {
    let peer = CallPeer(
      conversationID: "c1", ourDid: Self.mailbox, peerDid: Self.peerDid, displayName: "Ana")
    let signal = CallSignal(
      callId: "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))

    _ = await signaling().relay(signal, to: peer)

    let members = try #require(control.requests.first?.members)
    #expect(members.optString("auth") == Base64Url.encode(FakeCallRingAuthority.token))
    #expect(members["sender"] == nil)
  }

  @Test("a relay with no ring token, as Navia is closed, is not sent")
  func relayWithoutATokenIsNotSent() async {
    let peer = CallPeer(
      conversationID: "c1", ourDid: Self.mailbox, peerDid: Self.peerDid, displayName: "Ana")
    let signal = CallSignal(
      callId: "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1,
      payload: .offer(rev: 1, media: [.audio], sdp: "v=0 offer"))

    let result = await signaling(ringAuthority: FakeCallRingAuthority(token: nil))
      .relay(signal, to: peer)

    #expect(result == .failed(.notSupported, mayBeQueued: false))
    #expect(control.requests.isEmpty)
  }

  @Test("a registry that cannot say whether the DID is a mailbox sends nothing, on no socket")
  func unknownRegistryNeverReachesMain() async {
    struct Unreadable: Error {}
    let calls = signaling(isMailbox: { _ in throw Unreadable() })

    let grant = await calls.requestIceServers(from: Self.mailbox)
    await calls.release(usernames: ["u"], from: Self.mailbox)
    let peer = CallPeer(
      conversationID: "c1", ourDid: Self.mailbox, peerDid: Self.peerDid, displayName: "Ana")
    let relay = await calls.relay(
      Self.signal(.offer(rev: 1, media: [.audio], sdp: "v=0")), to: peer)

    #expect(grant == .refused(.notSupported))
    #expect(relay == .failed(.notSupported, mayBeQueued: false))
    #expect(control.requests.isEmpty)
    #expect(packer.calls.isEmpty)
    #expect(mailboxSide.packedFrom.isEmpty)
    #expect(writer.writes.isEmpty)
  }
}
