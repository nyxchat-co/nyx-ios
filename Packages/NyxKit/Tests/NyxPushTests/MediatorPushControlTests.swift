import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxPush

/// Pins `MediatorPushControl` over the real control client: it reads `push/1` off the current
/// connection, and sends each push frame as a control request that needs `push/1`, with the
/// registrar's id and body, the connection's `session` set over it. nyx-android tests its
/// `MediatorPushControl` only through `PushRegistrarTest`'s fake; these cases pin the adapter.
@Suite(.timeLimit(.minutes(1)))
struct MediatorPushControlTests {
  static let socketDID = "did:peer:2.Ez6LSsocketDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let connectionID = 4
  static let pushRegister = "https://didcomm.org/navia/1.0/push-register"

  let packer = FakeFramePacker()
  let writer = FakeConnectionWriter()
  let dids = FakeMediatorDidRepository()
  let correlator = ControlCorrelator()
  let control: MediatorPushControl

  init() {
    let writer = writer
    control = MediatorPushControl(
      client: MediatorControlClient(
        correlator: correlator, writer: { writer }, packer: packer,
        mediatorDidRepository: dids, lockDeadlineCheck: FakeLockDeadlineCheck(),
        mediatorDID: Self.mediatorDID, clock: TestClock()))
    dids.did = Self.socketDID
  }

  /// An authenticated connection whose session lists `features`, whose mediator ACKs every frame.
  private func connect(_ features: Set<MediatorFeature>) {
    correlator.onAuthenticated(
      connectionID: Self.connectionID,
      session: MediatorSession(nonce: Self.nonce, features: features))
    let correlator = correlator
    let packer = packer
    writer.answer { write in
      correlator.onAck(connectionID: write.connectionID, ids: [packer.lastID])
      return true
    }
  }

  @Test("should list push-1 only on a connection whose session lists it")
  func listsPush() {
    #expect(!control.listsPush())
    connect([])
    #expect(!control.listsPush())
    connect([.push])
    #expect(control.listsPush())
  }

  @Test("should list apns-1 only on a connection whose session lists it")
  func listsApns() {
    #expect(!control.listsApns())
    connect([.push])
    #expect(!control.listsApns())
    connect([.push, .apns])
    #expect(control.listsApns())
  }

  @Test(
    "should send the frame with its id and body, the session set over it, and hand back the ACK")
  func sendsFrame() async throws {
    // Given
    connect([.push])
    var members = JSONObject()
    members.put("platform", "apns")
    members.put("token", "00ab")

    // When
    let result = try await control.send(Self.pushRegister, members: members, id: "frame-1")

    // Then
    #expect(result == .acked)
    let frame = try #require(packer.plaintexts.last)
    #expect(packer.plaintexts.count == 1)
    #expect(frame.optString("id") == "frame-1")
    #expect(frame.optString("type") == Self.pushRegister)
    #expect(frame.optString("from") == Self.socketDID)
    let body = try #require(frame.optJSONObject("body"))
    #expect(Set(body.keys) == ["platform", "token", "session"])
    #expect(body.optString("platform") == "apns")
    #expect(body.optString("token") == "00ab")
    #expect(body.optString("session") == Self.nonce)
  }

  @Test("should write nothing on a connection whose session lists no push-1")
  func nothingWithoutPush() async throws {
    // Given
    connect([])

    // When
    let result = try await control.send(Self.pushRegister, members: JSONObject(), id: "frame-1")

    // Then
    #expect(result == .notSent(.featureNotListed))
    #expect(packer.calls.isEmpty)
    #expect(writer.writes.isEmpty)
  }
}
