import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The tests of `WebSocketManagerConnectionTests` on a blocked or lost network; the app lock's deadline check; inbound frames across a redial or a disconnect; inbound journal.
extension WebSocketManagerConnectionTests {
  // MARK: - A blocked or lost network

  @Test(
    "should spend no dial while network access is blocked and dial at once with the backoff reset when it lifts"
  )
  func blockedNetwork() async throws {
    // Given - two drops in a row, so the reconnect waits 2 s
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForReconnectScheduled(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    try await fixture.openAndAuthenticate(socketB, manager)
    socketB.emit(.failed(reason: "connection reset"))
    try await fixture.waitForReconnectScheduled(2)

    // When - the system blocks the app's traffic, and the block holds for two minutes
    manager.onDefaultNetworkBlockedChanged(true)
    fixture.clock.advance(by: .seconds(120))
    try await fixture.waitForLog("No usable network - dial paused until one is reported")

    // Then - the waiting reconnect ended without an attempt: no socket, no AUTH pack
    #expect(fixture.connecting.dials == 2)
    #expect(fixture.authPacks.count == 2)

    // When - the block lifts, with the default network unchanged
    let liftedAt = fixture.clock.now
    manager.onDefaultNetworkBlockedChanged(false)

    // Then - it dials at once
    try await fixture.waitForDials(3)
    #expect(fixture.clock.now == liftedAt)

    // ...and when that attempt fails too, the retry comes after the base 1 s, not the 4 s the
    // drops before the block had built up
    fixture.connecting.socket(2).emit(.failed(reason: "connection reset"))
    try await fixture.waitForReconnectScheduled(3)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(4)
  }

  @Test("should leave an authenticated socket alone while network access is blocked")
  func blockLeavesTheSocketAlone() async throws {
    // Given
    let manager = try await fixture.authenticatedManager()

    // When - the block starts and lifts again
    manager.onDefaultNetworkBlockedChanged(true)
    fixture.clock.advance(by: .seconds(60))
    manager.onDefaultNetworkBlockedChanged(false)
    fixture.clock.advance(by: .seconds(60))

    // Then - the socket may carry on once the block lifts; the transport's ping or the foreground
    // check fails one that does not
    #expect(!socketA.cancelled)
    #expect(socketA.closes.isEmpty)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test("should dial nothing when network access is unblocked after disconnect")
  func unblockAfterDisconnect() async throws {
    // Given - blocked, and then the app lock ends the session
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    manager.onDefaultNetworkBlockedChanged(true)
    manager.disconnect()

    // When
    manager.onDefaultNetworkBlockedChanged(false)
    fixture.clock.advance(by: .seconds(60))

    // Then
    #expect(fixture.connecting.dials == 1)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test(
    "should cancel the socket at once when its network is lost and dial on the next default network"
  )
  func lossOfTheSocketsNetwork() async throws {
    // Given - socket A was dialled and authenticated on network 1
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try #require(await waitUntil { manager.activeJobCount == 1 })

    // When - network 1 is lost and no other network takes over
    manager.onDefaultNetworkChanged(nil)

    // Then - at once, with no debounce: socket A is cancelled and the connection is down
    #expect(socketA.cancelled)
    #expect(!manager.isConnected)
    #expect(!manager.isSocketOpen)

    // ...so a send is refused as not connected instead of going to the lost one
    #expect(
      try await manager.sendRouted(
        frames: [RoutedFrame(frame: "packed-chat", ackId: "ack-1")],
        timeout: .seconds(1)) == [.notConnected])
    #expect(!socketA.sent.contains("packed-chat"))

    // ...socket A's own failure, which the cancel brings, changes nothing
    socketA.emit(.failed(reason: "Canceled"))
    try await fixture.waitForLog("Ignoring onFailure from a superseded connection")

    // ...and nothing is dialled while there is no network
    try await fixture.waitForLog("No usable network - dial paused until one is reported")
    fixture.clock.advance(by: .seconds(120))
    #expect(fixture.connecting.dials == 1)
    #expect(fixture.authPacks.count == 1)

    // When - network 2 becomes the default (A's prune still waits out its settle delay)
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)

    // Then - one socket is dialled on it
    try await fixture.waitForDials(2)
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 2)
  }

  @Test(
    "should spend no dial while the default network is lost and dial once a new one settles")
  func noDialWhileTheNetworkIsLost() async throws {
    // Given - socket A dropped, and the reconnect waits out its 1 s backoff
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)
    socketA.emit(.failed(reason: "network unreachable"))
    try await fixture.waitForSleepers(2)

    // When - the default network is lost for two minutes
    manager.onDefaultNetworkChanged(nil)
    fixture.clock.advance(by: .seconds(120))
    try await fixture.waitForLog("No usable network - dial paused until one is reported")

    // Then - no attempt was made
    #expect(fixture.connecting.dials == 1)
    #expect(fixture.authPacks.count == 1)

    // When - a default network returns
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)

    // Then
    try await fixture.waitForDials(2)
  }

  // MARK: - The app lock's deadline check

  @Test("should use no key and open no socket when the session is closing at the dial")
  func sessionClosingAtTheDial() async throws {
    // Given - the app lock's deadline check finds the session closing after a lock
    fixture.deadline.closing = true
    let manager = fixture.manager()

    // When
    manager.connect()
    try await fixture.waitForLog("Session locked - dial abandoned")

    // Then - the attempt stopped at the check, before the mediator DID or the AUTH pack, and
    // nothing retried it
    #expect(fixture.steps.events == ["deadline check"])
    #expect(fixture.navia.generated == 0)
    #expect(fixture.authPacks.isEmpty)
    #expect(fixture.connecting.dials == 0)
    #expect(fixture.clock.sleeperCount == 0)
    #expect(!manager.isConnected)
  }

  @Test(
    "should check the lock deadline before a network-change redial and dial nothing once the session is closing"
  )
  func deadlineBeforeANetworkRedial() async throws {
    // Given - socket A, dialled on network 1, dropped while the network was lost, and the device
    // slept past the lock deadline in the meantime
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)
    socketA.emit(.failed(reason: "network unreachable"))
    try await fixture.waitForSleepers(2)
    manager.onDefaultNetworkChanged(nil)
    fixture.clock.advance(by: .seconds(120))
    try await fixture.waitForLog("No usable network - dial paused until one is reported")
    #expect(fixture.connecting.dials == 1)
    let stepsBefore = fixture.steps.events.count

    // When - a network comes back on wake, before the deadline timer has run again, and its check
    // locks the session
    fixture.deadline.closing = true
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try await fixture.waitForLog("Session locked - dial abandoned")
    fixture.clock.advance(by: .seconds(120))

    // Then - the redial ran the check and packed no AUTH, and nothing dialled
    #expect(Array(fixture.steps.events.dropFirst(stepsBefore)) == ["deadline check"])
    #expect(fixture.authPacks.count == 1)
    #expect(fixture.connecting.dials == 1)
  }

  @Test("should check the lock deadline before it unpacks an inbound frame")
  func deadlineBeforeAnUnpack() async throws {
    // Given - socket A authenticated with a live handler
    let manager = try await fixture.authenticatedManager()
    manager.addMessageHandler(id: "test-handler") { _ in }
    let deliveryFrame = fixture.stubDelivery(unpack: .zero)
    let stepsBefore = fixture.steps.events.count

    // When
    socketA.emit(.text(deliveryFrame))
    try #require(await waitUntil { fixture.steps.events.count >= stepsBefore + 2 })

    // Then
    #expect(Array(fixture.steps.events.dropFirst(stepsBefore)) == ["deadline check", "unpack"])
  }

  @Test("should still store and ACK a delivery that arrives while the session is closing")
  func deliveryWhileClosing() async throws {
    // Given - socket A authenticated with a live handler, and a lock whose close has not
    // disconnected yet
    let manager = try await fixture.authenticatedManager()
    let handled = Timeline()
    manager.addMessageHandler(id: "test-handler") { json in handled.record(json) }
    let deliveryFrame = fixture.stubDelivery(unpack: .zero)
    fixture.deadline.closing = true

    // When
    socketA.emit(.text(deliveryFrame))

    // Then - main-lane deliveries are stored and receipted until the close (decision B)
    try await expectDeliveryApplied(handled)
  }

  @Test(
    "a dial that starts while network access is blocked spends no attempt, and the unblock dials exactly once"
  )
  func dialWhileBlocked() async throws {
    // Given - the system already blocks the app's traffic on the default network
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.onDefaultNetworkBlockedChanged(true)
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)

    // When - login connects
    manager.connect()
    try await fixture.waitForLog("No usable network - dial paused until one is reported")

    // Then - the dial's first iteration ended before its attempt: no DID, no AUTH pack, no socket
    #expect(fixture.navia.generated == 0)
    #expect(fixture.authPacks.isEmpty)
    #expect(fixture.connecting.dials == 0)

    // When - the app returns to the foreground with the block still in place
    manager.checkLiveness(backgroundFor: nil)
    try #require(
      await waitUntil {
        fixture.logCount("No usable network - dial paused until one is reported") == 2
      })

    // Then - that dial ends before its attempt too
    #expect(fixture.authPacks.isEmpty)
    #expect(fixture.connecting.dials == 0)

    // When - the block lifts
    let liftedAt = fixture.clock.now
    manager.onDefaultNetworkBlockedChanged(false)

    // Then - it dials at once, and only once: no paused dial was left looking under way
    try await fixture.waitForDials(1)
    #expect(fixture.clock.now == liftedAt)
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 1)
  }

  @Test(
    "a dial that starts while the default network is lost spends no attempt, and the next default network dials exactly once"
  )
  func dialWhileLost() async throws {
    // Given - the default network was lost and no other network has taken its place
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.onDefaultNetworkChanged(nil)

    // When - login connects
    manager.connect()
    try await fixture.waitForLog("No usable network - dial paused until one is reported")

    // Then - the dial's first iteration ended before its attempt: no DID, no AUTH pack, no socket
    #expect(fixture.navia.generated == 0)
    #expect(fixture.authPacks.isEmpty)
    #expect(fixture.connecting.dials == 0)

    // When - the app returns to the foreground with no network yet
    manager.checkLiveness(backgroundFor: nil)
    try #require(
      await waitUntil {
        fixture.logCount("No usable network - dial paused until one is reported") == 2
      })

    // Then - that dial ends before its attempt too
    #expect(fixture.authPacks.isEmpty)
    #expect(fixture.connecting.dials == 0)

    // When - a new default network is reported: nothing is dialled within its debounce
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: Self.debounce - Self.oneMillisecond)
    #expect(fixture.connecting.dials == 0)

    // ...and once the change settles it dials exactly once
    fixture.clock.advance(by: .milliseconds(2))
    try await fixture.waitForDials(1)
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 1)
  }

  @Test(
    "a delivery still decoding when its socket's network is lost is not ACKed on that socket, and its redelivery is absorbed"
  )
  func deliveryAcrossANetworkLoss() async throws {
    // Given - socket A dialled and authenticated on network 1 with a live handler, and a delivery
    // still decoding. The first dedupe insert records it and a later one finds it.
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    let handled = Timeline()
    manager.addMessageHandler(id: "test-handler") { json in handled.record(json) }
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try #require(await waitUntil { manager.activeJobCount == 1 })
    let deliveryFrame = fixture.stubDelivery(unpack: .seconds(2))
    socketA.emit(.text(deliveryFrame))
    try await fixture.waitForSleepers(2)

    // When - network 1 is lost while the delivery decodes, and the unpack then finishes
    manager.onDefaultNetworkChanged(nil)
    fixture.clock.advance(by: .milliseconds(2_001))
    try await fixture.waitForLog("WebSocket not open, cannot send ACK")

    // Then - a network loss retires nothing, so the handler ran, but no ACK was written to the
    // lost socket (every ACK here packs to the probe's frame)
    #expect(handled.events.count == 1)
    #expect(probesSent(socketA) == 0)

    // When - network 2 arrives, socket B authenticates, and the mediator redelivers
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try await fixture.waitForDials(2)
    try await fixture.openAndAuthenticate(socketB, manager)
    socketB.emit(.text(deliveryFrame))
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(2_001))

    // Then - the de-duplication absorbs the copy: no second handler run, and it is ACKed on B
    try await waitForProbe(socketB)
    #expect(handled.events.count == 1)
  }

  // MARK: - Inbound frames across a redial or a disconnect

  @Test(
    "a delivery still decoding when a liveness redial replaces its socket is still handled and ACKed"
  )
  func deliveryAcrossAProbeRedial() async throws {
    // Given - socket A authenticated with a live handler, and a delivery it received before the
    // probe went out, whose unpack outlasts the probe budget
    let manager = try await fixture.authenticatedManager()
    let handled = Timeline()
    manager.addMessageHandler(id: "test-handler") { json in handled.record(json) }
    let deliveryFrame = fixture.stubDelivery(unpack: Self.probeTimeout + .seconds(2))
    socketA.emit(.text(deliveryFrame))
    try await fixture.waitForSleepers(2)

    // When - the probe goes unanswered, so socket A is cancelled and redialled while the delivery
    // still decodes
    manager.checkLiveness()
    try await waitForProbe(socketA)
    try await fixture.waitForSleepers(3)
    fixture.clock.advance(by: Self.probeTimeout + Self.oneMillisecond)
    try #require(await waitUntil { socketA.cancelled })
    try await fixture.waitForDials(2)
    #expect(handled.events.isEmpty, "the delivery was decoded before the redial")

    // ...and the unpack then finishes
    fixture.clock.advance(by: .seconds(2))

    // Then - a redial retires nothing: the delivery is applied and ACKed
    try await expectDeliveryApplied(handled)
  }

  @Test(
    "a delivery still decoding when a network redial replaces its socket is still handled and ACKed"
  )
  func deliveryAcrossANetworkRedial() async throws {
    // Given - socket A dialled and authenticated on network 1 with a live handler, and a delivery
    // whose unpack outlasts the network-change debounce
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    let handled = Timeline()
    manager.addMessageHandler(id: "test-handler") { json in handled.record(json) }
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try #require(await waitUntil { manager.activeJobCount == 1 })
    let deliveryFrame = fixture.stubDelivery(unpack: Self.debounce + .seconds(2))
    socketA.emit(.text(deliveryFrame))
    try await fixture.waitForSleepers(2)

    // When - a handover closes socket A and redials while the delivery still decodes
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(3)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try await fixture.waitForDials(2)
    #expect(socketA.closeReasons == ["Default network changed"])
    #expect(handled.events.isEmpty, "the delivery was decoded before the redial")

    // ...and the unpack then finishes
    fixture.clock.advance(by: .seconds(2))

    // Then
    try await expectDeliveryApplied(handled)
  }

  @Test("a delivery still decoding when its socket drops is still handled and ACKed")
  func deliveryAcrossADrop() async throws {
    // Given - socket A authenticated with a live handler, and a delivery whose unpack outlasts the
    // first reconnect backoff
    let manager = try await fixture.authenticatedManager()
    let handled = Timeline()
    manager.addMessageHandler(id: "test-handler") { json in handled.record(json) }
    let deliveryFrame = fixture.stubDelivery(unpack: .seconds(5))
    socketA.emit(.text(deliveryFrame))
    try await fixture.waitForSleepers(2)

    // When - socket A drops and the reconnect dials socket B while the delivery still decodes
    socketA.emit(.closed(code: 1006, reason: "connection lost"))
    try await fixture.waitForSleepers(3)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    #expect(handled.events.isEmpty, "the delivery was decoded before the reconnect")

    // ...and the unpack then finishes
    fixture.clock.advance(by: .seconds(5))

    // Then
    try await expectDeliveryApplied(handled)
  }

  @Test("an ACK whose pack outlasts a lock and re-login is sent on neither socket")
  func ackPackOutlastsARelogin() async throws {
    // Given - socket A authenticated with a live handler, and a delivery whose ACK is still
    // packing when the app lock ends the connection
    let manager = try await fixture.authenticatedManager()
    manager.addMessageHandler(id: "test-handler") { _ in }
    let deliveryFrame = fixture.stubDelivery(unpack: .zero)
    let ackPack = TestGate()
    fixture.packer.answer { call in
      guard !call.openNavia else { return .packed(ManagerFixture.packedAuth) }
      try await ackPack.wait()
      return .packed(Self.packedDeliveryAck)
    }
    socketA.emit(.text(deliveryFrame))
    try #require(await waitUntil { fixture.ifOpenPacks.count == 1 })

    // When - a lock and re-login open socket B, and only then does the pack return
    manager.disconnect()
    manager.connect()
    try await fixture.waitForDials(2)
    try await fixture.open(socketB)
    #expect(manager.isSocketOpen)
    ackPack.open()
    try await fixture.waitForLog("ACK dropped: its connection was closed by disconnect")

    // Then - the delivery belongs to the retired connection: the mediator would not match its
    // ACK on B, and redelivers it after login
    #expect(!socketA.sent.contains(Self.packedDeliveryAck))
    #expect(!socketB.sent.contains(Self.packedDeliveryAck))
  }

  @Test("a text frame the listener queues as disconnect lands keeps the generation it arrived on")
  func frameQueuedAsDisconnectLands() async throws {
    // Given - socket A authenticated with a live handler
    let manager = try await fixture.authenticatedManager()
    manager.addMessageHandler(id: "test-handler") { _ in }
    let deliveryFrame = fixture.stubDelivery(unpack: .zero)

    // When - the app lock's disconnect() lands after the listener checked that it still owns the
    // connection, and before it queues the frame
    fixture.sink.onFirstLine(
      matching: { $0.hasPrefix("RECEIVED MESSAGE") }, { manager.disconnect() })
    socketA.emit(.text(deliveryFrame))
    try #require(await waitUntil { fixture.sink.fired }, "the manager logged nothing")
    try await fixture.waitForLog("Frame of a connection closed by disconnect - left for redelivery")

    // Then - the frame carries socket A's generation, which disconnect() retired, so it is dropped
    // unread
    #expect(!manager.isConnected)
    #expect(!fixture.navia.unpacked.contains(ManagerFixture.deliveryPayload))
    #expect(fixture.journal.admitted.isEmpty)
  }

  // MARK: - Inbound journal

  @Test("the mediator's AUTH ACK writes no journal row")
  func authAckWritesNoRow() async throws {
    // Given - a handler registered before the dial, as a live session has
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.addMessageHandler(id: "test-handler") { _ in }

    // When - socket A authenticates through the mediator's direct ACK
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    try await fixture.waitForLog("Direct frame - not ACKed")
    fixture.clock.advance(by: .seconds(60))

    // Then - the ACK is transport only
    #expect(manager.isConnected)
    #expect(fixture.journal.admitted.isEmpty)
  }

  @Test(
    "should prune settled journal rows older than the retention once the connection has stayed authenticated for the settle delay"
  )
  func pruneAfterTheSettleDelay() async throws {
    // Given - socket A has just authenticated
    let manager = try await fixture.authenticatedManager()
    try await fixture.waitForSleepers(1)

    // When - a moment short of the settle delay passes
    fixture.clock.advance(by: AppConstants.WebSocket.inboxJournalPruneSettle - .milliseconds(1))

    // Then - nothing is pruned yet
    #expect(fixture.journal.cutoffs.isEmpty)

    // When - the settle delay is reached
    fixture.clock.advance(by: .milliseconds(1))

    // Then - the rows older than the retention are deleted, once
    try #require(await waitUntil { fixture.journal.cutoffs.count == 1 })
    let retention = WebSocketManager.milliseconds(AppConstants.WebSocket.inboxJournalRetention)
    #expect(fixture.journal.cutoffs == [fixture.wallClock.currentTimeMillis - retention])
    _ = manager
  }

  @Test("should not prune when disconnect lands within the settle delay")
  func noPruneAfterADisconnect() async throws {
    // Given - socket A has just authenticated
    let manager = try await fixture.authenticatedManager()
    try await fixture.waitForSleepers(1)

    // When - the app lock ends the connection halfway through the settle delay
    fixture.clock.advance(by: AppConstants.WebSocket.inboxJournalPruneSettle / 2)
    manager.disconnect()
    fixture.clock.advance(by: AppConstants.WebSocket.inboxJournalPruneSettle * 2)

    // Then - nothing is pruned: the redelivered backlog may still need its rows after login
    #expect(fixture.journal.cutoffs.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test("should prune at most once per interval across a lock and re-login")
  func pruneOncePerInterval() async throws {
    // Given - socket A authenticated and stayed up past the settle delay, so it pruned
    let manager = try await fixture.authenticatedManager()
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: AppConstants.WebSocket.inboxJournalPruneSettle)
    try #require(await waitUntil { fixture.journal.cutoffs.count == 1 })

    // When - a lock and re-login authenticate socket B, which stays up past the settle delay
    manager.disconnect()
    manager.connect()
    try await fixture.waitForDials(2)
    try await fixture.openAndAuthenticate(socketB, manager)
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: AppConstants.WebSocket.inboxJournalPruneSettle)
    try #require(await waitUntil { manager.activeJobCount == 0 })

    // Then - the prune the interval allows has already run
    #expect(fixture.journal.cutoffs.count == 1)
  }

  @Test("should keep the connection when the prune fails")
  func pruneFails() async throws {
    // Given - an authenticated socket, and a database that fails the delete
    let manager = try await fixture.authenticatedManager()
    fixture.journal.failPrunes(with: TestFailure("database unavailable"))
    try await fixture.waitForSleepers(1)

    // When
    fixture.clock.advance(by: AppConstants.WebSocket.inboxJournalPruneSettle)
    try await fixture.waitForLog("Journal prune failed (TestFailure)")

    // Then - the prune was tried, and the connection is untouched
    #expect(fixture.journal.cutoffs.count == 1)
    #expect(manager.isConnected)
    #expect(!socketA.cancelled)
    #expect(socketA.closes.isEmpty)
    #expect(fixture.connecting.dials == 1)
  }
}
