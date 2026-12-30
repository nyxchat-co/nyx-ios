import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// The main socket's two routes ("Use Tor for all chats", `docs/protocols/whistles.md`, "Transport:
/// one socket over Tor per whistle"): what an onion AUTH carries (`account`, the proof of work) and
/// a clearnet one does not, the one immediate redial a `pow_required` earns, the migration a change
/// of route is (the old socket is gone before the new dial starts), and that nothing falls back to
/// the clearnet while Tor is not ready. The port of nyx-android's `WebSocketManagerOnionRouteTest`.
@Suite(.timeLimit(.minutes(1)))
struct WebSocketManagerOnionRouteTests {
  let fixture = ManagerFixture()

  static let bitsKnown = 12
  static let bitsNew = 18
  static let offer = (known: bitsKnown, new: bitsNew)

  var socketA: FakeWebSocketTransport { fixture.socketA }
  var socketB: FakeWebSocketTransport { fixture.socketB }

  /// A connecting manager on the onion route, whose first socket is dialled.
  func onionManager() async throws -> WebSocketManager {
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    fixture.routeStore.setLevel(.tor)
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    return manager
  }

  /// The body of the latest AUTH, once `count` have been packed.
  func authBody(count: Int = 1) async throws -> JSONObject {
    try #require(await waitUntil { fixture.authPacks.count >= count }, "no AUTH packed")
    let auth = try #require(fixture.authPacks.last)
    return try #require(try JSONObject(parsing: auth.plaintext).optJSONObject("body"))
  }

