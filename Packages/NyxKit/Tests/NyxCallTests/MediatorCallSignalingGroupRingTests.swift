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
/// wake"): from the root the start went from, with the token of the key the member handed us.
@Suite(.timeLimit(.minutes(1)))
struct MediatorCallSignalingGroupRingTests {
  static let root = "did:peer:2.EzOurRoot"
  static let device = "did:peer:2.EzOurDevice"
  static let member = "did:peer:2.EzMember"
  static let key = Data(0..<32)

  private struct LinkedDevice: CallDevices {
    func ourDid(_ root: String) async -> String { MediatorCallSignalingGroupRingTests.device }
    func peerDids(_ root: String) async -> [String] { [root] }
  }

  private let packer = FakeFramePacker()
  private let writer = FakeConnectionWriter()

  private func signaling() -> MediatorCallSignaling {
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
    packer.answer { _ in .packed(#"{"protected":"p","ciphertext":"c"}"#) }
    writer.answer { _ in false }
    return MediatorCallSignaling(
      client: client, packer: packer, ringAuthority: FakeCallRingAuthority(),
      isMailbox: { _ in false }, devices: LinkedDevice())
  }

  private func ring(key: Data?) async -> Bool {
    await signaling().ringGroup(
      groupId: "g1", callId: "c1", ourRoot: Self.root, member: Self.member, ringKey: key)
  }

  @Test("a member that has handed us no key is not rung")
  func noKeyNoRelay() async {
    #expect(await ring(key: nil) == false)
    #expect(packer.calls.isEmpty)
  }

  @Test("the ring goes from the root, even on a linked device, with the token of the member's key")
  func ringFromRootWithTheKeyToken() async {
    _ = await ring(key: Self.key)

    let inner = packer.calls.first
    #expect(inner?.from == Self.root)
    #expect(inner?.to == Self.member)
    let relay = packer.plaintexts.first { $0.optString("type") == CallRelay.typeRelay }
    #expect(
      relay?.optJSONObject("body")?.optString("auth")
        == Base64Url.encode(GroupCallRing.token(key: Self.key, did: Self.member)))
  }
}
