import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The tests of `WebSocketManagerInboundPipelineTests` on liveness; body decoding.
extension WebSocketManagerInboundPipelineTests {
  // MARK: - Liveness

  @Test("a throwing handler skips neither the other handlers nor later frames")
  func throwingHandler() async throws {
    // Given - one handler that throws on the first message, one that records everything
    let first = frame("f-1", Inbound.message("m-1"))
    let second = frame("f-2", Inbound.message("m-2"))
    let manager = fixture.manager()
    let thrower = Timeline()
    let recorder = Timeline()
    manager.addMessageHandler(id: "thrower") { json in
      let id = Self.idOf(json)
      if id == "m-1" { throw TestFailure("handler failure") }
      thrower.record(id)
    }
    manager.addMessageHandler(id: Inbound.handlerID) { json in recorder.record(Self.idOf(json)) }

    // When
    manager.onInboundFrame(first)
    manager.onInboundFrame(second)
    try await waitForIdle(manager)

    // Then
    #expect(recorder.events == ["m-1", "m-2"])
    #expect(thrower.events == ["m-2"])
  }

  @Test(
    "a handler leaking a TimeoutCancellationException from withTimeout leaves the pipeline running")
  func handlerLeakingACancellation() async throws {
    // Given - a handler whose own timed-out wait lets its CancellationError escape it
    let first = frame("f-1", Inbound.message("m-1"))
    let second = frame("f-2", Inbound.message("m-2"))
    let manager = fixture.manager()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let id = Self.idOf(json)
      if id == "m-1" {
        // A wait its own timeout cut short
        let timedOut = Task { try await Task.sleep(for: .seconds(3_600)) }
        timedOut.cancel()
        try await timedOut.value
      }
      events.record(id)
    }

    // When
    manager.onInboundFrame(first)
    manager.onInboundFrame(second)
    try await waitForIdle(manager)

    // Then - the first message's handler was cut short, the pipeline carried on
    #expect(events.events == ["m-2"])

