import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The tests of `WebSocketManagerInboundPipelineTests` on aCK handling; aCK sender gate; queued
/// frames org.json cannot read; unproven senders and the dedupe row; message id limits.
extension WebSocketManagerInboundPipelineTests {
  // MARK: - ACK handling

  @Test("an ACK frame resolves its waiter while a handler is still running")
  func ackResolvesBesideAHandler() async throws {
    // Given - a handler parked on the first message
    let ackTracker = AckTracker()
    let gate = TestGate()
    let first = frame("f-1", Inbound.message("m-first"))
    let ack = frame(
      "f-ack",
      Inbound.message(
        "ack-1", type: Inbound.typeAck, body: #"{"ids":["m-1"]}"#, from: ManagerFixture.mediatorDID)
    )
    let manager = fixture.manager(ackTracker: ackTracker)
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      guard Self.idOf(json) == "m-first" else { return }
      events.record("held")
      try await gate.wait()
      events.record("released")
    }
    manager.onInboundFrame(first)
    try await waitForEvents(events, 1)

    // When - the mediator's ACK for one of our sends arrives behind it
    let waiter = ackTracker.register("m-1")
    manager.onInboundFrame(ack)

    // Then - the decode stage resolved it; the stages cannot deadlock on each other
    #expect(
      await waitUntil { waiter.isCompleted }, "ACK waiter should resolve while the handler is held")
    #expect(events.events == ["held"])

