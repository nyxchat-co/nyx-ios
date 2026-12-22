import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The background rule, the network state across sessions, the connection's session, the write on
/// a known connection and the control client end to end, of `WebSocketManagerConnectionTests`.
extension WebSocketManagerConnectionTests {
  static let pushRegisterType = "https://didcomm.org/navia/1.0/push-register"
  static let grantType = "https://didcomm.org/navia/1.0/blob-upload-grant"

  /// The nonce of the first connection's session, navia-server's own fixture.
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let nextNonce = "Qm9ndXMtbmV4dC1ub25jZQ"

  /// The session object of an AUTH ACK: `nonce` and the `features` it lists.
  static func sessionJSON(_ nonce: String, _ features: String...) -> String {
    #"{"nonce":"\#(nonce)","features":[\#(features.map { "\"\($0)\"" }.joined(separator: ","))]}"#
  }

  /// A direct frame as the mediator writes it: a bare JWE object, which goes to the control stage.
  static func directFrame(_ tag: String) -> String {
    #"{"protected":"eyJ","ciphertext":"\#(tag)"}"#
  }

  /// Stubs Navia to unpack `frame` to a frame of the mediator's own, sent to the socket DID.
  func stubMediatorFrame(_ frame: String, type: String, body: String) {
    fixture.navia.stubUnpack(
      frame, to: ManagerFixture.message(id: "mediator-frame-\(frame)", type: type, body: body))
  }

  /// Hands `socket` the mediator's direct `type` frame with `body`, as a bare JWE object tagged
  /// `tag`.
  func deliverDirect(_ socket: FakeWebSocketTransport, tag: String, type: String, body: String) {
    stubMediatorFrame(Self.directFrame(tag), type: type, body: body)
    socket.emit(.text(Self.directFrame(tag)))
  }

  /// The connection the control plane has on record.
  func currentConnection(sourceLocation: SourceLocation = #_sourceLocation) throws
    -> MediatorConnection
  {
    try #require(
      fixture.correlator.connection, "no connection on record", sourceLocation: sourceLocation)
  }

  /// How many of the mediator's ACKs were counted so far.
  var countedAcks: Int { fixture.logCount("ACK received from server") }

  // MARK: - The background rule

  @Test("should dial at once at the next foregrounding after a socket lost in the background")
  func dialAtTheNextForegrounding() async throws {
    // Given - a socket lost in the background, its redial withheld
    let manager = try await fixture.authenticatedManager()
    fixture.foreground = false
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .seconds(120))
    try await fixture.waitForLog("App in the background - dial paused until it returns")
    #expect(fixture.connecting.dials == 1)

    // When - the app comes back, and the liveness monitor checks the connection
    fixture.foreground = true
    let returnedAt = fixture.clock.now
    manager.checkLiveness(backgroundFor: .seconds(120))

