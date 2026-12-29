import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `NaviaControlWire` for a whistle account: its frames go on the whistle's own link and never on
/// the main socket, a link that is down holds the row, and the mediator's answers map as they do
/// for the main socket's.
@Suite(.timeLimit(.minutes(1)))
struct NaviaControlWireWhistleTests {
  static let whistleDid = "did:peer:2.Ez6LSwhistle"
  static let mainDid = "did:peer:2.Ez6LSmain"
  static let peerDid = "did:peer:2.Ez6LSpeer"
  static let envelope = #"{"id":"c-1","type":"t","body":{}}"#

  let navia = FakeMessageNavia()
  let socket = FakeWebSocketRepository(connected: true)
  let wire = FakeWhistleWire()
  let control: NaviaControlWire

  init() {
    control = NaviaControlWire(
      navia: navia, webSocketRepository: socket, whistleWire: wire, log: NyxLog(.chat))
    navia.answer { _ in "packed" }
    wire.carry(Self.whistleDid, up: true)
  }

  @Test("a frame from a whistle account leaves on its link, packs nothing and uses no socket")
  func whistleFrameLeavesOnTheLink() async throws {
    let result = try await control.send(
      envelope: Self.envelope, from: Self.whistleDid, to: Self.peerDid)

    #expect(result == .acked)
    #expect(
      wire.sent.map { [$0.whistleDid, $0.to, $0.envelope] } == [
        [Self.whistleDid, Self.peerDid, Self.envelope]
      ])
    #expect(wire.sent.first?.openNavia == false)
    #expect(navia.packs.isEmpty)
    #expect(socket.calls.isEmpty)
  }

  @Test("a whistle's link that is down holds the row and wakes the link")
  func downLinkHolds() async throws {
    wire.carry(Self.whistleDid, up: false)

    let result = try await control.send(
      envelope: Self.envelope, from: Self.whistleDid, to: Self.peerDid)

    #expect(result == .held)
    #expect(wire.calls.contains(.wake(Self.whistleDid)))
    #expect(socket.calls.isEmpty)
  }

  @Test("the answers of the mediator map to the wire results of the main socket's")
  func answersMap() async throws {
    let cases: [(AckResult, WireResult)] = [
      (.acked, .acked), (.timedOut, .unconfirmed), (.unpaidAgain, .unconfirmed),
      (.notConnected, .held), (.failed(reason: "x"), .held),
      (.nacked(code: .replayed, retryAfterSeconds: nil), .acked),
      (.nacked(code: .forbidden, retryAfterSeconds: nil), .refused),
      (.nacked(code: .staleSession, retryAfterSeconds: nil), .unconfirmed),
      (.nacked(code: .paymentRequired, retryAfterSeconds: nil), .unpaid),
      (.nacked(code: .rateLimited, retryAfterSeconds: 5), .held),
    ]
    for (answer, expected) in cases {
      wire.answer = answer
      let result = try await control.send(
        envelope: Self.envelope, from: Self.whistleDid, to: Self.peerDid)
      #expect(result == expected, "\(answer)")
    }
  }

  @Test("a frame from a main account goes through Navia and the socket, and the links see none")
  func mainFrameKeepsTheSocket() async throws {
    let result = try await control.send(
      envelope: Self.envelope, from: Self.mainDid, to: Self.peerDid)

    #expect(result == .acked)
    #expect(navia.receiptPacks.map(\.from) == [Self.mainDid])
    #expect(!socket.calls.isEmpty)
    #expect(wire.sent.isEmpty)
  }
}
