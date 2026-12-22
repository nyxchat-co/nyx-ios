import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `MediatorInviteSlots` over the real control client: a slot frame of a mailbox DID leaves on that
/// mailbox's own link, never on the main socket.
@Suite(.timeLimit(.minutes(1)))
struct MediatorInviteSlotsTests {
  private static let did = "did:peer:2.EzMailbox"

  private final class RecordingControl: WhistleControl, @unchecked Sendable {
    private let lock = NSLock()
    private var types: [String] = []
    var sent: [String] { lock.withLock { types } }

    func request(
      whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
      id: String?, timeout: Duration
    ) async throws -> ControlReply {
      lock.withLock { types.append(whistleDid) }
      return ControlReply(result: .notSent(.notConnected), connectionId: 0)
    }

    func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
  }

  @Test("a mailbox DID's slot frames go to its own link and none reaches the main socket")
  func mailboxFramesStayOnTheirLink() async throws {
    let packer = FakeFramePacker()
    let correlator = ControlCorrelator()
    correlator.onAuthenticated(
      connectionID: 1, session: MediatorSession(nonce: "nxOV5L-Q5IU1RQVVwZqaVg", features: [.slot]))
    let control = RecordingControl()
    let slots = MediatorInviteSlots(
      controlClient: MediatorControlClient(
        correlator: correlator, writer: { FakeConnectionWriter() }, packer: packer,
        mediatorDidRepository: FakeMediatorDidRepository(did: "did:peer:2.EzSocket"),
        lockDeadlineCheck: FakeLockDeadlineCheck(), mediatorDID: "did:peer:2.EzMediator",
        clock: TestClock()),
      channel: control, isMailbox: { $0 == Self.did })

    _ = try await slots.drop(did: Self.did, id: "AAAAAAAAAAAAAAAAAAAAAA")
    _ = try await slots.take(id: "AAAAAAAAAAAAAAAAAAAAAA", claim: Data(count: 16), via: Self.did)

    #expect(control.sent == [Self.did, Self.did])
    #expect(packer.calls.isEmpty)
  }
}