    gate.open()
    try await waitForIdle(manager)
  }

  @Test("the mediator ACK leaves only after every handler returned")
  func ackAfterTheHandlers() async throws {
    // Given - a delivery with a mediator delivery id and a held handler
    fixture.navia.stubUnpack("payload-1", to: Inbound.message("m-1"))
    let deliveryFrame = #"{"delivery_id":"delivery-1","json":"payload-1"}"#
    let gate = TestGate()
    let manager = fixture.manager()
    let entered = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { _ in
      entered.record("entered")
      try await gate.wait()
    }

    // When
    manager.onInboundFrame(deliveryFrame)
    try await waitForEvents(entered, 1)

    // Then - nothing is ACKed while the handler runs
    #expect(fixture.packer.calls.isEmpty)

    // When - the handler returns
    gate.open()
    try await waitForIdle(manager)

    // Then - exactly one ACK, naming the delivery id
    #expect(ackPacks == 1)
    let ack = try JSONObject(parsing: try #require(fixture.packer.calls.first).plaintext)
    #expect(ack.optJSONObject("body")?.optJSONArray("ids")?.count == 1)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a duplicate is re-ACKed without reaching the handlers")
  func duplicateReAcked() async throws {
    // Given - the journal already holds this message as DONE
    fixture.journal.seed(
      InboxRow(
        frameDigest: "digest-earlier", senderDid: Inbound.peerDID, messageId: "m-1", payload: nil,
        state: .done, attempts: 1, receivedAt: 0))
    let duplicate = frame("f-1", Inbound.message("m-1"))
    let (manager, events) = recordingManager()

    // When
    manager.onInboundFrame(duplicate)
    try await waitForIdle(manager)

    // Then
    #expect(events.events.isEmpty)
    #expect(ackPacks == 1)
  }

  // MARK: - ACK sender gate

  @Test("an ACK whose sender Navia cannot prove never unpacks, and leaves its waiter pending")
  func unprovenAck() async throws {
    // Given - a pending send, and an anoncrypt ACK frame naming its id
    let ackTracker = AckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")
    let pendingBefore = ackTracker.pendingCount
    let seen = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in seen.record(json) }
    failUnpack("f-ack", Inbound.senderNotProven)

    // When
    manager.onInboundFrame("f-ack")
    try await waitForIdle(manager)

    // Then - the waiter is untouched, no handler saw it and nothing is ACKed back
    #expect(!waiter.isCompleted)
    #expect(ackTracker.pendingCount == pendingBefore)
    #expect(seen.events.isEmpty)
    #expect(fixture.packer.calls.isEmpty)

    // And - the log names the failure and no DID
    #expect(fixture.sink.messages.contains("UNPACKING FAILED: SenderNotProven"))
    #expect(!fixture.sink.messages.contains { $0.contains("did:") })
  }

  @Test(
    "a raw ACK-shaped frame that fails to unpack leaves its waiter pending and reaches no handler")
  func rawAckShapedFrame() async throws {
    // Given - an object that names the ACK type and a pending id but fails to unpack
    let ackTracker = AckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")
    let pendingBefore = ackTracker.pendingCount
    let raw =
      #"{"id":"ack-raw","type":"\#(Inbound.typeAck)","from":"\#(Inbound.peerDID)","body":{"ids":["m-1"]}}"#
    let seen = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in seen.record(json) }

    // When
    manager.onInboundFrame(raw)
    try await waitForIdle(manager)

    // Then - nothing it says reached a handler or a waiter, and it was neither recorded nor
    // ACKed
    #expect(seen.events.isEmpty)
    #expect(!waiter.isCompleted)
    #expect(ackTracker.pendingCount == pendingBefore)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
    #expect(!flowLines.contains { $0.contains(Inbound.peerDID) })
  }

  @Test("an authenticated direct ACK from the configured mediator DID resolves its waiter")
  func mediatorAckResolves() async throws {
    // Given - a pending send, and the mediator's own ACK for it: a direct frame without a
    // delivery_id, authcrypted from the configured mediator DID
    let ackTracker = AckTracker()
    let (manager, events) = recordingManager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")

    // When
    manager.onInboundFrame(
      frame(
        "f-ack",
        Inbound.message(
          "ack-1", type: Inbound.typeAck, body: #"{"ids":["m-1"]}"#,
          from: ManagerFixture.mediatorDID)))
    try await waitForIdle(manager)

    // Then - the waiter resolved and nothing was warned about
    #expect(waiter.isCompleted)
    #expect(ackTracker.pendingCount == 0)
    #expect(flowWarnings.isEmpty)

    // And - an ACK is transport only: no journal row and no handler, even with one
    // registered
    #expect(fixture.journal.admitted.isEmpty)
    #expect(events.events.isEmpty)
  }

  @Test("an authenticated direct ACK from a peer DID leaves its waiter pending")
  func peerAckLeftPending() async throws {
    // Given - a pending send, and a direct ACK-typed frame naming it that a peer authcrypted
    // from its own DID: Navia proves the sender, and the sender is not the mediator
    let ackTracker = AckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")
    let pendingBefore = ackTracker.pendingCount

    // When
    manager.onInboundFrame(
      frame(
        "f-ack",
        Inbound.message(
          "ack-1", type: Inbound.typeAck, body: #"{"ids":["m-1"]}"#, from: Inbound.peerDID)))
    try await waitForIdle(manager)

    // Then - the waiter is untouched, and a direct ACK-typed frame is never ACKed back
    #expect(!waiter.isCompleted)
    #expect(ackTracker.pendingCount == pendingBefore)
    #expect(fixture.packer.calls.isEmpty)

    // And - exactly the fixed-text warning with the id count, and no DID in the log
    #expect(flowWarnings == ["\(Inbound.ackNotMediator) (1 id(s))"])
    #expect(!flowWarnings.contains { $0.contains("did:") })
  }

  @Test(
    "an ACK-typed queued delivery whose sender is not proven is ACKed by its delivery id and its waiter stays pending"
  )
  func queuedAckFailingTheGate() async throws {
    // Given - someone who can route to one of our DIDs queues an anoncrypt ACK-typed frame
    let ackTracker = AckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")
    failUnpack("p-ack", Inbound.senderNotProven)

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", "p-ack"))
    try await waitForIdle(manager)

    // Then - the delivery slot is released by its delivery id, never the inner id, and the
    // waiter is untouched
    #expect(ackedIDs == ["delivery-1"])
    #expect(!waiter.isCompleted)
    #expect(ackTracker.pendingCount == 1)
    #expect(fixture.journal.admitted.isEmpty)

    // When - the mediator delivers it again
    manager.onInboundFrame(Inbound.delivery("delivery-2", "p-ack"))
    try await waitForIdle(manager)

    // Then - the copy is ACKed by its own delivery id as well, and the waiter is still pending
    #expect(ackedIDs == ["delivery-1", "delivery-2"])
    #expect(!waiter.isCompleted)
    #expect(!fixture.sink.messages.contains { $0.contains("did:") })
  }

  @Test(
    "an authenticated ACK-typed queued delivery leaves its waiter pending and is ACKed by its delivery id"
  )
  func provenQueuedAck() async throws {
    // Given - a pending send, and an ACK-typed frame naming it that someone who can route to
    // one of our DIDs authcrypted from a DID of their own and queued: Navia proves its sender,
    // and it still arrives as a queued delivery, which the mediator's own ACK never does
    let ackTracker = AckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")
    let pendingBefore = ackTracker.pendingCount
    let payload = frame(
      "p-ack",
      Inbound.message(
        "ack-1", type: Inbound.typeAck, body: #"{"ids":["m-1"]}"#, from: Inbound.throwawayDID))

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", payload))
    try await waitForIdle(manager)

    // Then - the waiter is untouched, and the delivery slot is released by its delivery id
    #expect(!waiter.isCompleted)
    #expect(ackTracker.pendingCount == pendingBefore)
    #expect(ackedIDs == ["delivery-1"])

    // And - one fixed-text warning with the id count and no DID
    #expect(flowWarnings == ["\(Inbound.ackQueued) (1 id(s))"])
    #expect(!flowWarnings.contains { $0.contains("did:") })
    #expect(!fixture.sink.messages.contains { $0.contains(Inbound.throwawayDID) })
  }

  @Test(
    "every copy of an authenticated ACK-typed queued delivery is ACKed by its delivery id with no row and no handler"
  )
  func everyQueuedAckCopy() async throws {
    // Given - an ACK-typed frame a sender Navia proved queued to us, and a handler that
    // records everything it sees
    let (manager, events) = recordingManager()
    let payload = frame(
      "p-ack",
      Inbound.message(
        "ack-1", type: Inbound.typeAck, body: #"{"ids":["m-1"]}"#))

    // When - it is delivered, and delivered again
    manager.onInboundFrame(Inbound.delivery("delivery-1", payload))
    manager.onInboundFrame(Inbound.delivery("delivery-2", payload))
    try await waitForIdle(manager)

    // Then - an ACK-typed frame is transport only: no handler saw it, no row was written, and
    // each copy was ACKed by its own delivery id
    #expect(events.events.isEmpty)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(ackedIDs == ["delivery-1", "delivery-2"])
  }

  @Test("an ACK-typed frame without a delivery id that fails to unpack is not ACKed")
  func ackTypedFrameWithoutADeliveryID() async throws {
    // Given - an unproven ACK-typed frame, bare and inside an older mediator's wrapper
    let manager = fixture.manager()
    failUnpack("p-bare", Inbound.senderNotProven)
    failUnpack("p-wrapped", Inbound.senderNotProven)

    // When
    manager.onInboundFrame("p-bare")
    manager.onInboundFrame(#"{"json":"p-wrapped"}"#)
    try await waitForIdle(manager)

    // Then - there is no delivery id, and the inner id is never used for an ACK-typed frame
    #expect(fixture.packer.calls.isEmpty)
  }

  // MARK: - Queued frames org.json cannot read

  @Test("an unreadable queued frame of a normal type is ACKed by its recovered delivery id")
  func unreadableQueuedFrame() async throws {
    // Given
    let raw = Inbound.unreadableDelivery("delivery-unreadable")
    let (manager, events) = recordingManager()
    frame(raw, Inbound.message("m-1"))

    // When
    manager.onInboundFrame(raw)
    try await waitForIdle(manager)

    // Then - the handlers saw the message, and the ACK names the mediator's delivery id, not
    // the inner message id the mediator has no mapping for
    #expect(events.events == ["m-1"])
    #expect(ackedIDs == ["delivery-unreadable"])
  }

  @Test(
    "an unreadable queued ACK-typed frame leaves its waiter pending and is ACKed by its delivery id"
  )
  func unreadableQueuedAck() async throws {
    // Given - a pending send, and an ACK-typed frame naming it, queued so org.json cannot read it
    let ackTracker = AckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")
    let raw = Inbound.unreadableDelivery("delivery-unreadable-ack")
    frame(
      raw,
      Inbound.message(
        "ack-1", type: Inbound.typeAck, body: #"{"ids":["m-1"]}"#, from: Inbound.throwawayDID))

    // When
    manager.onInboundFrame(raw)
    try await waitForIdle(manager)

    // Then - it counts as a queued delivery: the waiter is untouched and the slot is released
    // by the delivery id
    #expect(!waiter.isCompleted)
    #expect(ackTracker.pendingCount == 1)
    #expect(ackedIDs == ["delivery-unreadable-ack"])
    #expect(flowWarnings == ["\(Inbound.ackQueued) (1 id(s))"])
  }

  @Test(
    "an unreadable queued frame that can never be unpacked is ACKed by its recovered delivery id")
  func unreadableQueuedPoison() async throws {
    // Given - the usual queued shape, the stored attachment under `json`, carrying a member
    // org.json refuses; the whole frame is no JWE, so Navia rejects it as malformed
    let raw = #"{"delivery_id":"d-poison","json":{"protected":"eyJ","ciphertext":"c","x":1e999}}"#
    failUnpack(raw, Inbound.unpackingError)
    let manager = fixture.manager()

    // When
    manager.onInboundFrame(raw)
    try await waitForIdle(manager)

    // Then - the slot is released by the mediator's delivery id, so ten such frames cannot
    // stall delivery to the device
    #expect(ackedIDs == ["d-poison"])
  }

  @Test("an authenticated direct mediator ACK is never ACKed")
  func mediatorAckNeverAcked() async throws {
    // Given - the mediator's own ACK for a pending send: a bare frame from its DID
    let ackTracker = AckTracker()
    let (manager, events) = recordingManager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")
    let ack = Inbound.message(
      "ack-1", type: Inbound.typeAck, body: #"{"ids":["m-1"]}"#, from: ManagerFixture.mediatorDID)

    // When
    manager.onInboundFrame(frame("f-ack", ack))
    try await waitForIdle(manager)

    // Then - the waiter resolved and nothing went back, so the ACK exchange cannot loop
    #expect(waiter.isCompleted)
    #expect(fixture.packer.calls.isEmpty)

    // And - it leaves no journal row and reaches no handler
    #expect(fixture.journal.admitted.isEmpty)
    #expect(events.events.isEmpty)
  }

  // MARK: - Unproven senders and the dedupe row

  @Test(
    "a message whose sender is not proven is not recorded, so the genuine message with its id still reaches the handlers"
  )
  func unprovenMessageLeavesNoRow() async throws {
    // Given - a dedupe table that records each id once, and a spoofed frame that copies the
    // id of a genuine message queued behind it
    failUnpack("p-spoof", Inbound.senderNotProven)
    let genuine = frame(
      "p-genuine", Inbound.message("m-1", type: Inbound.typeChat, body: "genuine"))
    let manager = fixture.manager()
    let seen = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let document = try JSONObject(parsing: json)
      seen.record(document.optString("body"))
    }

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", "p-spoof"))
    manager.onInboundFrame(Inbound.delivery("delivery-2", genuine))
    try await waitForIdle(manager)

    // Then - the spoof reached no handler and left no row; the genuine message was recorded and
    // reached them; both deliveries were ACKed
    #expect(seen.events == ["genuine"])
    #expect(fixture.journal.admitted == ["m-1"])
    #expect(ackedIDs == ["delivery-1", "delivery-2"])

    // When - the genuine message is delivered again
    manager.onInboundFrame(Inbound.delivery("delivery-3", genuine))
    try await waitForIdle(manager)

    // Then - the row it left makes the copy a duplicate, re-ACKed without the handlers
    #expect(seen.events.count == 1)
    #expect(ackedIDs == ["delivery-1", "delivery-2", "delivery-3"])
  }

  @Test(
    "a redelivered message whose sender is not proven reaches no handler and is ACKed each time")
  func unprovenRedelivery() async throws {
    // Given
    failUnpack("p-1", Inbound.senderNotProven)
    let (manager, events) = recordingManager()

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", "p-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-2", "p-1"))
    try await waitForIdle(manager)

    // Then - nothing was recorded, no handler decided, and both deliveries were ACKed
    #expect(events.events.isEmpty)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(ackedIDs == ["delivery-1", "delivery-2"])
  }

  // MARK: - Message id limits

  @Test(
    "a message whose id breaks the section 2 limits is ACKed and dropped before any database write")
  func idOutsideTheLimits() async throws {
    // Given - six ids the gateway's validate_message_id refuses, each on its own delivery
    let badIDs = [
      "", String(repeating: "a", count: 129), "has space", "ümlaut", "nul\u{0}", "del\u{7F}",
    ]
    let (manager, events) = recordingManager()

    // When
    for (index, id) in badIDs.enumerated() {
      manager.onInboundFrame(
        Inbound.delivery("delivery-\(index)", frame("p-\(index)", Inbound.message(id))))
    }
    try await waitForIdle(manager)

    // Then - no handler saw any of them, none was marked processed, and every delivery is
    // ACKed by its delivery id, in the order the frames arrived
    #expect(events.events.isEmpty)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(ackPacks == badIDs.count)
    #expect(ackedIDs == badIDs.indices.map { "delivery-\($0)" })
  }

  @Test("an id of 128 printable ASCII characters reaches the handlers")
  func longestID() async throws {
    // Given - the longest id section 2 allows
    let longest = String(repeating: "~", count: 128)
    let (manager, events) = recordingManager()

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("p-1", Inbound.message(longest))))
    try await waitForIdle(manager)

    // Then
    #expect(events.events == [longest])
    #expect(fixture.journal.admitted.count == 1)
    #expect(ackPacks == 1)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("the ACK for a dropped id waits for the handlers of the message ahead of it")
  func droppedIDWaitsItsTurn() async throws {
    // Given - m-1 is held in its handler, and a message with a bad id arrives behind it
    let gate = TestGate()
    let manager = fixture.manager()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let id = Self.idOf(json)
      events.record(id)
      if id == "m-1" { try await gate.wait() }
    }
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("p-1", Inbound.message("m-1"))))
    manager.onInboundFrame(
      Inbound.delivery("delivery-2", frame("p-2", Inbound.message("has space"))))
    try await waitForEvents(events, 1)
    try await waitForBacklog(manager, 2)

    // Then - nothing is ACKed while m-1's handler runs, the dropped one included
    #expect(fixture.packer.calls.isEmpty)
    #expect(events.events == ["m-1"])

    // When - m-1's handler returns
    gate.open()
    try await waitForIdle(manager)

    // Then - both deliveries are ACKed in order, and only m-1 reached the handlers or the table
    #expect(ackPacks == 2)
    #expect(ackedIDs == ["delivery-1", "delivery-2"])
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.admitted.count == 1)
  }

  @Test("a group control frame with an id outside section 2 is ACKed and dropped")
  func groupFrameOutsideTheLimits() async throws {
    // Given - the gate covers every inbound type, not only the chat and whistle messages
    let (manager, events) = recordingManager()
    let members = Inbound.message(
      "group members", type: Inbound.typeGroupMembers, body: #"{"group_id":"group-1","members":[]}"#
    )

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("p-1", members)))
    try await waitForIdle(manager)

    // Then
    #expect(events.events.isEmpty)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(ackPacks == 1)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a dropped message without a delivery id is ACKed by its inner id")
  func droppedWithoutADeliveryID() async throws {
    // Given - an older mediator that wraps nothing, so the inner id is the only ACK target
    let (manager, events) = recordingManager()

    // When
    manager.onInboundFrame(frame("p-1", Inbound.message("has space")))
    try await waitForIdle(manager)

    // Then
    #expect(events.events.isEmpty)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(ackPacks == 1)
    #expect(ackedIDs == ["has space"])
  }

  @Test(
    "an ACK frame with an id outside section 2 still resolves its waiter and is dropped without an ACK"
  )
  func ackWithAnIDOutsideTheLimits() async throws {
    // Given - a pending send, and the mediator's ACK for it carrying an id the rule refuses
    let ackTracker = AckTracker()
    let (manager, events) = recordingManager(ackTracker: ackTracker)
    let waiter = ackTracker.register("m-1")

    // When
    manager.onInboundFrame(
      frame(
        "f-ack",
        Inbound.message(
          "ack id", type: Inbound.typeAck, body: #"{"ids":["m-1"]}"#,
          from: ManagerFixture.mediatorDID)))
    try await waitForIdle(manager)

    // Then - the decode stage resolved the waiter; dispatch dropped the frame and ACKs no ACK
    #expect(waiter.isCompleted)
    #expect(events.events.isEmpty)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
  }

  @Test(
    "a redelivered copy of a message still held behind a slow handler is ACKed only after the original's handlers returned"
  )
  func redeliveryBehindASlowHandler() async throws {
    // Given - the original m-1 is held in its handler; the journal admits m-1 as PENDING with the
    // first delivery, and the copy finds that row
    fixture.navia.stubUnpack("payload-1", to: Inbound.message("m-1"))
    let gate = TestGate()
    let manager = fixture.manager()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      events.record(Self.idOf(json))
      try await gate.wait()
    }
    manager.onInboundFrame(Inbound.delivery("delivery-1", "payload-1"))
    try await waitForEvents(events, 1)

    // When - the mediator redelivers m-1 while the original's handler is still running
    manager.onInboundFrame(Inbound.delivery("delivery-2", "payload-1"))
    try await waitForBacklog(manager, 2)

    // Then - the copy waits behind the original, not yet admitted and unACKed
    #expect(fixture.packer.calls.isEmpty)
    #expect(fixture.journal.admitted.count == 1)
    #expect(events.events == ["m-1"])

    // When - the original's handler returns
    gate.open()
    try await waitForIdle(manager)

    // Then - the handlers saw m-1 once, and both deliveries are ACKed
    #expect(events.events == ["m-1"])
    #expect(ackPacks == 2)
    #expect(ackedIDs.sorted() == ["delivery-1", "delivery-2"])
  }

  @Test(
    "a failed dedupe insert leaves the delivery unACKed for redelivery and the pipeline running")
  func failedDedupeInsert() async throws {
    // Given - the first admit fails, later ones succeed
    let inserts = OSAllocatedUnfairLock(initialState: 0)
    fixture.journal.answerAdmits { _ in
      let count = inserts.withLock { count in
        count += 1
        return count
      }
      if count == 1 { throw TestFailure("database unavailable") }
    }
    fixture.navia.stubUnpack("payload-1", to: Inbound.message("m-1"))
    fixture.navia.stubUnpack("payload-2", to: Inbound.message("m-2"))
    let (manager, events) = recordingManager()

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", "payload-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-2", "payload-2"))
    try await waitForIdle(manager)

    // Then - m-1 stays with the mediator for redelivery; m-2 is handled and ACKed
    #expect(events.events == ["m-2"])
    #expect(ackPacks == 1)
    #expect(ackedIDs == ["delivery-2"])
  }
}