    // And - it keeps accepting frames afterwards
    manager.onInboundFrame(frame("f-3", Inbound.message("m-3")))
    try await waitForIdle(manager)
    #expect(events.events == ["m-2", "m-3"])
  }

  @Test("an unpack failure reaches no handler, and the frames after it keep their order")
  func unpackFailureKeepsItsPlace() async throws {
    // Given - the first frame is not DIDComm, the second is
    let second = frame("f-2", Inbound.message("m-2"))
    let (manager, events) = recordingManager()

    // When
    manager.onInboundFrame("not-didcomm")
    manager.onInboundFrame(second)
    try await waitForIdle(manager)

    // Then - the failed frame is not dispatched, and the next one is
    #expect(events.events == ["m-2"])
  }

  @Test("an unpackable delivery is ACKed by its delivery id and no handler sees the raw frame")
  func unpackableDelivery() async throws {
    // Given - a delivery the FFI cannot unpack, and a handler that would hold it
    failUnpack("poison-1", Inbound.unpackingError)
    let raw = Inbound.delivery("delivery-poison", "poison-1")
    let gate = TestGate()
    let manager = fixture.manager()
    let seen = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      seen.record(json)
      try await gate.wait()
    }

    // When
    manager.onInboundFrame(raw)
    try await waitForIdle(manager)

    // Then - no handler has the raw frame, and its delivery is ACKed without waiting for one:
    // exactly one ACK, naming the delivery id, and no dedupe row for a frame with no message id
    #expect(seen.events.isEmpty)
    #expect(ackPacks == 1)
    #expect(ackedIDs == ["delivery-poison"])
    #expect(fixture.journal.admitted.isEmpty)

    // And - a fault of the frame itself settles without probing the store
    #expect(fixture.navia.probes == 0)
  }

  @Test("a first DatabaseException, a GeneralException and a non-DIDComm failure are not ACKed")
  func transientFailuresNotAcked() async throws {
    // Given - deliveries that fail for reasons that may clear on redelivery
    failUnpack("general-1", Inbound.generalError)
    failUnpack("database-1", Inbound.databaseError)
    let frames = [
      Inbound.delivery("delivery-general", "general-1"),
      Inbound.delivery("delivery-database", "database-1"),
      // No unpack result registered: the default non-DIDComm failure
      Inbound.delivery("delivery-plain", "no-entry"),
    ]
    let (manager, seen) = seeingManager()

    // When
    for frame in frames { manager.onInboundFrame(frame) }
    try await waitForIdle(manager)

    // Then - no raw frame reached a handler, and none was ACKed
    #expect(seen.events.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
  }

  /// Delivers the stored message `payload` `AppConstants.WebSocket.maxTransientUnpackAttempts`
  /// times, under a fresh delivery id each time, with every unpack failing with `failure` while
  /// the store answers the probe, and checks that the delivery that reaches the cap is the only
  /// one ACKed, by its own id.
  func expectAckedOnCapDelivery(
    _ payload: String, _ failure: MediatorUnpackFailure,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let cap = AppConstants.WebSocket.maxTransientUnpackAttempts
    failUnpack(payload, failure)
    let deliveries = (1...cap).map { attempt in Inbound.delivery("delivery-\(attempt)", payload) }
    let (manager, seen) = seeingManager()

    // When - every delivery before the cap fails
    for delivery in deliveries.dropLast() { manager.onInboundFrame(delivery) }
    try await waitForIdle(manager, sourceLocation: sourceLocation)

    // Then - no handler saw a raw frame, and none was ACKed
    #expect(seen.events.isEmpty, sourceLocation: sourceLocation)
    #expect(fixture.packer.calls.isEmpty, sourceLocation: sourceLocation)

    // When - the delivery that reaches the cap fails the same way
    manager.onInboundFrame(deliveries[deliveries.count - 1])
    try await waitForIdle(manager, sourceLocation: sourceLocation)

    // Then - that delivery alone is ACKed, by its own id, after the store answered a probe for
    // every delivery; a frame with no message id writes no dedupe row, and no handler saw it
    #expect(seen.events.isEmpty, sourceLocation: sourceLocation)
    #expect(ackedIDs == ["delivery-\(cap)"], sourceLocation: sourceLocation)
    #expect(
      fixture.navia.probedEntries == Array(repeating: Inbound.probeEntry, count: cap),
      sourceLocation: sourceLocation)
    #expect(fixture.journal.admitted.isEmpty, sourceLocation: sourceLocation)
  }

  @Test("a GeneralException frame is ACKed on the delivery that reaches the cap and not before")
  func generalFailureAtTheCap() async throws {
    // Given - a stored message whose unpack task fails on every delivery, as a task that
    // panicked inside Navia's runtime does

    // When / Then
    try await expectAckedOnCapDelivery("general-1", Inbound.generalError)
  }

  @Test("a non-DIDComm failure is ACKed on the delivery that reaches the cap and not before")
  func foreignFailureAtTheCap() async throws {
    // Given - a stored message whose unpack fails with an error from outside Navia's error type

    // When / Then
    try await expectAckedOnCapDelivery("runtime-1", Inbound.foreignFailure)
  }

  @Test("a Rust panic at the FFI is ACKed on the delivery that reaches the cap and not before")
  func rustPanicAtTheCap() async throws {
    // Given - a stored message that panics the unpack on every delivery, which UniFFI reports as
    // an internal error

    // When / Then
    try await expectAckedOnCapDelivery("panic-1", Inbound.rustPanic)
  }

  @Test("a GeneralException frame is neither ACKed nor counted while the store probe fails")
  func generalFailureWhileTheStoreIsDown() async throws {
    // Given - Navia cannot serve the unpack, and the probe read fails the same way
    let cap = AppConstants.WebSocket.maxTransientUnpackAttempts
    failUnpack("general-1", Inbound.generalError)
    fixture.navia.answerProbe { throw TestFailure("General error: Not initialized") }
    let (manager, seen) = seeingManager()

    // When - more deliveries than the cap arrive while the probe fails
    for attempt in 1...(cap + 1) {
      manager.onInboundFrame(Inbound.delivery("delivery-down-\(attempt)", "general-1"))
    }
    try await waitForIdle(manager)

    // Then - no raw frame reached a handler and the store was probed for each, but none was
    // ACKed
    #expect(seen.events.isEmpty)
    #expect(fixture.navia.probes == cap + 1)
    #expect(fixture.packer.calls.isEmpty)

    // When - Navia is closed by the time the probe of one more delivery runs
    fixture.navia.answerProbe { throw NaviaClosedError() }
    manager.onInboundFrame(Inbound.delivery("delivery-closed", "general-1"))
    try await waitForIdle(manager)

    // Then - that delivery is left uncounted and unACKed too
    #expect(fixture.packer.calls.isEmpty)

    // When - the store answers again and the frame fails on every delivery before the cap
    fixture.navia.answerProbe(nil)
    for attempt in 1..<cap {
      manager.onInboundFrame(Inbound.delivery("delivery-\(attempt)", "general-1"))
    }
    try await waitForIdle(manager)

    // Then - the failures while the probe failed left no count behind
    #expect(fixture.packer.calls.isEmpty)

    // When - the delivery that reaches the cap since the store came back fails the same way
    manager.onInboundFrame(Inbound.delivery("delivery-\(cap)", "general-1"))
    try await waitForIdle(manager)

    // Then - it is ACKed by its own id
    #expect(ackedIDs == ["delivery-\(cap)"])
  }

  @Test("a CancellationException from the unpack is neither counted, probed, handed out nor ACKed")
  func cancelledUnpack() async throws {
    // Given - an unpack that raises a stray cancellation on every delivery of one frame, and a
    // message that unpacks behind it
    let cap = AppConstants.WebSocket.maxTransientUnpackAttempts
    fixture.navia.stubUnpack("cancelled-1") { _ in throw CancellationError() }
    let next = Inbound.delivery("delivery-next", frame("p-next", Inbound.message("m-next")))
    let (manager, seen) = seeingManager()

    // When - the frame arrives more often than the cap, then the message behind it
    for attempt in 1...(cap + 1) {
      manager.onInboundFrame(Inbound.delivery("delivery-cancelled-\(attempt)", "cancelled-1"))
    }
    manager.onInboundFrame(next)
    try await waitForIdle(manager)

    // Then - the decode stage carried on to the message behind it, and the cancelled frame was
    // never handed to the handlers, probed or ACKed
    #expect(seen.events.map(Self.idOf) == ["m-next"])
    #expect(fixture.navia.probes == 0)
    #expect(ackedIDs == ["delivery-next"])

    // When - the same frame then fails with a GeneralException on every delivery before the cap
    failUnpack("cancelled-1", Inbound.generalError)
    for attempt in 1..<cap {
      manager.onInboundFrame(Inbound.delivery("delivery-\(attempt)", "cancelled-1"))
    }
    try await waitForIdle(manager)

    // Then - the cancellations left no count behind
    #expect(ackedIDs == ["delivery-next"])

    // When - the delivery that reaches the cap fails the same way
    manager.onInboundFrame(Inbound.delivery("delivery-\(cap)", "cancelled-1"))
    try await waitForIdle(manager)

    // Then - it is ACKed by its own id
    #expect(ackedIDs == ["delivery-next", "delivery-\(cap)"])
  }

  @Test("a DatabaseException frame is ACKed on its third delivery by that delivery's id")
  func databaseFailureOnTheThirdDelivery() async throws {
    // Given - one stored message the FFI fails on with a DatabaseError every time, as Navia
    // 1.5.0 fails a frame whose sender kid its DID document does not list, delivered under a
    // fresh delivery id each time, and a handler held on the third delivery
    let payload = #"{"protected":"eyJhbGciOiJFQ0RILTEuUFUifQ","ciphertext":"stuck-1"}"#
    failUnpack(payload, Inbound.databaseError)
    let deliveries = ["delivery-1", "delivery-2", "delivery-3"].map {
      Inbound.objectDelivery($0, payload)
    }
    let (manager, seen) = seeingManager()

    // When - the first two deliveries fail
    manager.onInboundFrame(deliveries[0])
    manager.onInboundFrame(deliveries[1])
    try await waitForIdle(manager)

    // Then - no handler saw either raw frame, and neither was ACKed
    #expect(seen.events.isEmpty)
    #expect(fixture.packer.calls.isEmpty)

    // When - the third fails the same way
    manager.onInboundFrame(deliveries[2])
    try await waitForIdle(manager)

    // Then - no handler has the raw frame, and exactly one ACK names the third delivery id
    #expect(seen.events.isEmpty)
    #expect(ackedIDs == ["delivery-3"])
    #expect(fixture.journal.admitted.isEmpty)
  }

  @Test("two DatabaseException frames failing twice each are not ACKed")
  func twoFramesTwiceEach() async throws {
    // Given - two different stored messages, interleaved, two deliveries each
    failUnpack("database-a", Inbound.databaseError)
    failUnpack("database-b", Inbound.databaseError)
    let frames = [
      Inbound.delivery("delivery-a1", "database-a"),
      Inbound.delivery("delivery-b1", "database-b"),
      Inbound.delivery("delivery-a2", "database-a"),
      Inbound.delivery("delivery-b2", "database-b"),
    ]
    let (manager, seen) = seeingManager()

    // When
    for frame in frames { manager.onInboundFrame(frame) }
    try await waitForIdle(manager)

    // Then - four failures, but two per frame, so neither frame reached the cap
    #expect(seen.events.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
  }

  @Test("a DatabaseException frame delivered again after the cap is ACKed again")
  func deliveredAgainAfterTheCap() async throws {
    // Given - the ACK for the third delivery was lost, so the mediator delivers a fourth time
    failUnpack("database-1", Inbound.databaseError)
    let deliveries = (1...4).map { attempt in Inbound.delivery("delivery-\(attempt)", "database-1")
    }
    let (manager, seen) = seeingManager()

    // When
    for delivery in deliveries { manager.onInboundFrame(delivery) }
    try await waitForIdle(manager)

    // Then - the third and the fourth delivery are ACKed, each by its own id
    #expect(seen.events.isEmpty)
    #expect(ackedIDs == ["delivery-3", "delivery-4"])
  }

  @Test("a DatabaseException frame without a delivery id is neither counted nor ACKed")
  func databaseFailureWithoutADeliveryID() async throws {
    // Given - an older mediator's wrapper around a frame that fails with a DatabaseError
    failUnpack("database-1", Inbound.databaseError)
    let withoutID = #"{"json":"database-1"}"#
    let (manager, seen) = seeingManager()

    // When - it arrives three times
    for _ in 0..<3 { manager.onInboundFrame(withoutID) }
    try await waitForIdle(manager)

    // Then - nothing to ACK, and nothing to count, so the store is left unprobed
    #expect(seen.events.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
    #expect(fixture.navia.probes == 0)

    // When - the same stored message then arrives with delivery ids
    manager.onInboundFrame(Inbound.delivery("delivery-1", "database-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-2", "database-1"))
    try await waitForIdle(manager)

    // Then - the count started at the first delivery that carried an id
    #expect(fixture.packer.calls.isEmpty)

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-3", "database-1"))
    try await waitForIdle(manager)

    // Then
    #expect(ackedIDs == ["delivery-3"])
  }

  @Test(
    "a frame that fails twice with DatabaseException and then unpacks is ACKed through the normal path"
  )
  func recoversOnTheThirdDelivery() async throws {
    // Given - a store failure that clears before the third delivery
    failUnpack("recovers-1", Inbound.databaseError)
    let (manager, seen) = seeingManager()
    let failing = [
      Inbound.delivery("delivery-1", "recovers-1"), Inbound.delivery("delivery-2", "recovers-1"),
    ]

    // When - two deliveries fail
    for delivery in failing { manager.onInboundFrame(delivery) }
    try await waitForIdle(manager)

    // Then
    #expect(fixture.packer.calls.isEmpty)

    // When - the store recovers and the third delivery unpacks
    frame("recovers-1", Inbound.message("m-recovered"))
    manager.onInboundFrame(Inbound.delivery("delivery-3", "recovers-1"))
    try await waitForIdle(manager)

    // Then - the message reached the handler once, and no raw frame did, and its delivery was
    // ACKed by the delivery id once, as any unpacked message is
    #expect(seen.events.count == 1)
    #expect(seen.events.count == 1 && Self.idOf(seen.events[0]) == "m-recovered")
    #expect(ackedIDs == ["delivery-3"])
    #expect(fixture.journal.admitted.count == 1)
  }

  @Test("an unpackable frame without a delivery id is not ACKed")
  func unpackableWithoutADeliveryID() async throws {
    // Given - a bare frame and an older mediator's wrapper, neither carrying a delivery id
    failUnpack("bare-poison", Inbound.unpackingError)
    failUnpack("wrapped-poison", Inbound.unpackingError)
    let bare = "bare-poison"
    let wrapped = #"{"json":"wrapped-poison"}"#
    let (manager, seen) = seeingManager()

    // When
    manager.onInboundFrame(bare)
    manager.onInboundFrame(wrapped)
    try await waitForIdle(manager)

    // Then - no raw frame reached a handler, and there was nothing to ACK
    #expect(seen.events.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
    #expect(fixture.navia.probes == 0)
  }

  @Test("a DatabaseException frame is neither ACKed nor counted while the store probe fails")
  func databaseFailureWhileTheStoreIsDown() async throws {
    // Given - the key store is down, so the frame fails with a DatabaseError and the probe
    // read fails the same way
    failUnpack("database-1", Inbound.databaseError)
    fixture.navia.answerProbe { throw TestFailure("Database error: locked") }
    let outage = (1...3).map { attempt in
      Inbound.delivery("delivery-outage-\(attempt)", "database-1")
    }
    let (manager, seen) = seeingManager()

    // When - three deliveries arrive during the outage
    for delivery in outage { manager.onInboundFrame(delivery) }
    try await waitForIdle(manager)

    // Then - no raw frame reached a handler, the store was probed for each, none was ACKed
    #expect(seen.events.isEmpty)
    #expect(fixture.navia.probedEntries == Array(repeating: Inbound.probeEntry, count: 3))
    #expect(fixture.packer.calls.isEmpty)

    // When - the store answers again and the frame fails on two further deliveries
    fixture.navia.answerProbe(nil)
    manager.onInboundFrame(Inbound.delivery("delivery-1", "database-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-2", "database-1"))
    try await waitForIdle(manager)

    // Then - the outage left no count behind, so two failures stay below the cap
    #expect(fixture.packer.calls.isEmpty)

    // When - the third delivery since the store came back fails the same way
    manager.onInboundFrame(Inbound.delivery("delivery-3", "database-1"))
    try await waitForIdle(manager)

    // Then - it is ACKed by its own id
    #expect(ackedIDs == ["delivery-3"])
  }

  @Test("an UnpackingException is not counted toward the DatabaseException cap")
  func frameFaultNotCounted() async throws {
    // Given - a frame that fails as a fault of the frame itself on its first two deliveries
    failUnpack("mixed-1", Inbound.unpackingError)
    let (manager, seen) = seeingManager()

    // When - two deliveries fail with UnpackingError
    manager.onInboundFrame(Inbound.delivery("delivery-1", "mixed-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-2", "mixed-1"))
    try await waitForIdle(manager)

    // And - the same frame then fails with DatabaseError on two more deliveries
    failUnpack("mixed-1", Inbound.databaseError)
    manager.onInboundFrame(Inbound.delivery("delivery-3", "mixed-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-4", "mixed-1"))
    try await waitForIdle(manager)

    // Then - each UnpackingError delivery was ACKed at once, and the DatabaseError deliveries
    // count one and two, below the cap
    #expect(seen.events.isEmpty)
    #expect(ackedIDs == ["delivery-1", "delivery-2"])
  }

  /// Delivers the stored message `payload` `AppConstants.WebSocket.maxTransientUnpackAttempts`
  /// times, under a fresh delivery id each time, with the unpack failing with `beforeCap` on
  /// every delivery before the cap and with `atCap` on the delivery that reaches it, while the
  /// store answers the probe. Checks that both failures count toward the frame's one cap: the
  /// delivery that reaches it is the only one ACKed, by its own id.
  func expectCountedTogether(
    _ payload: String, beforeCap: MediatorUnpackFailure, atCap: MediatorUnpackFailure,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let cap = AppConstants.WebSocket.maxTransientUnpackAttempts
    failUnpack(payload, beforeCap)
    let deliveries = (1...cap).map { attempt in Inbound.delivery("delivery-\(attempt)", payload) }
    let (manager, seen) = seeingManager()

    // When - every delivery before the cap fails with the first failure
    for delivery in deliveries.dropLast() { manager.onInboundFrame(delivery) }
    try await waitForIdle(manager, sourceLocation: sourceLocation)

    // Then - no handler saw a raw frame, and none was ACKed
    #expect(seen.events.isEmpty, sourceLocation: sourceLocation)
    #expect(fixture.packer.calls.isEmpty, sourceLocation: sourceLocation)

    // When - the delivery that reaches the cap fails with the other failure
    failUnpack(payload, atCap)
    manager.onInboundFrame(deliveries[deliveries.count - 1])
    try await waitForIdle(manager, sourceLocation: sourceLocation)

    // Then - the earlier failures counted toward its cap, so that delivery alone is ACKed, by
    // its own id, after the store answered a probe for every delivery
    #expect(seen.events.isEmpty, sourceLocation: sourceLocation)
    #expect(ackedIDs == ["delivery-\(cap)"], sourceLocation: sourceLocation)
    #expect(
      fixture.navia.probedEntries == Array(repeating: Inbound.probeEntry, count: cap),
      sourceLocation: sourceLocation)
  }

  @Test("DatabaseException failures and a GeneralException at the cap share one count")
  func databaseThenGeneral() async throws {
    // Given - a stored message whose unpack fails with a DatabaseError on every delivery
    // before the cap and with a GeneralError on the delivery that reaches it

    // When / Then
    try await expectCountedTogether(
      "mixed-db-1", beforeCap: Inbound.databaseError, atCap: Inbound.generalError)
  }

  @Test("GeneralException failures and a DatabaseException at the cap share one count")
  func generalThenDatabase() async throws {
    // Given - a stored message whose unpack fails with a GeneralError on every delivery
    // before the cap and with a DatabaseError on the delivery that reaches it

    // When / Then
    try await expectCountedTogether(
      "mixed-general-1", beforeCap: Inbound.generalError, atCap: Inbound.databaseError)
  }

  // MARK: - Body decoding

  @Test("a plain chat body reaches handlers as the text itself")
  func plainChatBody() async throws {
    // Given - the FFI hands a String body over verbatim
    let chat = frame("f-1", Inbound.message("m-1", type: Inbound.typeChat, body: "Hello"))
    let manager = fixture.manager()
    let bodies = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      bodies.record(try JSONObject(parsing: json).optString("body"))
    }

    // When
    manager.onInboundFrame(chat)
    try await waitForIdle(manager)

    // Then
    #expect(bodies.events == ["Hello"])
  }

  @Test("a chat body that looks like JSON reaches handlers as the text that arrived")
  func jsonLookingChatBody() async throws {
    // Given - chat text org.json would rewrite if it parsed it: [ok] as ["ok"], {a:1} as {"a":1}
    let first = frame("f-1", Inbound.message("m-1", type: Inbound.typeChat, body: "[ok]"))
    let second = frame("f-2", Inbound.message("m-2", type: Inbound.typeChat, body: "{a:1}"))
    let manager = fixture.manager()
    let bodies = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      bodies.record(try JSONObject(parsing: json).optString("body"))
    }

    // When
    manager.onInboundFrame(first)
    manager.onInboundFrame(second)
    try await waitForIdle(manager)

    // Then - exactly how IncomingChatMessageHandler reads them
    #expect(bodies.events == ["[ok]", "{a:1}"])
  }
}