  @Test("an onion AUTH names the main account and carries the proof, at the new bits at first")
  func onionAuth() async throws {
    let manager = try await onionManager()

    fixture.openWithHello(socketA, pow: Self.offer)

    let body = try await authBody()
    #expect(body.optString("account") == "main")
    #expect(body.optJSONObject("pow")?.optLong("n") == Int64(FakePowSolver.counter))
    #expect(body.optString("challenge") == ManagerFixture.challenge)
    #expect(
      fixture.solver.solves == [
        .init(nonceLength: 16, did: ManagerFixture.socketDID, bits: Self.bitsNew)
      ])
    #expect(fixture.dialer.opened == [.onion])
    manager.disconnect()
  }

  @Test("a clearnet AUTH carries neither the account nor a proof, though the hello offers one")
  func clearnetAuth() async throws {
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)

    fixture.openWithHello(socketA, pow: Self.offer)

    let body = try await authBody()
    #expect(!body.has("account"))
    #expect(!body.has("pow"))
    #expect(fixture.solver.solves.isEmpty)
    manager.disconnect()
  }

  @Test(
    "an AUTH acknowledged over onion marks the account accepted, and the next offers the known bits"
  )
  func acceptedOverOnion() async throws {
    let manager = try await onionManager()
    fixture.openWithHello(socketA, pow: Self.offer)
    try #require(await waitUntil { socketA.sent.contains(ManagerFixture.packedAuth) })
    #expect(!fixture.routeStore.onionEstablished)

    fixture.deliverAuthAck(socketA, authID: try fixture.latestAuthID())
    try #require(await waitUntil { manager.isConnected })
    #expect(fixture.routeStore.onionEstablished)
    #expect(fixture.dialer.authentications == 1)

    manager.onRouteChanged()
    try await fixture.waitForDials(2)
    fixture.openWithHello(socketB, challenge: "bmV4dC1jaGFsbGVuZ2U", pow: Self.offer)
    try #require(await waitUntil { fixture.solver.solves.count == 2 })
    #expect(fixture.solver.solves.map(\.bits) == [Self.bitsNew, Self.bitsKnown])
    manager.disconnect()
  }

  @Test("an AUTH acknowledged over the clearnet does not mark the onion route accepted")
  func acceptedOverClearnet() async throws {
    let manager = try await fixture.authenticatedManager()

    #expect(manager.isConnected)
    #expect(!fixture.routeStore.onionEstablished)
    manager.disconnect()
  }

  @Test(
    "a hello that offers another algorithm, more bits than the cap or none is not answered",
    arguments: [
      (pow: Optional(offer), alg: "scrypt"),
      (pow: Optional((known: 12, new: AppConstants.Whistle.powMaxBits + 1)), alg: "sha256"),
      (pow: Optional<(known: Int, new: Int)>.none, alg: "sha256"),
    ])
  func unansweredOffer(pow: (known: Int, new: Int)?, alg: String) async throws {
    let manager = try await onionManager()

    fixture.openWithHello(socketA, pow: pow, alg: alg)
    try await fixture.waitForReconnectScheduled()

    #expect(fixture.authPacks.isEmpty)
    #expect(fixture.solver.solves.isEmpty)
    #expect(!manager.isConnected)
    manager.disconnect()
  }

  @Test("a solver that fails ends the attempt: no AUTH goes out without a proof")
  func failingSolver() async throws {
    fixture.solver.failing()
    let manager = try await onionManager()

    fixture.openWithHello(socketA, pow: Self.offer)
    try await fixture.waitForReconnectScheduled()

    #expect(fixture.authPacks.isEmpty)
    manager.disconnect()
  }

  @Test("pow_required clears the accepted mark and redials once at once, at the new bits")
  func powRequiredRedialsOnce() async throws {
    let manager = try await onionManager()
    fixture.routeStore.setOnionEstablished(true)
    fixture.openWithHello(socketA, pow: Self.offer)
    try #require(await waitUntil { socketA.sent.contains(ManagerFixture.packedAuth) })

    socketA.emit(.text("pow_required"))
    try await fixture.waitForDials(2)

    #expect(!fixture.routeStore.onionEstablished)
    #expect(socketA.cancelled)
    fixture.openWithHello(socketB, challenge: "bmV4dC1jaGFsbGVuZ2U", pow: Self.offer)
    try #require(await waitUntil { fixture.solver.solves.count == 2 })
    #expect(fixture.solver.solves.map(\.bits) == [Self.bitsKnown, Self.bitsNew])
    manager.disconnect()
  }

  @Test("a second pow_required before any AUTH is acknowledged goes through the backoff")
  func secondPowRequiredBacksOff() async throws {
    let manager = try await onionManager()
    fixture.openWithHello(socketA, pow: Self.offer)
    try #require(await waitUntil { socketA.sent.contains(ManagerFixture.packedAuth) })
    socketA.emit(.text("pow_required"))
    try await fixture.waitForDials(2)
    fixture.openWithHello(socketB, challenge: "bmV4dC1jaGFsbGVuZ2U", pow: Self.offer)
    try #require(await waitUntil { socketB.sent.contains(ManagerFixture.packedAuth) })

    socketB.emit(.text("pow_required"))
    try await fixture.waitForReconnectScheduled()

    #expect(fixture.connecting.dials == 2)
    fixture.clock.advance(by: .seconds(2))
    try await fixture.waitForDials(3)
    manager.disconnect()
  }

  @Test("pow_required means nothing to a clearnet socket")
  func powRequiredOnClearnet() async throws {
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)

    socketA.emit(.text("pow_required"))
    fixture.clock.advance(by: .seconds(60))

    #expect(fixture.connecting.dials == 1)
    #expect(!socketA.cancelled)
    manager.disconnect()
  }

  @Test("with Tor not ready no try is counted as failed: it is asked again after a second")
  func torNotReady() async throws {
    fixture.dialer.torReady(false)
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    fixture.routeStore.setLevel(.tor)
    let manager = fixture.manager()
    manager.connect()

    // The backoff would be 2 s and then 4 s by the third try
    for tries in 1...3 {
      try #require(await waitUntil { fixture.dialer.attempts.count == tries })
      try await fixture.waitForSleepers(1)
      #expect(fixture.clock.deadlines == [fixture.clock.now.advanced(by: .seconds(1))])
      fixture.dialer.torReady(tries == 3)
      fixture.clock.advance(by: .seconds(1))
    }

    try await fixture.waitForDials(1)
    #expect(fixture.dialer.attempts == [0, 0, 0, 0])
    #expect(fixture.dialer.opened == [.onion])
    manager.disconnect()
  }

  @Test("a lock ends the wait for Tor")
  func lockEndsTheWaitForTor() async throws {
    fixture.dialer.torReady(false)
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    fixture.routeStore.setLevel(.tor)
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForSleepers(1)

    manager.disconnect()

    #expect(await waitUntil { fixture.clock.sleeperCount == 0 })
    #expect(fixture.dialer.attempts == [0])
  }

  @Test("turning Tor on cancels the clearnet socket before the onion dial starts")
  func turningOn() async throws {
    let manager = try await fixture.authenticatedManager()

    fixture.routeStore.setLevel(.tor)
    manager.onRouteChanged()
    try await fixture.waitForDials(2)

    #expect(socketA.cancelled)
    #expect(!manager.isConnected)
    #expect(fixture.dialer.opened == [.clearnet, .onion])
    manager.disconnect()
  }

  @Test("turning Tor off cancels the onion socket and dials the clearnet at once")
  func turningOff() async throws {
    let manager = try await onionManager()
    fixture.openWithHello(socketA, pow: Self.offer)
    try #require(await waitUntil { socketA.sent.contains(ManagerFixture.packedAuth) })
    fixture.deliverAuthAck(socketA, authID: try fixture.latestAuthID())
    try #require(await waitUntil { manager.isConnected })
    fixture.routeStore.setLevel(.standard)

    manager.onRouteChanged()
    try await fixture.waitForDials(2)

    #expect(socketA.cancelled)
    #expect(fixture.dialer.opened == [.onion, .clearnet])
    manager.disconnect()
  }

  @Test("a dial made ready for the old route is abandoned when the route changed before it opened")
  func abandonedDial() async throws {
    let hold = fixture.dialer.holdPrepares()
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.connect()
    try #require(await waitUntil { fixture.dialer.attempts.count == 1 })

    fixture.routeStore.setLevel(.tor)
    manager.onRouteChanged()
    try #require(await waitUntil { fixture.dialer.attempts.count == 2 })
    hold.complete(())
    try await fixture.waitForDials(1)

    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.dialer.opened == [.onion])
    manager.disconnect()
  }

  @Test("a change of route with no connection wanted dials nothing")
  func noConnectionWanted() async throws {
    let manager = fixture.manager()

    fixture.routeStore.setLevel(.tor)
    manager.onRouteChanged()
    fixture.clock.advance(by: .seconds(60))

    #expect(fixture.dialer.attempts.isEmpty)
  }

  @Test("a disconnect ends the dialer's session once and dials nothing after it")
  func disconnectEndsTheSession() async throws {
    let manager = try await onionManager()

    manager.disconnect()
    fixture.clock.advance(by: .seconds(60))

    #expect(fixture.dialer.sessionsEnded == 1)
    #expect(fixture.connecting.dials == 1)
  }

  @Test("the connection is being attempted from the dial's start until a disconnect")
  func isDialling() async throws {
    let manager = try await onionManager()
    #expect(manager.isDialling)

    manager.disconnect()

    #expect(!manager.isDialling)
  }
}
