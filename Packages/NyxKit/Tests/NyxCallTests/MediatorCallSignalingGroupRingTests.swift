import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxCall
@testable import NyxNetwork

/// The ring a group call's starter sends each member (`docs/protocols/group-calls.md`, "Ring
/// wake"): from the DID the start went from, with the token of the key the member handed us.
@Suite(.timeLimit(.minutes(1)))
struct MediatorCallSignalingGroupRingTests {
  static let root = "did:peer:2.EzOurRoot"
  static let device = "did:peer:2.EzOurDevice"
  static let member = "did:peer:2.EzMember"
  static let key = Data(0..<32)

  private struct LinkedDevice: CallDevices {
    var ours: String? = MediatorCallSignalingGroupRingTests.device
    var allowed = true
    func mayCall(from wireDid: String) async -> Bool { allowed }
    func peerDids(_ root: String) async -> [String] { [root] }
    func ourDid(_ root: String) async -> String? { ours }
  }

  private let packer = FakeFramePacker()
  private let writer = FakeConnectionWriter()

  /// What becomes of a relay.
  enum Outcome: Sendable, CaseIterable {
    case noConnection, notWritten, lost, stale, refused, taken
  }

  private func signaling(
    _ outcome: Outcome = .notWritten, ours: String? = MediatorCallSignalingGroupRingTests.device,
    mailbox: String? = nil, allowed: Bool = true
  ) -> MediatorCallSignaling {
    let correlator = ControlCorrelator()
    if outcome != .noConnection {
      correlator.onAuthenticated(
        connectionID: 1,
        session: MediatorSession(nonce: "nxOV5L-Q5IU1RQVVwZqaVg", features: [.call, .iceServers]))
    }
    let dids = FakeMediatorDidRepository()
    dids.did = "did:peer:2.EzSocket"
    let client = MediatorControlClient(
      correlator: correlator, writer: { [writer] in writer }, packer: packer,
      mediatorDidRepository: dids, lockDeadlineCheck: FakeLockDeadlineCheck(),
      mediatorDID: "did:peer:2.EzMediator")
    packer.answer { _ in .packed(#"{"protected":"p","ciphertext":"c"}"#) }
    writer.answer { [correlator] _ in
      switch outcome {
      case .noConnection, .notWritten: return false
      case .lost: correlator.onConnectionEnded(connectionID: 1)
      case .stale:
        correlator.onNack(
          connectionID: 1, ids: ["relay"], code: .staleSession, retryAfterSeconds: nil)
      case .refused:
        correlator.onNack(
          connectionID: 1, ids: ["relay"], code: .notCallable, retryAfterSeconds: nil)
      case .taken: correlator.onAck(connectionID: 1, ids: ["relay"])
      }
      return true
    }
    return MediatorCallSignaling(
      client: client, packer: packer, ringAuthority: FakeCallRingAuthority(),
      firstWriteHeld: { _ in false }, introduced: { _ in true },
      isMailbox: { $0 == mailbox }, devices: LinkedDevice(ours: ours, allowed: allowed),
      newID: { "relay" })
  }

  @Test(
    "a ring and its cancel go from the DID this device speaks as, with the token of the member's key",
    arguments: [true, false])
  func fromOurDidWithTheKeyToken(cancels: Bool) async {
    let ring = GroupStartRinger.Ring(
      groupId: "g1", callId: "c1", ourRoot: Self.root, member: Self.member, key: Self.key)
    if cancels {
      _ = await signaling().cancelGroupRing(ring)
    } else {
      #expect(await !signaling().ringGroup(ring, ttlS: 31))
    }

    let inner = packer.calls.first
    #expect(inner?.from == Self.device)
    #expect(inner?.to == Self.member)
    let relays = packer.plaintexts.filter { $0.optString("type") == CallRelay.typeRelay }
    #expect(relays.count == 1)
    let body = relays.first?.optJSONObject("body")
    #expect(
      body?.optString("auth")
        == Base64Url.encode(GroupCallRing.token(key: Self.key, did: Self.member)))
    #expect(body?.optLong("ttl_s") == (cancels ? 60 : 31))
    #expect(body?.optJSONObject("wake")?.optString("kind") == (cancels ? "cancel" : "ring"))
  }

  @Test(
    "no ring leaves a device with no DID of its own in the group, one that speaks from a mailbox, or one no call is taken from",
    arguments: [(nil, nil, true), (device, device, true), (device, nil, false)]
      as [(String?, String?, Bool)])
  func noRing(ours: String?, mailbox: String?, allowed: Bool) async {
    let ring = GroupStartRinger.Ring(
      groupId: "g1", callId: "c1", ourRoot: Self.root, member: Self.member, key: Self.key)

    let signaling = signaling(.taken, ours: ours, mailbox: mailbox, allowed: allowed)
    #expect(await !signaling.ringGroup(ring, ttlS: 31))
    #expect(packer.calls.isEmpty)
  }

  @Test(
    "a cancel is worth another attempt without a connection or an answer, and not after a refusal",
    arguments: Outcome.allCases)
  func cancelAnswered(outcome: Outcome) async {
    let ring = GroupStartRinger.Ring(
      groupId: "g1", callId: "c1", ourRoot: Self.root, member: Self.member, key: Self.key)
    let answered = await signaling(outcome).cancelGroupRing(ring)
    #expect(answered == [.refused, .taken].contains(outcome))
  }

  @Test(
    "a ring that went out with no answer counts as taken, so that its cancel follows",
    arguments: Outcome.allCases)
  func ringTaken(outcome: Outcome) async {
    let ring = GroupStartRinger.Ring(
      groupId: "g1", callId: "c1", ourRoot: Self.root, member: Self.member, key: Self.key)
    let taken = await signaling(outcome).ringGroup(ring, ttlS: 31)
    #expect(taken == [.lost, .taken].contains(outcome))
  }
}
