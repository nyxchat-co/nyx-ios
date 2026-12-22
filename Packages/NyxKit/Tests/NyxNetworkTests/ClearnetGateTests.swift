import Foundation
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// `ClearnetGate`: while the main account's route is Tor a clearnet session sends nothing, and the
/// session built before the turning stops with it. The port of nyx-android's `ClearnetGateTest`.
@Suite(.timeLimit(.minutes(1)))
struct ClearnetGateTests {
  @Test("a request passes while the route is the clearnet and is refused once it is Tor")
  func followsTheRoute() throws {
    let store = MediatorRouteStore.chosen()
    let gate = ClearnetGate(route: store)

    try gate.check()
    store.setLevel(.tor)

    #expect(throws: ClearnetRefusedError.self) { try gate.check() }
  }

  @Test("the pinned session dials nothing while the route is Tor")
  func pinnedSocketRefused() async throws {
    let session = PinnedSession(
      pinning: ServerTrustPinning(), configuration: NetworkConfig.sessionConfiguration(),
      gate: ClearnetGate(torRoute: { true }), requiresPinnedHost: true)
    defer { session.invalidate() }
    let url = try #require(URL(string: "wss://mediator.example/ws"))

    var events: [WebSocketEvent] = []
    for await event in session.connect(to: url).events { events.append(event) }

    #expect(events == [.failed(reason: "All chats go through Tor")])
  }
}
