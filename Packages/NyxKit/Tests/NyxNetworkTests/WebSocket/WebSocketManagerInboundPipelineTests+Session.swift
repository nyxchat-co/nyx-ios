import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// Disconnect and a closed Navia, the background and the key gate, and the control lane, of
/// `WebSocketManagerInboundPipelineTests`.
extension WebSocketManagerInboundPipelineTests {
  /// Holds the unpack of `payload` until the returned gate opens, then unpacks it to `message`.
  func holdUnpack(_ payload: String, _ message: UnpackedMessage) -> TestGate {
    let gate = TestGate()
    fixture.navia.stubUnpack(payload) { _ in
      try await gate.wait()
      return .unpacked(message)
    }
    return gate
  }

  /// Waits until the unpack of `payload` has started.
  func waitForUnpack(
    _ payload: String, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try #require(
      await waitUntil { fixture.navia.unpacked.contains(payload) }, "\(payload) not unpacked",
      sourceLocation: sourceLocation)
  }

  /// Holds the main decode stage on a frame of its own until the returned gate opens, so the
  /// frames fed after it wait in its queue, as they wait in Android's tests until the test
  /// scheduler runs.
  func holdMainDecode(_ manager: WebSocketManager) async throws -> TestGate {
    let gate = holdUnpack("p-blocker", Inbound.message("m-blocker"))
    manager.onInboundFrame("p-blocker")
    try await waitForUnpack("p-blocker")
    return gate
  }

  /// A task that waits for `manager`'s inbound idle and then records `returned` in `timeline`,
  /// with the events `handled` holds by then.
  func idleWait(
    _ manager: WebSocketManager, recordingIn timeline: Timeline, handled: Timeline? = nil
  ) -> Task<Void, any Error> {
    Task {
      try await manager.awaitInboundIdle()
      timeline.record((["returned"] + (handled?.events ?? [])).joined(separator: ":"))
    }
  }

  // MARK: - Disconnect and a closed Navia

  @Test("a frame queued before disconnect is neither unpacked, recorded, handled nor ACKed")
  func frameQueuedBeforeDisconnect() async throws {
    // Given - a delivery the socket received just before the app lock ended the connection,
    // queued behind a frame the decode stage is still unpacking
    let (manager, events) = recordingManager()
    let held = try await holdMainDecode(manager)
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("p-1", Inbound.message("m-1"))))

    // When - disconnect() lands before the decode stage reaches the frame
    manager.disconnect()
    held.open()
    try await waitForIdle(manager)

    // Then - Navia is never asked, and nothing is recorded, handed out or ACKed, so the
    // mediator redelivers the message after login
    #expect(!fixture.navia.unpacked.contains("p-1"))
    #expect(fixture.journal.admitted.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
    #expect(events.events.isEmpty)
  }

  @Test("a message decoded before disconnect is neither recorded, handled nor ACKed")
  func messageDecodedBeforeDisconnect() async throws {
    // Given - m-1's handler is held, so m-2 waits decoded in the dispatch queue
    let gate = TestGate()
    let manager = fixture.manager()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let id = Self.idOf(json)
      events.record(id)
      if id == "m-1" { try await gate.wait() }
    }
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("p-1", Inbound.message("m-1"))))
    manager.onInboundFrame(Inbound.delivery("delivery-2", frame("p-2", Inbound.message("m-2"))))
    try await waitForEvents(events, 1)
    try await waitForBacklog(manager, 2)
    #expect(fixture.navia.unpacked == ["p-1", "p-2"])
    #expect(events.events == ["m-1"])

    // When - the app lock ends the connection, and m-1's handler returns afterwards
    manager.disconnect()
    gate.open()
    try await waitForIdle(manager)

    // Then - only m-1 was recorded and handled, and neither delivery was ACKed
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.admitted.count == 1)
    #expect(fixture.packer.calls.isEmpty)
  }

  @Test("a message whose handlers are running when disconnect lands keeps its row but is not ACKed")
  func handlersRunningAtDisconnect() async throws {
    // Given - m-1's handler is running
    let gate = TestGate()
    let manager = fixture.manager()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      events.record(Self.idOf(json))
      try await gate.wait()
    }
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("p-1", Inbound.message("m-1"))))
    try await waitForEvents(events, 1)
    #expect(fixture.journal.admitted.count == 1)

    // When - disconnect() lands, and the handler then returns
    manager.disconnect()
    gate.open()
    try await waitForIdle(manager)

    // Then - the row stays, so the redelivery after login is de-duplicated, and no ACK is
    // packed for a connection that is gone
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.admitted.count == 1)
    #expect(fixture.packer.calls.isEmpty)
  }

  @Test(
    "the redelivery of a message whose handlers were removed before disconnect reaches the handlers once they are registered again"
  )
  func redeliveryAfterTheHandlersCameBack() async throws {
    // Given - a dedupe table that records each id once, and m-1 queued on the live connection,
    // its unpack still running
    let held = holdUnpack("p-1", Inbound.message("m-1"))
    let manager = fixture.manager()
    let events = Timeline()
    let handler: WebSocketManager.MessageHandler = { json in events.record(Self.idOf(json)) }
    manager.addMessageHandler(id: Inbound.handlerID, handler)
    manager.onInboundFrame(Inbound.delivery("delivery-1", "p-1"))
    try await waitForUnpack("p-1")

    // When - the session is torn down with the handlers removed before disconnect()
    manager.removeMessageHandler(id: Inbound.handlerID)
    manager.disconnect()
    held.open()
    try await waitForIdle(manager)

    // ...and after login the handlers are back and the mediator redelivers m-1
    manager.addMessageHandler(id: Inbound.handlerID, handler)
    manager.onInboundFrame(Inbound.delivery("delivery-2", "p-1"))
    try await waitForIdle(manager)

    // Then - the redelivery reached the handlers, was recorded once and ACKed by its own id
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.admitted == ["m-1"])
    #expect(ackedIDs == ["delivery-2"])
  }

  @Test("a frame tagged with a generation retired by disconnect is dropped")
  func frameOfARetiredGeneration() async throws {
    // Given - disconnect() has retired the first connection
    let (manager, events) = recordingManager()
    manager.disconnect()

    // When - a frame of that connection reaches the pipeline afterwards
    manager.onInboundFrame(
      Inbound.delivery("delivery-1", frame("p-1", Inbound.message("m-1"))), generation: 0)
    try await waitForIdle(manager)

    // Then - it is dropped before the unpack
    #expect(fixture.navia.unpacked.isEmpty)
    #expect(events.events.isEmpty)

    // When - a frame of the current generation arrives
    manager.onInboundFrame(Inbound.delivery("delivery-2", frame("p-2", Inbound.message("m-2"))))
    try await waitForIdle(manager)

    // Then - it goes through as usual
    #expect(events.events == ["m-2"])
    #expect(ackedIDs == ["delivery-2"])
  }

  @Test("a DatabaseException frame queued before disconnect neither probes the store nor counts")
  func databaseFrameQueuedBeforeDisconnect() async throws {
    // Given - two deliveries of a frame that fails with a DatabaseError, queued when the app
    // lock ends the connection
    failUnpack("database-1", Inbound.databaseError)
    let (manager, seen) = seeingManager()
    let held = try await holdMainDecode(manager)
    manager.onInboundFrame(Inbound.delivery("delivery-1", "database-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-2", "database-1"))

    // When
    manager.disconnect()
    held.open()
    try await waitForIdle(manager)

    // Then - the store was never probed and nothing reached the handlers
    #expect(fixture.navia.probes == 0)
    #expect(seen.events.isEmpty)

    // When - after login the mediator redelivers it twice on the live connection
    manager.onInboundFrame(Inbound.delivery("delivery-3", "database-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-4", "database-1"))
    try await waitForIdle(manager)

    // Then - the count started at the first live delivery, so two stay below the cap
    #expect(fixture.packer.calls.isEmpty)

    // When - the third live delivery fails the same way
    manager.onInboundFrame(Inbound.delivery("delivery-5", "database-1"))
    try await waitForIdle(manager)

    // Then - it is the one ACKed
    #expect(ackedIDs == ["delivery-5"])
  }

  @Test("a DatabaseException frame whose unpack outlasts disconnect never probes the store")
  func unpackOutlastingDisconnect() async throws {
    // Given - a delivery whose unpack is still running when the app lock ends the connection,
    // and then fails with a DatabaseError
    let unpackGate = TestGate()
    fixture.navia.stubUnpack("database-1") { _ in
      try await unpackGate.wait()
      return .failed(Inbound.databaseError)
    }
    let (manager, seen) = seeingManager()
    manager.onInboundFrame(Inbound.delivery("delivery-1", "database-1"))
    try await waitForUnpack("database-1")
    #expect(fixture.navia.unpacked.count == 1)

    // When
    manager.disconnect()
    unpackGate.open()
    try await waitForIdle(manager)

    // Then - the retired frame is dropped before the store probe, and reaches no handler
    #expect(fixture.navia.probes == 0)
    #expect(seen.events.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
  }

  @Test("a DatabaseException frame whose store probe outlasts disconnect is not counted")
  func databaseProbeOutlastingDisconnect() async throws {
    // Given - a frame that fails with a DatabaseError, and a store probe that is still reading
    // when the app lock ends the connection. Navia is still open, so the probe then answers.
    failUnpack("database-1", Inbound.databaseError)
    let probeGate = TestGate()
    fixture.navia.answerProbe {
      try await probeGate.wait()
      return ""
    }
    let (manager, seen) = seeingManager()
    manager.onInboundFrame(Inbound.delivery("delivery-1", "database-1"))
    try #require(await waitUntil { fixture.navia.probes == 1 })

    // When
    manager.disconnect()
    probeGate.open()
    try await waitForIdle(manager)

    // Then - the retired frame reached no handler
    #expect(seen.events.isEmpty)

    // When - after login the mediator redelivers it twice on the live connection
    manager.onInboundFrame(Inbound.delivery("delivery-2", "database-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-3", "database-1"))
    try await waitForIdle(manager)

    // Then - the retired delivery was not counted, so two live failures stay below the cap
    #expect(fixture.packer.calls.isEmpty)

    // When - the third live delivery fails the same way
    manager.onInboundFrame(Inbound.delivery("delivery-4", "database-1"))
    try await waitForIdle(manager)

    // Then - it is the one ACKed
    #expect(ackedIDs == ["delivery-4"])
  }

  @Test("a non-DIDComm failure whose store probe outlasts disconnect is not counted")
  func foreignFailureProbeOutlastingDisconnect() async throws {
    // Given - a frame that fails with an error from outside Navia's error type, and a store
    // probe that is still reading when the app lock ends the connection. Navia is still open,
    // so the probe then answers.
    let cap = AppConstants.WebSocket.maxTransientUnpackAttempts
    failUnpack("runtime-1", Inbound.foreignFailure)
    let probeGate = TestGate()
    fixture.navia.answerProbe {
      try await probeGate.wait()
      return ""
    }
    let (manager, seen) = seeingManager()
    manager.onInboundFrame(Inbound.delivery("delivery-retired", "runtime-1"))
    try #require(await waitUntil { fixture.navia.probes == 1 })

    // When
    manager.disconnect()
    probeGate.open()
    try await waitForIdle(manager)

    // Then - the retired frame reached no handler
    #expect(seen.events.isEmpty)

    // When - after login the mediator redelivers it on the live connection until just before
    // the cap
    for attempt in 1..<cap {
      manager.onInboundFrame(Inbound.delivery("delivery-\(attempt)", "runtime-1"))
    }
    try await waitForIdle(manager)

    // Then - the retired delivery was not counted, so the live failures stay below the cap
    #expect(fixture.packer.calls.isEmpty)

    // When - the live delivery that reaches the cap fails the same way
    manager.onInboundFrame(Inbound.delivery("delivery-\(cap)", "runtime-1"))
    try await waitForIdle(manager)

    // Then - it is the one ACKed
    #expect(ackedIDs == ["delivery-\(cap)"])
  }

  @Test("an authenticated message with no handler registered is neither recorded nor ACKed")
  func noHandlerRegistered() async throws {
    // Given - no handler is registered yet
    let payload = frame("p-1", Inbound.message("m-1"))
    let manager = fixture.manager()

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", payload))
    try await waitForIdle(manager)

    // Then - no row and no ACK, so the mediator redelivers it
    #expect(fixture.journal.admitted.isEmpty)
    #expect(fixture.packer.calls.isEmpty)

    // When - a handler is registered and the mediator redelivers it
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in events.record(Self.idOf(json)) }
    manager.onInboundFrame(Inbound.delivery("delivery-2", payload))
    try await waitForIdle(manager)

    // Then - it reaches the handler, and only that delivery is recorded and ACKed
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.admitted == ["m-1"])
    #expect(ackedIDs == ["delivery-2"])
  }

  @Test("a frame whose unpack finds Navia closed is not handed to the handlers as a raw frame")
  func unpackFindsNaviaClosed() async throws {
    // Given - the app lock closed Navia, so the unpack fails without reopening it. Every check
    // below turns on the closed-Navia answer: without it the frame would go to the handlers raw
    // and be settled like any other failure, so with the probe answering it would be probed,
    // counted and ACKed on its third delivery.
    fixture.navia.stubUnpack("closed-1") { _ in .naviaClosed }
    let (manager, seen) = seeingManager()

    // When - the frame arrives three times
    for attempt in 1...3 {
      manager.onInboundFrame(Inbound.delivery("delivery-\(attempt)", "closed-1"))
    }
    try await waitForIdle(manager)

    // Then - no raw frame reached the handlers, the store was not probed, and nothing was
    // recorded or ACKed
    #expect(seen.events.isEmpty)
    #expect(fixture.navia.probes == 0)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(fixture.packer.calls.isEmpty)

    // When - Navia is open again and the frame now fails with a DatabaseError twice
    failUnpack("closed-1", Inbound.databaseError)
    manager.onInboundFrame(Inbound.delivery("delivery-4", "closed-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-5", "closed-1"))
    try await waitForIdle(manager)

    // Then - the closed-Navia deliveries were not counted, so two failures stay below the cap
    #expect(fixture.packer.calls.isEmpty)
  }

  @Test("an ACK whose pack finds Navia closed is dropped without failing the pipeline")
  func ackPackFindsNaviaClosed() async throws {
    // Given - Navia is closed, so every ACK pack fails without reopening it
    fixture.packer.answer { _ in .naviaClosed }
    let (manager, events) = recordingManager()

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("p-1", Inbound.message("m-1"))))
    manager.onInboundFrame(Inbound.delivery("delivery-2", frame("p-2", Inbound.message("m-2"))))
    try await waitForIdle(manager)

    // Then - both messages were handled, each ACK was tried once and dropped as closed, and no
    // ACK failure was reported
    #expect(events.events == ["m-1", "m-2"])
    #expect(ackPacks == 2)
    #expect(
      flowLines.filter { $0 == "ACK dropped: Navia closed - the mediator redelivers" }.count == 2)
    #expect(
      !fixture.sink.entries.contains {
        $0.category == NyxLog.Category.inbound.name && $0.level == .error
      })
  }

  // MARK: - The background and the key gate

  @Test(
    "a frame on a socket opened in the foreground is handled, recorded and ACKed while the app is in the background"
  )
  func frameInTheBackground() async throws {
    // Given - decision B: only the redial of a lost socket waits for the foreground
    fixture.foreground = false
    let (manager, handled) = recordingManager()
    fixture.navia.stubUnpack("payload-1", to: Inbound.message("m-1"))

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", "payload-1"))
    try await waitForIdle(manager)

    // Then
    #expect(handled.events == ["m-1"])
    #expect(fixture.journal.admitted.count == 1)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("awaitInboundIdle returns at once while no message is in the handlers")
  func idleReturnsAtOnce() async throws {
    // Given - a message that has been through its handlers
    let manager = fixture.manager()
    manager.addMessageHandler(id: Inbound.handlerID) { _ in }
    manager.onInboundFrame(frame("f-1", Inbound.message("m-1")))
    try await waitForIdle(manager)

    // When
    let returned = Timeline()
    let idle = idleWait(manager, recordingIn: returned)

    // Then
    #expect(await waitUntil { !returned.events.isEmpty })
    idle.cancel()
  }

  @Test(
    "awaitInboundIdle after disconnect waits for a message already past its retire check, and no later message of that connection reaches a handler"
  )
  func idleWaitsForAMessagePastItsRetireCheck() async throws {
    // Given - m-1 passed the retire check and is being admitted to the journal, which
    // takes a while; m-2 is queued behind it
    let insertGate = TestGate()
    fixture.journal.answerAdmits { _ in try await insertGate.wait() }
    let (manager, handled) = recordingManager()
    manager.onInboundFrame(frame("f-1", Inbound.message("m-1")))
    manager.onInboundFrame(frame("f-2", Inbound.message("m-2")))
    try #require(await waitUntil { fixture.journal.admitted.count == 1 })
    #expect(handled.events.isEmpty)

    // When - the socket goes down and the session close waits for the handlers
    manager.disconnect()
    let returned = Timeline()
    let idle = idleWait(manager, recordingIn: returned, handled: handled)

    // Then - the wait holds while m-1 has yet to reach its handlers
    #expect(
      await !waitUntil(timeout: .milliseconds(100)) { !returned.events.isEmpty },
      "the wait returned before m-1's handlers ran")

    // When - the row is written
    insertGate.open()
    try await idle.value

    // Then - the wait returned once m-1's handlers had run, and m-2 reached none and wrote no
    // row, for the mediator to redeliver
    #expect(returned.events == ["returned:m-1"])
    try await waitForIdle(manager)
    #expect(handled.events == ["m-1"])
    #expect(fixture.journal.admitted.count == 1)
    #expect(ackedIDs.isEmpty)
  }

  @Test(
    "a handler running at the session close finishes its Navia read on the store still open, and Navia is shut after it"
  )
  func handlerReadBeforeTheShut() async throws {
    // Given - the handler's store is a real NaviaManager on the session's key gate, opened in
    // the session, and a message whose handler is still running when the session closes
    let navia = HandlerNavia(keyGate: fixture.keyGate)
    let handlerNavia = navia.manager
    try await handlerNavia.initialize()
    let resume = TestGate()
    let manager = fixture.manager()
    let entered = Timeline()
    let reads = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      guard Self.idOf(json) == "m-1" else { return }
      entered.record("m-1")
      try await resume.wait()
      do {
        reads.record(try await handlerNavia.get(category: Inbound.category, key: "pending-record"))
      } catch {
        reads.record("failed: \(type(of: error))")
      }
    }
    manager.onInboundFrame(frame("f-1", Inbound.message("m-1")))
    try await waitForEvents(entered, 1)

    // When - the session closes the way the session's end does: the gate shuts, the socket goes
    // down, the close waits for the handlers, and Navia is shut
    fixture.keyGate.close()
    manager.disconnect()
    let closed = Timeline()
    let close = Task {
      try await manager.awaitInboundIdle()
      await handlerNavia.close()
      closed.record("closed")
    }

    // Then - Navia stays open while the handler runs
    #expect(await !waitUntil(timeout: .milliseconds(100)) { !closed.events.isEmpty })
    #expect(await handlerNavia.isInitialized(), "Navia was shut under a running handler")

    // When - the handler carries on
    resume.open()
    try await close.value
    try await waitForIdle(manager)

    // Then - its read came from the store the session had open, and Navia was shut after it,
    // with nothing opened again and nothing refused
    #expect(reads.events == [HandlerNavia.storedValue])
    #expect(closed.events == ["closed"])
    #expect(await !handlerNavia.isInitialized())
    #expect(navia.constructions == 1, "a Navia instance was built after the session's open")
    #expect(fixture.keyGate.refusalCount() == 0)
    #expect(!managerWarnings.contains(Inbound.keyGateWarning))
  }

  @Test(
    "a handler that outlasts the session close's wait and then needs the shut Navia is refused, without a crash and with a warning"
  )
  func handlerMeetingTheShutNavia() async throws {
    // Given - the handlers' store is a real NaviaManager on the session's key gate, and a
    // message whose handlers are still running when the session closes and keep running past
    // the close's wait for them, so Navia is shut by the time they ask for it
    let navia = HandlerNavia(keyGate: fixture.keyGate)
    let handlerNavia = navia.manager
    let resume = TestGate()
    let manager = fixture.manager()
    let entered = Timeline()
    let handled = Timeline()
    // One handler turns the failure into an error result, as NaviaRepositoryImpl does; the
    // other lets it escape.
    manager.addMessageHandler(id: "repository") { json in
      if Self.idOf(json) == "m-1" {
        entered.record("m-1")
        try await resume.wait()
        _ = try? await handlerNavia.get(category: Inbound.category, key: "pending-record")
      }
      handled.record(Self.idOf(json))
    }
    manager.addMessageHandler(id: "escaping") { json in
      if Self.idOf(json) == "m-1" {
        try await resume.wait()
        _ = try await handlerNavia.get(category: Inbound.category, key: "pending-record")
      }
    }
    manager.onInboundFrame(frame("f-1", Inbound.message("m-1")))
    try await waitForEvents(entered, 1)
    #expect(fixture.journal.admitted == ["m-1"], "m-1 was not recorded before its handlers ran")

    // When - the session closes: the gate shuts and the socket goes down, and once the close
    // has stopped waiting for them, the handlers carry on and ask Navia, which the close has
    // shut, for a record
    fixture.keyGate.close()
    manager.disconnect()
    resume.open()
    try await waitForIdle(manager)

    // Then - Navia was not opened again, and the refusals were counted
    #expect(navia.constructions == 0, "a Navia instance was built")
    #expect(await !handlerNavia.isInitialized())
    #expect(fixture.keyGate.refusalCount(.naviaOpen) == 2)

    // Then - the message is left incomplete, and says so in every build: its row waits PENDING
    // with the attempt given back, so its redelivery is handled again
    #expect(handled.events == ["m-1"])
    #expect(fixture.journal.state(of: "m-1") == .pending)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 0)
    #expect(
      managerWarnings.contains(Inbound.keyGateWarning),
      "no warning for the incomplete message: \(managerWarnings)")
    #expect(fixture.packer.calls.isEmpty)

    // When - the next frame arrives
    manager.onInboundFrame(frame("f-2", Inbound.message("m-2")))
    try await waitForIdle(manager)

    // Then - the pipeline carried on
    #expect(handled.events == ["m-1", "m-2"])
    #expect(managerWarnings.filter { $0 == Inbound.keyGateWarning }.count == 1)
  }

  @Test("a message whose handlers need no key after the session close draws no key gate warning")
  func noKeyNeededAfterTheClose() async throws {
    // Given
    let manager = fixture.manager()
    manager.addMessageHandler(id: Inbound.handlerID) { _ in }
    fixture.keyGate.close()

    // When
    manager.onInboundFrame(frame("f-1", Inbound.message("m-1")))
    try await waitForIdle(manager)

    // Then
    #expect(!managerWarnings.contains(Inbound.keyGateWarning))
  }

  @Test("a key gate refusal other than a Navia open while the handlers run draws no warning")
  func otherRefusalDrawsNoWarning() async throws {
    // Given - the database passphrase, asked for while the gate is closed
    let manager = fixture.manager()
    let keyGate = fixture.keyGate
    manager.addMessageHandler(id: Inbound.handlerID) { _ in
      try? keyGate.requireOpen(.databasePassphrase)
    }
    keyGate.close()

    // When
    manager.onInboundFrame(frame("f-1", Inbound.message("m-1")))
    try await waitForIdle(manager)

    // Then - refused, and not taken for a Navia open the session close cut off
    #expect(keyGate.refusalCount(.databasePassphrase) == 1)
    #expect(!managerWarnings.contains(Inbound.keyGateWarning))
  }
}