    // Then
    try await fixture.waitForDials(2)
    #expect(fixture.clock.now == returnedAt)
  }

  @Test(
    "should keep the dial paused in the background with no call engaged after the foreground reported the network lost"
  )
  func backgroundPauseAfterALoss() async throws {
    // Given - a socket on network 1, whose loss the foreground reports: the socket is cancelled
    // and the dial pauses
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    manager.onDefaultNetworkChanged(nil)
    try await fixture.waitForLog("No usable network - dial paused until one is reported")
    fixture.clock.advance(by: .seconds(60))

    // When - the app leaves the foreground, and the socket is asked for
    fixture.foreground = false
    manager.connect()
    try await fixture.waitForLog("App in the background - dial paused until it returns")
    fixture.clock.advance(by: .seconds(60))

    // Then - decision A: nothing dials in the background
    #expect(fixture.connecting.dials == 1)
  }

  @Test("should end a backoff that runs out after the app left the foreground before its attempt")
  func backoffEndsInTheBackground() async throws {
    // Given - a reconnect waiting out its backoff, the app still in the foreground
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForReconnectScheduled(1)

    // When - the app leaves the foreground before the backoff runs out
    fixture.foreground = false
    fixture.clock.advance(by: .seconds(60))
    try await fixture.waitForLog("App in the background - dial paused until it returns")

    // Then - the waiting reconnect ended without an attempt
    #expect(fixture.connecting.dials == 1)
    #expect(fixture.authPacks.count == 1)
    #expect(!manager.isConnected)
  }

  @Test("should leave an authenticated socket working when the app leaves the foreground")
  func socketCarriesOnInTheBackground() async throws {
    // Given
    let manager = try await fixture.authenticatedManager()

    // When - the app stays in the background for ten minutes
    fixture.foreground = false
    fixture.clock.advance(by: .seconds(600))

    // Then - decision B: the socket opened in the foreground carries on until the lock
    #expect(manager.isConnected)
    #expect(!socketA.cancelled)
    #expect(socketA.closes.isEmpty)
    #expect(fixture.connecting.dials == 1)
  }

  // MARK: - Network state across sessions

  @Test("should not let a loss recorded in the last session pause the first dial of the next")
  func lossOfTheLastSession() async throws {
    // Given - the default network was lost during the session that the lock then ended
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    manager.onDefaultNetworkChanged(nil)
    manager.disconnect()

    // When - the next PIN connects before any network is reported
    manager.connect()

    // Then - it dials as a fresh process would, with the network unknown
    try await fixture.waitForDials(2)
  }

  @Test(
    "should not redial the new session's socket when the default network changed between sessions")
  func networkChangedBetweenSessions() async throws {
    // Given - session 1 knew network 1 as the default, and ended
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    manager.disconnect()

    // When - session 2 dials before any report, and then network 2 is reported as the default
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try #require(await waitUntil { manager.activeJobCount == 1 })

    // Then - the new socket adopts network 2 instead of being redialled off a stale network 1
    #expect(fixture.connecting.dials == 1)
    #expect(socketA.closes.isEmpty)
    #expect(manager.isConnected)
  }

  @Test("should forget a blocked status when the session ends")
  func blockForgottenAtTheSessionEnd() async throws {
    // Given - the app's traffic was blocked when the lock ended the session
    let manager = fixture.manager()
    manager.onDefaultNetworkBlockedChanged(true)
    manager.disconnect()

    // When - the next PIN connects; the system reports the current status only after the callback
    // is registered again
    manager.connect()

    // Then
    try await fixture.waitForDials(1)
  }

  // MARK: - The connection's session

  @Test("should publish the session of the connection AUTH ACK before isConnected turns true")
  func sessionBeforeIsConnected() async throws {
    // Given - an observer that reads the control plane's connection the moment isConnected flips
    let manager = fixture.manager()
    let correlator = fixture.correlator
    let seenAtTheFlip = Task {
      for await connected in manager.observeIsConnected() where connected {
        return correlator.connection
      }
      return nil
    }
    manager.connect()
    try await fixture.waitForDials(1)

    // When - the mediator ACKs the AUTH with the session navia-server 1.2.8 sends
    try await fixture.openAndAuthenticate(
      socketA, manager, session: Self.sessionJSON(Self.nonce, "blob/1", "push/1"))

    // Then - the session was on record when the connection became usable
    #expect(manager.isConnected)
    let expected = MediatorSession(nonce: Self.nonce, features: [.blob, .push])
    #expect(await seenAtTheFlip.value?.session == expected)
    #expect(try currentConnection().session == expected)
  }

  @Test(
    "should authenticate and publish a connection without a session when the AUTH ACK has only ids")
  func connectionWithoutASession() async throws {
    // When - an older mediator ACKs the AUTH
    let manager = try await fixture.authenticatedManager()

    // Then
    #expect(manager.isConnected)
    #expect(try currentConnection().session == nil)
  }

  @Test("should publish a session that lists no feature, as navia-server 1_2_8 sends")
  func sessionWithNoFeature() async throws {
    _ = try await fixture.authenticatedManager(session: Self.sessionJSON(Self.nonce))

    #expect(try currentConnection().session == MediatorSession(nonce: Self.nonce, features: []))
    #expect(try !MediatorFeature.allCases.contains { try currentConnection().lists($0) })
  }

  @Test("should take the session only from the ACK that names the connection AUTH id")
  func sessionOnlyFromTheAuthAck() async throws {
    // Given - the AUTH is on the wire
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)

    // When - a mediator ACK naming another id arrives first with a session, then the AUTH ACK with
    // ids alone, then another ACK with a session
    deliverDirect(
      socketA, tag: "early", type: ManagerFixture.ackType,
      body: #"{"ids":["other-id"],"session":\#(Self.sessionJSON("early-nonce", "push/1"))}"#)
    try #require(await waitUntil { countedAcks == 1 })
    fixture.deliverAuthAck(socketA, authID: try fixture.latestAuthID())
    try #require(await waitUntil { manager.isConnected })
    deliverDirect(
      socketA, tag: "late", type: ManagerFixture.ackType,
      body: #"{"ids":["probe-id"],"session":\#(Self.sessionJSON("late-nonce", "push/1"))}"#)
    try #require(await waitUntil { countedAcks == 3 })

    // Then - the connection has no session
    #expect(manager.isConnected)
    #expect(try currentConnection().session == nil)
  }

  @Test(
    "should take no session from an ACK naming the connection AUTH id that arrives as a queued delivery"
  )
  func noSessionFromAQueuedAck() async throws {
    // Given - the AUTH is on the wire
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)

    // When - an ACK from the mediator's DID naming the AUTH id, with a session, arrives as a queued
    // delivery, and then the mediator's direct AUTH ACK with ids alone
    let authID = try fixture.latestAuthID()
    stubMediatorFrame(
      "queued-auth-ack", type: ManagerFixture.ackType,
      body: #"{"ids":["\#(authID)"],"session":\#(Self.sessionJSON("queued-nonce", "push/1"))}"#)
    socketA.emit(.text(#"{"delivery_id":"delivery-auth","json":"queued-auth-ack"}"#))
    try await fixture.waitForLog("ACK ignored: arrived as a queued delivery")
    #expect(!manager.isConnected, "a queued ACK authenticated the connection")
    fixture.deliverAuthAck(socketA, authID: authID)

    // Then - the direct ACK authenticated the connection, which has no session
    try #require(await waitUntil { manager.isConnected })
    #expect(try currentConnection().session == nil)
  }

  @Test("should keep the AUTH ACK's session when a later ACK carries another")
  func laterSessionIgnored() async throws {
    // Given
    _ = try await fixture.authenticatedManager(session: Self.sessionJSON(Self.nonce, "push/1"))

    // When - an advertise's ACK arrives with a session it should not carry
    deliverDirect(
      socketA, tag: "late", type: ManagerFixture.ackType,
      body: #"{"ids":["advertise-id"],"session":\#(Self.sessionJSON("late-nonce", "blob/1"))}"#)
    try #require(await waitUntil { countedAcks == 2 })

    // Then
    #expect(
      try currentConnection().session == MediatorSession(nonce: Self.nonce, features: [.push]))
  }

  @Test(
    "should authenticate through an AUTH ACK sent as a bare JWE object while the main decode stage is still unpacking a delivery"
  )
  func authAckBesideASlowDelivery() async throws {
    // Given - a queued delivery whose unpack outlasts the AUTH budget, received before the AUTH ACK
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    fixture.packer.answer { call in
      .packed(call.openNavia ? ManagerFixture.packedAuth : Self.packedDeliveryAck)
    }
    let manager = fixture.manager()
    let handled = Timeline()
    manager.addMessageHandler(id: "test-handler") { json in handled.record(json) }
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)
    let deliveryFrame = fixture.stubDelivery(
      unpack: AppConstants.Mediator.authAckTimeout + .seconds(5))
    socketA.emit(.text(deliveryFrame))
    try await fixture.waitForSleepers(2)

    // When - the mediator's AUTH ACK arrives behind it in the shape the mediator writes it
    fixture.deliverAuthAck(
      socketA, authID: try fixture.latestAuthID(),
      session: Self.sessionJSON(Self.nonce, "push/1"), ackFrame: Self.directFrame("auth-ack"))

    // Then - the connection is usable while the delivery still decodes
    try #require(await waitUntil { manager.isConnected })
    #expect(try currentConnection().session?.nonce == Self.nonce)
    #expect(handled.events.isEmpty)

    // ...and the delivery is still applied once decoded, on the same socket
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: AppConstants.Mediator.authAckTimeout + .milliseconds(5_001))
    try #require(await waitUntil { socketA.sent.contains(Self.packedDeliveryAck) })
    #expect(handled.events.count == 1)
    #expect(fixture.connecting.dials == 1)
  }

  @Test("should clear the connection and fail control waiters on disconnect")
  func controlWaitersFailOnDisconnect() async throws {
    // Given
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let waiter = try #require(
      fixture.correlator.register(connectionID: try currentConnection().id, id: "req-1"))

    // When
    manager.disconnect()

    // Then
    #expect(fixture.correlator.connection == nil)
    #expect(waiter.completedValue == .connectionLost)
  }

  @Test("should clear the connection and fail control waiters when the socket drops")
  func controlWaitersFailOnADrop() async throws {
    // Given
    _ = try await fixture.authenticatedManager(session: Self.sessionJSON(Self.nonce, "push/1"))
    let waiter = try #require(
      fixture.correlator.register(connectionID: try currentConnection().id, id: "req-1"))

    // When
    socketA.emit(.failed(reason: "connection reset"))

    // Then
    try #require(await waitUntil { fixture.correlator.connection == nil })
    try #require(await waitUntil { waiter.completedValue != nil })
    #expect(waiter.completedValue == .connectionLost)
  }

  @Test("should clear the connection and fail control waiters on a liveness redial")
  func controlWaitersFailOnAProbeRedial() async throws {
    // Given
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let waiter = try #require(
      fixture.correlator.register(connectionID: try currentConnection().id, id: "req-1"))

    // When - the probe goes unanswered
    manager.checkLiveness()
    try await waitForProbe(socketA)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)

    // Then
    try #require(await waitUntil { socketA.cancelled })
    #expect(fixture.correlator.connection == nil)
    #expect(waiter.completedValue == .connectionLost)
  }

  @Test("should publish the next connection's own nonce after a reconnect")
  func nextConnectionsNonce() async throws {
    // Given - socket A authenticated with one session, then dropped
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let first = try currentConnection()
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)

    // When - socket B authenticates with a session of its own
    try await fixture.openAndAuthenticate(
      socketB, manager, session: Self.sessionJSON(Self.nextNonce, "push/1"))

    // Then
    let next = try currentConnection()
    #expect(first.id != next.id)
    #expect(next.session == MediatorSession(nonce: Self.nextNonce, features: [.push]))
  }

  @Test("should publish no connection for the AUTH ACK of a superseded connection")
  func noConnectionForASupersededAuthAck() async throws {
    // Given - socket A's AUTH is on the wire, A drops, and socket B is dialled
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)
    let authIDOfA = try fixture.latestAuthID()
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForLog("AUTH result arrived for a superseded connection")
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)

    // When - A's AUTH ACK, with a session, is decoded only now, tagged with A's connection
    stubMediatorFrame(
      Self.directFrame("auth-ack-a"), type: ManagerFixture.ackType,
      body: #"{"ids":["\#(authIDOfA)"],"session":\#(Self.sessionJSON(Self.nonce, "push/1"))}"#)
    manager.onInboundFrame(Self.directFrame("auth-ack-a"), generation: 1)
    try #require(await waitUntil { countedAcks == 1 })

    // Then
    #expect(!manager.isConnected)
    #expect(fixture.correlator.connection == nil)
  }

  @Test("should publish no connection for an AUTH ACK decoded as its socket dropped on its own")
  func noConnectionForAnAuthAckOfADroppedSocket() async throws {
    // Given - socket A fails right after the mediator's ACK completed its AUTH waiter, before the
    // handshake resumed. A drop keeps its generation, so only the socket shows the connection is
    // gone.
    let ackTracker = SpyAckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    manager.connect()
    try await fixture.waitForDials(1)
    let socketA = socketA
    ackTracker.withholdAcks()

    // When
    try await fixture.open(socketA)
    fixture.deliverAuthAck(
      socketA, authID: try fixture.latestAuthID(),
      session: Self.sessionJSON(Self.nonce, "push/1"))
    try #require(await waitUntil { ackTracker.withheld.count == 1 })
    // The drop is handled before the waiter completes, so before the handshake resumes.
    socketA.emit(.failed(reason: "connection reset"))
    try #require(await waitUntil { !manager.isSocketOpen })
    ackTracker.releaseWithheld()
    try await fixture.waitForLog("AUTH result arrived for a superseded connection")

    // Then
    #expect(!manager.isConnected)
    #expect(fixture.correlator.connection == nil)

    // ...and socket B's own AUTH ACK publishes B
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    try await fixture.openAndAuthenticate(
      socketB, manager, session: Self.sessionJSON(Self.nextNonce, "push/1"))
    #expect(manager.isConnected)
    #expect(try currentConnection().session?.nonce == Self.nextNonce)
  }

  // MARK: - Writing on a known connection

  @Test("sendOnConnection writes to the current socket and returns what OkHttp returns")
  func sendOnTheCurrentConnection() async throws {
    // Given
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let id = try currentConnection().id
    socketA.refuses("refused-frame")

    // Then
    #expect(try manager.sendOnConnection(id, frame: "control-frame"))
    #expect(socketA.sent.contains("control-frame"))
    #expect(try !manager.sendOnConnection(id, frame: "refused-frame"))
  }

  @Test("sendOnConnection writes nothing for another connection or before the AUTH ACK")
  func sendOnAnotherConnection() async throws {
    // Given - socket A open, its AUTH not yet ACKed
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)
    let sentBefore = socketA.sent.count

    // Then
    #expect(try !manager.sendOnConnection(1, frame: "control-frame"))
    #expect(try !manager.sendOnConnection(0, frame: "control-frame"))
    #expect(try !manager.sendOnConnection(2, frame: "control-frame"))
    #expect(socketA.sent.count == sentBefore)
    manager.disconnect()
  }

  @Test("sendOnConnection writes nothing once the connection was ended by disconnect")
  func sendAfterDisconnect() async throws {
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let id = try currentConnection().id
    let sentBefore = socketA.sent.count

    manager.disconnect()

    #expect(try !manager.sendOnConnection(id, frame: "control-frame"))
    #expect(socketA.sent.count == sentBefore)
  }

  @Test("sendOnConnection writes nothing once the socket dropped on its own")
  func sendAfterADrop() async throws {
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let id = try currentConnection().id
    let sentBefore = socketA.sent.count

    socketA.emit(.failed(reason: "connection reset"))
    try #require(await waitUntil { fixture.correlator.connection == nil })

    #expect(try !manager.sendOnConnection(id, frame: "control-frame"))
    #expect(socketA.sent.count == sentBefore)
  }

  @Test(
    "an expected close still writes the frame that asks for it and no dial follows the server ending the socket"
  )
  func expectedCloseWritesTheFrameAndDialsNothing() async throws {
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let id = try currentConnection().id

    manager.expectClose(true)

    #expect(try manager.sendOnConnection(id, frame: "account-close"))
    #expect(socketA.sent.contains("account-close"))
    socketA.emit(.failed(reason: "closed by the mediator"))
    try #require(await waitUntil { fixture.correlator.connection == nil })
    fixture.clock.advance(by: .seconds(120))
    #expect(fixture.connecting.dials == 1)
    #expect(!manager.isConnected)
  }

  @Test("taking the expected close back dials again once the socket is gone")
  func expectedCloseTakenBackDialsAgain() async throws {
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    manager.expectClose(true)
    socketA.emit(.failed(reason: "closed by the mediator"))
    try #require(await waitUntil { fixture.correlator.connection == nil })

    manager.expectClose(false)

    try await fixture.waitForDials(2)
    manager.disconnect()
  }

  @Test(
    "a control ACK that arrived just before the mediator ended the socket still answers its request"
  )
  func ackAheadOfTheEndStillAnswers() async throws {
    // Given - the last account-close page waits for its ACK on an authenticated socket
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let waiter = try #require(
      fixture.correlator.register(connectionID: try currentConnection().id, id: "close-page"))
    manager.expectClose(true)
    let frame = Self.directFrame("close-ack")
    let unpackGate = TestGate()
    fixture.navia.stubUnpack(frame) { _ in
      try await unpackGate.wait()
      return .unpacked(
        ManagerFixture.message(
          id: "mediator-close-ack", type: ManagerFixture.ackType, body: #"{"ids":["close-page"]}"#))
    }

    // When - the ACK and then the end of the socket arrive back to back, the ACK still unpacking
    socketA.emit(.text(frame))
    socketA.emit(.failed(reason: "closed by the mediator"))
    try #require(await waitUntil { fixture.correlator.connection == nil })
    unpackGate.open()

    // Then - the request is answered by its ACK, and no redial follows the expected close
    try #require(await waitUntil { waiter.completedValue != nil })
    #expect(waiter.completedValue == .acked)
    #expect(fixture.connecting.dials == 1)
  }

  @Test("connect refuses while a close is expected and dials again once it is taken back")
  func connectRefusesWhileACloseIsExpected() async throws {
    let manager = fixture.manager()
    manager.expectClose(true)

    manager.connect()
    try await fixture.waitForLog("Close expected - not connecting")
    #expect(fixture.connecting.dials == 0)

    manager.expectClose(false)
    manager.connect()
    try await fixture.waitForDials(1)
    #expect(fixture.connecting.dials == 1)
  }

  @Test(
    "sendOnConnection writes nothing to either socket once a liveness redial replaced the connection"
  )
  func sendAfterAProbeRedial() async throws {
    // Given - the probe went unanswered and socket B is open
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let id = try currentConnection().id
    manager.checkLiveness()
    try await waitForProbe(socketA)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)
    try await fixture.waitForDials(2)
    try await fixture.open(socketB)
    let sentOnA = socketA.sent.count
    let sentOnB = socketB.sent.count

    // Then
    #expect(try !manager.sendOnConnection(id, frame: "control-frame"))
    #expect(socketA.sent.count == sentOnA)
    #expect(socketB.sent.count == sentOnB)
    manager.disconnect()
  }

  @Test("sendOnConnection refuses a frame over the budget without writing it")
  func sendOnConnectionOverTheBudget() async throws {
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let id = try currentConnection().id
    let sentBefore = socketA.sent.count

    #expect(throws: FrameTooLargeError.self) {
      try manager.sendOnConnection(id, frame: String(repeating: "x", count: Self.maxFrameBytes + 1))
    }
    #expect(socketA.sent.count == sentBefore)
    #expect(manager.isConnected)
  }

  // MARK: - A control request that went unanswered

  static let controlProbeLog = "Control request unanswered - liveness probe starting"

  @Test(
    "should probe the connection of a control request that went unanswered, and redial when the probe gets no ACK"
  )
  func probeAfterAControlTimeout() async throws {
    // Given - an authenticated socket, and the app has not been away at all
    let manager = try await fixture.authenticatedManager()

    // When - the control client reports a timeout on it
    manager.probeAfterControlTimeout(try currentConnection().id)

    // Then - the probe goes out on the live socket
    try await waitForProbe(socketA)

    // When - no ACK arrives within the probe budget
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)

    // Then - the dead socket is dropped and a new one dialled
    try #require(await waitUntil { socketA.cancelled })
    try await fixture.waitForDials(2)
    #expect(!manager.isConnected)
  }

  @Test("should start one probe for several control timeouts on the same connection")
  func oneProbeForSeveralControlTimeouts() async throws {
    // Given
    let manager = try await fixture.authenticatedManager()
    let id = try currentConnection().id

    // When
    manager.probeAfterControlTimeout(id)
    manager.probeAfterControlTimeout(id)

    // Then
    #expect(fixture.logCount(Self.controlProbeLog) == 1)
    try await waitForProbe(socketA)
    #expect(probesSent(socketA) == 1)
  }

  /// A control timeout the socket manager does not probe for.
  enum UnprobedTimeout: CaseIterable {
    case inTheBackground, anotherConnection, noConnectionWanted
  }

  @Test(
    "should not probe for a control timeout in the background, on another connection or with no connection wanted",
    arguments: UnprobedTimeout.allCases)
  func noProbeAfterAControlTimeout(_ timeout: UnprobedTimeout) async throws {
    // Given - an authenticated socket
    let manager = try await fixture.authenticatedManager()
    let id = try currentConnection().id

    // When
    switch timeout {
    case .inTheBackground:
      fixture.foreground = false
      manager.probeAfterControlTimeout(id)
    case .anotherConnection:
      manager.probeAfterControlTimeout(id + 1)
    case .noConnectionWanted:
      manager.disconnect()
      manager.probeAfterControlTimeout(id)
    }

    // Then - the decision is made before the call returns
    #expect(fixture.logCount(Self.controlProbeLog) == 0)
    #expect(probesSent(socketA) == 0)
  }

  // MARK: - The control client end to end

  @Test(
    "a control request goes out with the connection's nonce and resolves on its ACK, NACK or reply, and the next connection's carries its own nonce"
  )
  func controlClientEndToEnd() async throws {
    // Given - socket A authenticated by navia-server's AUTH ACK with a session listing push/1
    let manager = try await fixture.authenticatedManager(
      session: Self.sessionJSON(Self.nonce, "push/1"))
    let requestIDs = OSAllocatedUnfairLock(initialState: 0)
    let client = MediatorControlClient(
      correlator: fixture.correlator, writer: { manager }, packer: fixture.packer,
      mediatorDidRepository: fixture.mediatorDIDs, lockDeadlineCheck: fixture.deadline,
      mediatorDID: ManagerFixture.mediatorDID, clock: fixture.clock,
      newID: {
        let id = requestIDs.withLock { count in
          count += 1
          return count
        }
        return "11111111-1111-4111-8111-\(String(format: "%012d", id))"
      },
      log: fixture.sink.log(.network))
    func lastRequest() throws -> JSONObject {
      let call = try #require(fixture.packer.calls.last { !$0.openNavia })
      #expect(call.from == ManagerFixture.socketDID)
      #expect(call.to == ManagerFixture.mediatorDID)
      return try JSONObject(parsing: call.plaintext)
    }
    func request() -> Task<ControlResult, any Error> {
      Task { try await client.request(Self.pushRegisterType, requires: [.push]) }
    }

    // When - a request the mediator ACKs
    let acked = request()
    try await waitForProbe(socketA)
    let first = try lastRequest()
    deliverDirect(
      socketA, tag: "ack-1", type: ManagerFixture.ackType,
      body: #"{"ids":["\#(first.optString("id"))"]}"#)

    // Then
    #expect(first.optString("type") == Self.pushRegisterType)
    #expect(first.optJSONObject("body")?.optString("session") == Self.nonce)
    #expect(try await acked.value == .acked)

    // When - one the mediator NACKs, and one it answers with a content reply
    let nacked = request()
    try await waitForProbe(socketA, count: 2)
    let nackedID = try lastRequest().optString("id")
    deliverDirect(
      socketA, tag: "nack-1", type: ManagerFixture.nackType,
      body: #"{"ids":["\#(nackedID)"],"code":"unavailable","retry_after_s":30}"#)
    let replied = request()
    try await waitForProbe(socketA, count: 3)
    let repliedID = try lastRequest().optString("id")
    let replyBody = #"{"request_id":"\#(repliedID)","token":"grant-token-secret"}"#
    deliverDirect(socketA, tag: "reply-1", type: Self.grantType, body: replyBody)

    // Then - each its own answer, and no answer was ACKed back
    #expect(try await nacked.value == .nacked(code: .unavailable, retryAfterSeconds: 30))
    #expect(try await replied.value == .replied(type: Self.grantType, body: replyBody))
    #expect(probesSent(socketA) == 3)

    // When - the socket drops and socket B authenticates with a new session
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    try await fixture.openAndAuthenticate(
      socketB, manager, session: Self.sessionJSON(Self.nextNonce, "push/1"))
    let onB = request()
    try await waitForProbe(socketB)
    let next = try lastRequest()
    deliverDirect(
      socketB, tag: "ack-b", type: ManagerFixture.ackType,
      body: #"{"ids":["\#(next.optString("id"))"]}"#)

    // Then - it carried B's nonce and went out on B
    #expect(next.optJSONObject("body")?.optString("session") == Self.nextNonce)
    #expect(try await onB.value == .acked)
    #expect(probesSent(socketB) == 1)

    // And - the nonces, the request ids and the reply body reached no log line, at any level
    let lines = fixture.sink.messages
    for secret in [
      Self.nonce, Self.nextNonce, first.optString("id"), nackedID, repliedID,
      next.optString("id"), "grant-token-secret",
    ] {
      #expect(!lines.contains { $0.contains(secret) }, "\(secret) reached the log")
    }
  }
}
