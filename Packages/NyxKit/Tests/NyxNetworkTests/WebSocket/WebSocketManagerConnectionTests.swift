import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// Regression tests for `WebSocketManager`'s connection-generation invariant. The port of
/// nyx-android's `WebSocketManagerConnectionTest`.
///
/// A transport keeps delivering a socket's events after the app has moved on: a close frame still
/// in flight, a failure racing a reconnect. Socket A's late close must not tear down whatever
/// connection happens to be current.
///
/// The AUTH handshake completes through the socket and the inbound pipeline, so these also cover
/// the ACK sender gate: only a direct ACK from the configured mediator DID whose sender Navia
/// proved marks the connection authenticated.
///
/// They also cover the dial loop (a failed pack is retried, a disconnect during a pack dials
/// nothing), the foreground liveness probe, the confirmed send's ACK or NACK, the default-network
/// redial and the app lock's deadline check before a dial and before an unpack, and the control
/// plane: the session the AUTH ACK carries, published before the connection counts as usable and
/// cleared with it, the write on a known connection, and `MediatorControlClient` end to end.
///
/// Time is the fixture's `TestClock`; the stages run for real, so each step waits for what it
/// expects to see, a dial, a frame written or a log line, before the next.
@Suite(.timeLimit(.minutes(1)))
struct WebSocketManagerConnectionTests {
  let fixture = ManagerFixture()

  var socketA: FakeWebSocketTransport { fixture.socketA }
  var socketB: FakeWebSocketTransport { fixture.socketB }

  static let probeTimeout = AppConstants.WebSocket.livenessProbeTimeout
  static let debounce = AppConstants.WebSocket.networkChangeRedialDebounce
  static let oneMillisecond = Duration.milliseconds(1)

  func probesSent(_ socket: FakeWebSocketTransport) -> Int {
    socket.sent.filter { $0 == ManagerFixture.packedProbe }.count
  }

  func waitForProbe(
    _ socket: FakeWebSocketTransport, count: Int = 1,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try #require(
      await waitUntil { probesSent(socket) >= count }, "no probe sent",
      sourceLocation: sourceLocation)
  }

  // MARK: - Late events of a replaced socket

  @Test("should ignore a late onClosed from a socket that was already replaced")
  func lateCloseIgnored() async throws {
    // Given - a lock/re-login cycle: dial A, disconnect, dial B
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    manager.disconnect()
    manager.connect()
    try await fixture.waitForDials(2)

    // When - socket A's close frame finally lands, after B is already established
    socketA.emit(.closed(code: 1000, reason: "late close"))
    try await fixture.waitForLog("Ignoring onClosed from a superseded connection")
    fixture.clock.advance(by: .seconds(60))

    // Then - B is left alone and no third dial happens
    #expect(fixture.connecting.dials == 2)
  }

  @Test("should ignore a late onFailure from a socket that was already replaced")
  func lateFailureIgnored() async throws {
    // Given
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    manager.disconnect()
    manager.connect()
    try await fixture.waitForDials(2)

    // When - A fails after B has taken over
    socketA.emit(.failed(reason: "stale socket"))
    try await fixture.waitForLog("Ignoring onFailure from a superseded connection")
    fixture.clock.advance(by: .seconds(60))

    // Then
    #expect(fixture.connecting.dials == 2)
  }

  @Test("should reject a frame the socket refuses to enqueue")
  func refusedEnqueue() async throws {
    // Given - an authenticated connection. The transport reports a refused enqueue by returning
    // false from send(); the AUTH handshake already honours that, and so must the plain send.
    let ackTracker = SpyAckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.openWithHello(socketA)
    try #require(await waitUntil { ackTracker.registered.count == 1 })

    // The mediator's authcrypted ACK for the AUTH id, through the socket and the inbound pipeline
    fixture.deliverAuthAck(socketA, authID: ackTracker.registered[0])
    try #require(await waitUntil { manager.isConnected }, "expected an authenticated connection")

    // When - the socket is closing, or its buffer is full
    socketA.accepts(false)

    // Then - swallowing that is how a frame that never left the device is recorded as SENT;
    // throwing lets the repository mark it FAILED and the outbox replay it
    #expect(throws: WebSocketSendError.notEnqueued) {
      try manager.sendRoutedUnconfirmed(RoutedFrame(frame: "chat-frame", ackId: "fwd-1"))
    }
  }

  @Test("should stay unauthenticated when the AUTH ACK's sender is not proven")
  func authAckSenderNotProven() async throws {
    // Given - the AUTH frame is on the wire and its waiter is registered
    let ackTracker = SpyAckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.openWithHello(socketA)
    try #require(await waitUntil { ackTracker.registered.count == 1 })

    // When - an ACK naming the AUTH id arrives, but Navia did not prove its sender
    fixture.deliverUnprovenAuthAck(socketA, authID: ackTracker.registered[0])
    try await fixture.waitForLog("UNPACKING FAILED: SenderNotProven")

    // Then - the connection is not marked usable and the waiter is still pending
    #expect(!manager.isConnected)
    #expect(ackTracker.pendingCount == 1)

    // When - the AUTH budget runs out
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: AppConstants.Mediator.authAckTimeout + Self.oneMillisecond)

    // Then - the handshake failed as unacknowledged and the socket is dropped for a redial
    try #require(
      await waitUntil { socketA.closeReasons.contains("Authentication not acknowledged") })
    #expect(!manager.isConnected)
    #expect(socketA.closes == [1000])
  }

  @Test(
    "should stay unauthenticated when a proven AUTH ACK comes from a DID other than the mediator")
  func authAckFromAnotherDID() async throws {
    // Given - the AUTH frame is on the wire and its waiter is registered
    let ackTracker = SpyAckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.openWithHello(socketA)
    try #require(await waitUntil { ackTracker.registered.count == 1 })

    // When - a direct ACK naming the AUTH id arrives, and Navia proved a sender that is not the
    // configured mediator DID
    fixture.deliverAuthAck(
      socketA, authID: ackTracker.registered[0],
      from: "did:peer:2.EzSomeoneElsesDid")
    try await fixture.waitForLog("ACK ignored: sender is not the mediator")

    // Then - the connection is not marked usable and the waiter is still pending
    #expect(!manager.isConnected)
    #expect(ackTracker.pendingCount == 1)

    // When - the AUTH budget runs out
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: AppConstants.Mediator.authAckTimeout + Self.oneMillisecond)

    // Then - the handshake failed as unacknowledged and the socket is dropped for a redial
    try #require(
      await waitUntil { socketA.closeReasons.contains("Authentication not acknowledged") })
    #expect(!manager.isConnected)
  }

  @Test("should not count a socket that dropped as its AUTH ACK landed as authenticated")
  func droppedAsTheAuthAckLanded() async throws {
    // Given - socket A's AUTH is on the wire, and A fails right after the mediator's ACK has
    // completed the AUTH waiter, before the handshake has resumed. A drop keeps its generation, so
    // only the socket itself shows that the ACK is for a connection now gone.
    let ackTracker = SpyAckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    manager.connect()
    try await fixture.waitForDials(1)
    let socketA = socketA
    ackTracker.withholdAcks()

    // When
    try await fixture.open(socketA)
    fixture.deliverAuthAck(socketA, authID: try fixture.latestAuthID())
    try #require(await waitUntil { ackTracker.withheld.count == 1 })
    // The drop is handled before the waiter completes, so before the handshake resumes.
    socketA.emit(.failed(reason: "connection reset"))
    try #require(await waitUntil { !manager.isSocketOpen })
    ackTracker.releaseWithheld()
    try await fixture.waitForLog("AUTH result arrived for a superseded connection")

    // Then - no connection is marked usable while no socket stands behind it
    #expect(!manager.isConnected)

    // ...and the reconnect the drop scheduled authenticates socket B
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    try await fixture.openAndAuthenticate(socketB, manager)
    #expect(manager.isConnected)
  }

  @Test(
    "should drop the authenticated state on the mediator's plain-text rejection while Navia is closed"
  )
  func plainTextRejection() async throws {
    // Given - an authenticated socket, and the app lock has since closed Navia, so every unpack
    // fails without reopening it. The rejection is plain text, not DIDComm, so the decode stage has
    // to recognise it before the unpack: a frame whose unpack finds Navia closed is dropped before
    // anything reads it.
    let manager = try await fixture.authenticatedManager()
    fixture.navia.unpackEverything { _ in .naviaClosed }
    let unpacksBefore = fixture.navia.unpacked.count
    let packsBefore = fixture.packer.calls.count
    let sentBefore = socketA.sent.count

    // When - the mediator rejects the connection, just before it closes the socket
    manager.onInboundFrame("Authentication failed: message is not a valid JWE")
    try await fixture.waitForLog("MEDIATOR REJECTED AUTHENTICATION")

    // Then - the connection no longer counts as usable, and the frame was neither unpacked nor
    // ACKed
    #expect(!manager.isConnected)
    #expect(fixture.navia.unpacked.count == unpacksBefore)
    #expect(fixture.packer.calls.count == packsBefore)
    #expect(socketA.sent.count == sentBefore)
  }

  @Test("should still reconnect when the current socket closes")
  func currentSocketCloses() async throws {
    // Given - the guard must not suppress a genuine drop
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)

    // When - the socket we are actually using goes away unexpectedly
    socketA.emit(.closed(code: 1006, reason: "connection lost"))
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .seconds(60))

    // Then - a redial happens
    try await fixture.waitForDials(2)
  }

  // MARK: - The liveness probe

  @Test("should redial when the liveness probe gets no ACK")
  func probeUnanswered() async throws {
    // Given - an authenticated socket whose mediator has stopped serving it
    let manager = try await fixture.authenticatedManager()

    // When - the app comes back to the foreground
    manager.checkLiveness()

    // Then - the probe goes out on the live socket
    try await waitForProbe(socketA)

    // When - no ACK arrives within the probe budget
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)

    // Then - the dead socket is dropped at once and a new one dialled without backoff
    try #require(await waitUntil { socketA.cancelled })
    try await fixture.waitForDials(2)
    #expect(!manager.isConnected)
  }

  @Test("should keep a socket whose liveness probe the mediator ACKs")
  func probeAnswered() async throws {
    // Given
    let manager = try await fixture.authenticatedManager()

    // When
    manager.checkLiveness()
    try await waitForProbe(socketA)

    // Then - the probe is an ACK naming no ids, from the socket DID to the mediator
    let probe = try #require(fixture.capturedProbes().last)
    #expect(probe.optString("type") == ManagerFixture.ackType)
    #expect(probe.optJSONObject("body")?.optJSONArray("ids")?.count == 0)
    #expect(probe.optString("from") == ManagerFixture.socketDID)
    #expect(probe.optJSONArray("to")?.optString(0) == ManagerFixture.mediatorDID)

    // When - the mediator ACKs it with a direct, authenticated frame, and the budget passes
    fixture.deliverMediatorAck(socketA, ackedID: probe.optString("id"))
    try await fixture.waitForLog("Liveness probe answered - socket kept")
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)

    // Then - the socket is left alone
    #expect(!socketA.cancelled)
    #expect(socketA.closes.isEmpty)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test("should keep a socket that receives frames while the probe's ACK waits behind them")
  func framesAfterTheProbe() async throws {
    // Given - an authenticated socket, and a queued delivery whose unpack outlasts the probe
    // budget, as when the process resumes with the mediator's delivery window buffered
    let manager = try await fixture.authenticatedManager()
    // A live session always has handlers; without one the delivery would be left unACKed
    manager.addMessageHandler(id: "test-handler") { _ in }
    let deliveryFrame = fixture.stubDelivery(unpack: Self.probeTimeout + .seconds(2))
    manager.checkLiveness()
    try await waitForProbe(socketA)
    let probeID = try #require(fixture.capturedProbes().last).optString("id")

    // When - after the probe went out, the delivery arrives, and the probe's ACK lands behind it
    socketA.emit(.text(deliveryFrame))
    fixture.deliverMediatorAck(socketA, ackedID: probeID)

    // ...and the budget runs out while the decode stage is still on the delivery
    try await fixture.waitForSleepers(3)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)
    try await fixture.waitForLog("the socket received frames after it - socket kept")

    // Then - the socket the mediator is still serving is kept
    #expect(!socketA.cancelled)
    #expect(socketA.closes.isEmpty)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)

    // ...and once decoded, the delivery is ACKed on the socket it arrived on
    fixture.clock.advance(by: .seconds(2))
    try await waitForProbe(socketA, count: 2)
  }

  @Test("should redial when the socket received frames only before the probe went out")
  func framesOnlyBeforeTheProbe() async throws {
    // Given - an authenticated socket, and a probe whose pack takes 1 s
    let manager = try await fixture.authenticatedManager()
    let clock = fixture.clock
    fixture.packer.answer { call in
      guard !call.openNavia else { return .packed(ManagerFixture.packedAuth) }
      try await clock.sleep(for: .seconds(1))
      return .packed(ManagerFixture.packedProbe)
    }
    let deliveryFrame = fixture.stubDelivery(unpack: .zero)
    manager.checkLiveness()
    try await fixture.waitForSleepers(2)

    // When - a delivery arrives while the probe is still packing, before it is sent
    fixture.clock.advance(by: .milliseconds(500))
    socketA.emit(.text(deliveryFrame))
    try await fixture.waitForLog("No message handler registered")
    #expect(probesSent(socketA) == 0)

    // ...and after the probe went out, nothing more arrives within the budget
    fixture.clock.advance(by: .milliseconds(500))
    try await waitForProbe(socketA)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)

    // Then - the earlier frame proves nothing about the probe, so the socket is redialled
    try #require(await waitUntil { socketA.cancelled })
    try await fixture.waitForDials(2)
    #expect(!manager.isConnected)
  }

  @Test("should ignore late callbacks from the socket a liveness redial retired")
  func lateEventsAfterAProbeRedial() async throws {
    // Given - a probe timed out and socket B replaced socket A
    let manager = try await fixture.authenticatedManager()
    manager.checkLiveness()
    try await waitForProbe(socketA)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)
    try await fixture.waitForDials(2)

    // When - the cancelled socket reports its failure afterwards
    socketA.emit(.failed(reason: "Canceled"))
    try await fixture.waitForLog("Ignoring onFailure from a superseded connection")
    fixture.clock.advance(by: .seconds(60))

    // Then - it is ignored: no third dial, and socket B is untouched
    #expect(fixture.connecting.dials == 2)
    #expect(!socketB.cancelled)
    #expect(socketB.closes.isEmpty)
  }

  @Test("should cancel the probe when a lock and re-login replace the connection")
  func probeCancelledByARelogin() async throws {
    // Given - a probe in flight on socket A
    let manager = try await fixture.authenticatedManager()
    manager.checkLiveness()
    try await waitForProbe(socketA)

    // When - a lock and re-login replace the connection with an authenticated socket B
    manager.disconnect()
    manager.connect()
    try await fixture.waitForDials(2)
    try await fixture.openAndAuthenticate(socketB, manager)

    // ...and the old probe's budget would have run out
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)

    // Then - disconnect() cancelled the probe, so it tears nothing down
    #expect(fixture.connecting.dials == 2)
    #expect(!socketB.cancelled)
    #expect(socketB.closes.isEmpty)
    #expect(manager.isConnected)
  }

  @Test("should not redial from a probe after an intentional disconnect")
  func noProbeRedialAfterDisconnect() async throws {
    // Given - a probe in flight
    let manager = try await fixture.authenticatedManager()
    manager.checkLiveness()
    try await waitForProbe(socketA)

    // When - the session is torn down before the probe's budget runs out
    manager.disconnect()
    fixture.clock.advance(by: .seconds(60))

    // Then - nothing is dialled after logout
    #expect(fixture.connecting.dials == 1)
    #expect(!socketA.cancelled)
    #expect(!manager.isConnected)
  }

  @Test("should not redial when the probe cannot be packed")
  func probePackFails() async throws {
    // Given - Navia is open but fails to pack the probe
    let manager = try await fixture.authenticatedManager()
    fixture.packer.answer { call in
      guard !call.openNavia else { return .packed(ManagerFixture.packedAuth) }
      throw TestFailure("Packing error: unknown recipient")
    }

    // When
    manager.checkLiveness()
    try await fixture.waitForLog("Liveness probe failed (TestFailure) - check skipped")
    fixture.clock.advance(by: .seconds(60))

    // Then - the check is inconclusive, so the socket is kept
    #expect(probesSent(socketA) == 0)
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test("should not pack a probe while Navia is closed")
  func noProbeWhileNaviaIsClosed() async throws {
    // Given - the app lock has just closed Navia. The AUTH's pack would open it again with no user
    // input; the probe's pack runs on an open Navia only.
    let manager = try await fixture.authenticatedManager()
    fixture.packer.answer { call in
      call.openNavia ? .packed(ManagerFixture.packedAuth) : .naviaClosed
    }

    // When
    manager.checkLiveness()
    try await fixture.waitForLog("Liveness probe skipped: Navia is closed")
    fixture.clock.advance(by: .seconds(60))

    // Then - nothing is sent, and the check is skipped without a redial
    #expect(probesSent(socketA) == 0)
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)

    // ...and the only pack that may open Navia is the AUTH dial's
    #expect(fixture.authPacks.count == 1)
  }

  @Test("should not pack a probe once the connection is no longer wanted")
  func noProbeOnceUnwanted() async throws {
    // Given - the session is torn down while the probe reads its DID, just before it packs
    let manager = try await fixture.authenticatedManager()
    fixture.mediatorDIDs.onRead { manager.disconnect() }

    // When
    manager.checkLiveness()
    try await fixture.waitForLog("Liveness probe skipped: no connection wanted")
    fixture.clock.advance(by: .seconds(60))

    // Then - nothing is packed, sent or dialled
    #expect(fixture.ifOpenPacks.isEmpty)
    #expect(probesSent(socketA) == 0)
    #expect(fixture.connecting.dials == 1)
  }

  @Test("should skip the liveness check when the socket DID cannot be read")
  func probeWithoutASocketDID() async throws {
    // Given - the stored socket DID cannot be read, as after a Keychain reset, which the
    // repository answers as no DID
    let manager = try await fixture.authenticatedManager()
    fixture.mediatorDIDs.did = nil

    // When
    manager.checkLiveness()
    try await fixture.waitForLog("Liveness probe skipped: no mediator-facing DID")
    fixture.clock.advance(by: .seconds(60))

    // Then - the check is inconclusive: nothing is sent and the socket is kept
    #expect(fixture.ifOpenPacks.isEmpty)
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test("should drop a probe timeout once a network redial replaced the connection")
  func probeTimeoutAfterANetworkRedial() async throws {
    // Given - socket A, dialled and authenticated on network 1, and a probe whose pack takes 2 s
    let clock = fixture.clock
    fixture.packer.answer { call in
      guard !call.openNavia else { return .packed(ManagerFixture.packedAuth) }
      try await clock.sleep(for: .seconds(2))
      return .packed(ManagerFixture.packedProbe)
    }
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try #require(await waitUntil { manager.activeJobCount == 1 })
    manager.checkLiveness()
    try await fixture.waitForSleepers(2)

    // When - the default network changes while the probe is still packing, so the redial retires
    // A before the probe has registered its waiter, and socket B authenticates
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(3)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try await fixture.waitForDials(2)
    try await fixture.openAndAuthenticate(socketB, manager)

    // ...and the probe, packed at last, goes out on A and is never answered
    fixture.clock.advance(by: .seconds(1))
    try await waitForProbe(socketA)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)
    try await fixture.waitForLog("Redial skipped: the connection was replaced")

    // Then - the stale timeout tears nothing down: no third dial, and B is untouched
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 2)
    #expect(!socketB.cancelled)
    #expect(socketB.closes.isEmpty)
    #expect(manager.isConnected)
  }

  @Test("should pack and send one probe when the app returns again while the probe is packing")
  func secondReturnWhilePacking() async throws {
    // Given - an authenticated socket, and a probe whose pack takes 1 s
    let manager = try await fixture.authenticatedManager()
    let clock = fixture.clock
    fixture.packer.answer { call in
      guard !call.openNavia else { return .packed(ManagerFixture.packedAuth) }
      try await clock.sleep(for: .seconds(1))
      return .packed(ManagerFixture.packedProbe)
    }
    manager.checkLiveness()
    try await fixture.waitForSleepers(2)

    // When - the app returns to the foreground again half a second into the pack
    fixture.clock.advance(by: .milliseconds(500))
    manager.checkLiveness()

    // ...and the pack completes
    fixture.clock.advance(by: .milliseconds(501))
    try await waitForProbe(socketA)

    // Then - the probe in flight is the only one packed and sent
    #expect(fixture.ifOpenPacks.count == 1)
    #expect(probesSent(socketA) == 1)
  }

  @Test("should send one probe when the app returns again while the probe awaits its ACK")
  func secondReturnWhileAwaitingTheAck() async throws {
    // Given - a probe on the wire whose ACK has not arrived yet
    let manager = try await fixture.authenticatedManager()
    manager.checkLiveness()
    try await waitForProbe(socketA)
    try await fixture.waitForSleepers(2)

    // When - the app returns to the foreground again halfway through the probe budget
    fixture.clock.advance(by: Self.probeTimeout / 2)
    manager.checkLiveness()

    // Then - no second probe is packed or sent
    #expect(fixture.ifOpenPacks.count == 1)
    #expect(probesSent(socketA) == 1)

    // ...and the mediator's ACK for the one probe keeps the socket
    let probeID = try #require(fixture.capturedProbes().last).optString("id")
    fixture.deliverMediatorAck(socketA, ackedID: probeID)
    try await fixture.waitForLog("Liveness probe answered - socket kept")
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test("should not probe after a short absence")
  func noProbeAfterAShortAbsence() async throws {
    // Given - an authenticated socket
    let manager = try await fixture.authenticatedManager()

    // When - the app returns after 10 s in the background, a trip to the camera, say
    manager.checkLiveness(backgroundFor: .seconds(10))
    try await fixture.waitForLog("no liveness probe")
    fixture.clock.advance(by: .seconds(60))

    // Then - nothing is packed or sent, so the mediator learns nothing of this app open, and the
    // socket is kept
    #expect(fixture.ifOpenPacks.isEmpty)
    #expect(probesSent(socketA) == 0)
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test("should probe after an absence of 45 s")
  func probeAfter45Seconds() async throws {
    // Given - an authenticated socket
    let manager = try await fixture.authenticatedManager()

    // When - the app returns after exactly the threshold in the background
    manager.checkLiveness(backgroundFor: .seconds(45))

    // Then - the probe is packed and sent
    try await waitForProbe(socketA)
    #expect(fixture.capturedProbes().last?.optString("type") == ManagerFixture.ackType)
  }

  @Test("should dial at once after a short absence while a reconnect waits in backoff")
  func dialAtOnceDuringBackoff() async throws {
    // Given - socket A dropped and the reconnect is waiting out its backoff
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForSleepers(1)
    #expect(fixture.connecting.dials == 1)

    // When - the app returns after only a second in the background
    manager.checkLiveness(backgroundFor: .seconds(1))

    // Then - the short absence does not hold the dial back: it dials now, not when the backoff
    // ends
    try await fixture.waitForDials(2)
    #expect(fixture.clock.now == .at(.zero))

    // ...and the backoff that was waiting does not dial a second time
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 2)
  }

  @Test("should do nothing on foreground before connect")
  func nothingBeforeConnect() {
    // Given - no connection has been asked for yet
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()

    // When
    manager.checkLiveness()

    // Then
    #expect(fixture.connecting.dials == 0)
    #expect(fixture.packer.calls.isEmpty)
  }

  @Test("should leave a dial that is still authenticating alone on foreground")
  func authenticatingDialLeftAlone() async throws {
    // Given - socket A is open and its AUTH is on the wire, not yet ACKed
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)

    // When
    manager.checkLiveness()

    // Then - the AUTH timeout owns this socket; no probe and no redial
    #expect(fixture.connecting.dials == 1)
    #expect(!socketA.cancelled)
    #expect(socketA.closes.isEmpty)
    #expect(fixture.ifOpenPacks.isEmpty)
  }
}
