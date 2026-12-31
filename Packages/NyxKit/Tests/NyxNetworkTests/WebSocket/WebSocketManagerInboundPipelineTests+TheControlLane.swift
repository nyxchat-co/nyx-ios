import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The tests of `WebSocketManagerInboundPipelineTests` on the control lane.
extension WebSocketManagerInboundPipelineTests {
  // MARK: - The control lane

  @Test(
    "a direct mediator ACK resolves its waiter while the decode stage is still unpacking a queued delivery ahead of it"
  )
  func directAckBesideAHeldUnpack() async throws {
    // Given - a queued delivery whose unpack takes a while, as Navia's does under load
    let ackTracker = AckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    manager.addMessageHandler(id: Inbound.handlerID) { _ in }
    let unpackGate = holdUnpack("p-held", Inbound.message("m-held"))
    manager.onInboundFrame(Inbound.delivery("delivery-1", "p-held"))
    try await waitForUnpack("p-held")
    let waiter = ackTracker.register("auth-1")

    // When - the mediator's ACK arrives behind it
    manager.onInboundFrame(
      directFrame(
        "ack-1",
        Inbound.mediatorMessage("ack-1", type: Inbound.typeAck, body: #"{"ids":["auth-1"]}"#)))

    // Then - it resolved its waiter without waiting for that unpack
    #expect(
      await waitUntil { waiter.isCompleted }, "the ACK waited behind the queued delivery's unpack")
    #expect(fixture.packer.calls.isEmpty)

    unpackGate.open()
    try await waitForIdle(manager)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test(
    "a direct mediator NACK resolves its control waiter with its code while deliveries are queued, and is never ACKed, recorded or handed out"
  )
  func directNackAheadOfTheBacklog() async throws {
    // Given - a backlog of deliveries behind one whose unpack is held, and a pending control
    // request
    let (manager, events) = recordingManager()
    let unpackGate = holdUnpack("p-held", Inbound.message("m-held"))
    manager.onInboundFrame(Inbound.delivery("delivery-1", "p-held"))
    for index in 2...5 {
      manager.onInboundFrame(
        Inbound.delivery("delivery-\(index)", frame("p-\(index)", Inbound.message("m-\(index)"))))
    }
    try await waitForUnpack("p-held")
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))

    // When - the mediator NACKs the request
    let nack = Inbound.mediatorMessage(
      "nack-1", type: Inbound.typeNack,
      body: #"{"ids":["req-1"],"code":"rate_limited","retry_after_s":600}"#)
    manager.onInboundFrame(directFrame("nack-1", nack))

    // Then - the waiter has the code and the wait, ahead of the backlog
    try #require(await waitUntil { waiter.isCompleted })
    #expect(waiter.completedValue == .nacked(code: .rateLimited, retryAfterSeconds: 600))

    // And - the NACK is transport only: no handler, no row, and no ACK of its own
    unpackGate.open()
    try await waitForIdle(manager)
    #expect(events.events == ["m-held", "m-2", "m-3", "m-4", "m-5"])
    #expect(fixture.journal.admitted == ["m-held", "m-2", "m-3", "m-4", "m-5"])
    #expect(ackedIDs == (1...5).map { "delivery-\($0)" })
  }

  @Test(
    "the mediator's ring dismiss reaches the call layer with its connection, and only as the mediator's direct frame"
  )
  func ringDismissed() async throws {
    let manager = fixture.manager()
    let seen = OSAllocatedUnfairLock(initialState: [String]())
    manager.setRingDismissedHandler { connection, requestID in
      seen.withLock { $0.append("\(connection) \(requestID)") }
    }
    let type = CallRelay.typeRingDismissed

    manager.onInboundFrame(
      directFrame(
        "peer",
        Inbound.message(
          "dismiss-1", type: type, body: #"{"request_id":"from-a-peer"}"#,
          from: Inbound.throwawayDID)))
    manager.onInboundFrame(
      Inbound.delivery(
        "delivery-1",
        frame(
          "p-queued",
          Inbound.mediatorMessage("dismiss-2", type: type, body: #"{"request_id":"queued"}"#))))
    manager.onInboundFrame(
      directFrame(
        "direct",
        Inbound.mediatorMessage("dismiss-3", type: type, body: #"{"request_id":"relay-1"}"#)))
    try await waitForIdle(manager)

    #expect(seen.withLock { $0 } == ["0 relay-1"])
  }

  @Test(
    "a direct mediator content reply resolves its control waiter with its type and body, and is never ACKed, recorded or handed out"
  )
  func directReplyBesideAHeldUnpack() async throws {
    // Given - a delivery whose unpack is held, and a pending control request
    let (manager, events) = recordingManager()
    let unpackGate = holdUnpack("p-held", Inbound.message("m-held"))
    manager.onInboundFrame(Inbound.delivery("delivery-1", "p-held"))
    try await waitForUnpack("p-held")
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))

    // When - the mediator answers with a content reply naming it
    let body = #"{"request_id":"req-1","token":"\#(Inbound.grantToken)"}"#
    manager.onInboundFrame(
      directFrame(
        "grant-1", Inbound.mediatorMessage("grant-1", type: Inbound.typeGrant, body: body))
    )

    // Then
    try #require(await waitUntil { waiter.isCompleted })
    #expect(waiter.completedValue == .replied(type: Inbound.typeGrant, body: body))
    unpackGate.open()
    try await waitForIdle(manager)
    #expect(events.events == ["m-held"])
    #expect(fixture.journal.admitted.count == 1)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test(
    "a NACK whose sender Navia cannot prove never unpacks, and one from another DID than the mediator's leaves the waiter pending, with a fixed warning"
  )
  func nackFailingTheGate() async throws {
    // Given
    let manager = fixture.manager()
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))
    let body = #"{"ids":["req-1"],"code":"gone"}"#

    // When - an unproven NACK and a proven one from a peer's DID
    failUnpack(directFrameText("nack-unproven"), Inbound.senderNotProven)
    manager.onInboundFrame(directFrameText("nack-unproven"))
    manager.onInboundFrame(
      directFrame(
        "nack-peer",
        Inbound.message(
          "nack-2", type: Inbound.typeNack, body: body, from: Inbound.throwawayDID)))
    try await waitForIdle(manager)

    // Then - the waiter is untouched, neither is ACKed, and the warnings carry the id count only
    #expect(!waiter.isCompleted)
    #expect(fixture.packer.calls.isEmpty)
    #expect(flowWarnings == ["NACK ignored: sender is not the mediator (1 id(s))"])
    #expect(
      !fixture.sink.messages.contains { $0.contains(Inbound.throwawayDID) || $0.contains("req-1") })
  }

  @Test("a reply whose sender is not proven or is not the mediator leaves the waiter pending")
  func replyFailingTheGate() async throws {
    // Given
    let manager = fixture.manager()
    manager.addMessageHandler(id: Inbound.handlerID) { _ in }
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))
    let body = #"{"request_id":"req-1"}"#

    // When
    failUnpack(directFrameText("grant-unproven"), Inbound.senderNotProven)
    manager.onInboundFrame(directFrameText("grant-unproven"))
    manager.onInboundFrame(
      directFrame(
        "grant-peer",
        Inbound.message(
          "grant-2", type: Inbound.typeGrant, body: body, from: Inbound.throwawayDID)))
    try await waitForIdle(manager)

    // Then
    #expect(!waiter.isCompleted)
    #expect(fixture.correlator.pendingCount == 1)
  }

  @Test(
    "an ACK naming a control waiter leaves it pending when it is queued, unproven or from another DID"
  )
  func ackFailingTheGateLeavesTheControlWaiter() async throws {
    // Given
    let manager = fixture.manager()
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))
    let body = #"{"ids":["req-1"]}"#

    // When
    manager.onInboundFrame(
      Inbound.delivery(
        "delivery-1",
        frame("p-queued", Inbound.mediatorMessage("ack-1", type: Inbound.typeAck, body: body))))
    failUnpack(directFrameText("ack-unproven"), Inbound.senderNotProven)
    manager.onInboundFrame(directFrameText("ack-unproven"))
    manager.onInboundFrame(
      directFrame(
        "ack-peer",
        Inbound.message(
          "ack-3", type: Inbound.typeAck, body: body, from: Inbound.throwawayDID)))
    try await waitForIdle(manager)

    // Then - only the queued one is ACKed, by its delivery id
    #expect(!waiter.isCompleted)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test(
    "a NACK-typed queued delivery is ACKed by its delivery id only, with no waiter completed, no row and no handler"
  )
  func queuedNack() async throws {
    // Given - a NACK-typed frame a peer queued to us, proven and claiming to come from the
    // mediator
    let (manager, events) = recordingManager()
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))
    let payload = frame(
      "p-nack",
      Inbound.message(
        "nack-1", type: Inbound.typeNack, body: #"{"ids":["req-1"],"code":"invalid"}"#,
        from: Inbound.throwawayDID))

    // When - it is delivered, and delivered again
    manager.onInboundFrame(Inbound.delivery("delivery-1", payload))
    manager.onInboundFrame(Inbound.delivery("delivery-2", payload))
    try await waitForIdle(manager)

    // Then
    #expect(!waiter.isCompleted)
    #expect(events.events.isEmpty)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(ackedIDs == ["delivery-1", "delivery-2"])
    #expect(
      flowWarnings.filter { $0 == "NACK ignored: arrived as a queued delivery (1 id(s))" }.count
        == 2)
  }

  @Test(
    "a reply-typed queued delivery from the mediator's DID resolves no waiter and is ACKed by its delivery id"
  )
  func queuedReply() async throws {
    // Given - a pending control request, and a content reply naming it that arrives as a queued
    // delivery, proven and from the mediator's DID
    let (manager, events) = recordingManager()
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))

    // When
    manager.onInboundFrame(
      Inbound.delivery(
        "delivery-1",
        frame(
          "p-grant",
          Inbound.mediatorMessage(
            "grant-1", type: Inbound.typeGrant, body: #"{"request_id":"req-1"}"#))))
    try await waitForIdle(manager)

    // Then - the waiter is untouched, and the frame went the way of any delivery of a type no
    // handler takes: handed out, recorded, and ACKed by its delivery id
    #expect(!waiter.isCompleted)
    #expect(fixture.correlator.pendingCount == 1)
    #expect(events.events == ["grant-1"])
    #expect(fixture.journal.admitted.count == 1)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test(
    "a direct mediator frame of an unknown type that names no request is dropped, never ACKed, recorded or handed out"
  )
  func unknownMediatorFrame() async throws {
    // Given
    let (manager, events) = recordingManager()
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))
    let newType = "https://didcomm.org/navia/1.0/something-new"

    // When - one on the control lane, one on the main lane as a bare string
    manager.onInboundFrame(
      directFrame("odd-1", Inbound.mediatorMessage("odd-1", type: newType, body: #"{"x":1}"#)))
    manager.onInboundFrame(
      frame("odd-2-bare", Inbound.mediatorMessage("odd-2", type: newType, body: "{}")))
    try await waitForIdle(manager)

    // Then
    #expect(events.events.isEmpty)
    #expect(fixture.journal.admitted.isEmpty)
    #expect(fixture.packer.calls.isEmpty)
    #expect(!waiter.isCompleted)
  }

  @Test(
    "a direct frame from a peer still reaches the handlers through the control stage, and the session close waits for it"
  )
  func peerDirectFrame() async throws {
    // Given - a peer's frame that arrives as a bare JWE object, whose handler is running
    let manager = fixture.manager()
    let handlerGate = TestGate()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      events.record(Self.idOf(json))
      try await handlerGate.wait()
    }
    manager.onInboundFrame(directFrame("peer-1", Inbound.message("m-peer")))
    try await waitForEvents(events, 1)
    #expect(events.events == ["m-peer"])

    // When - the socket goes down and the session close waits for the handlers
    manager.disconnect()
    let returned = Timeline()
    let idle = idleWait(manager, recordingIn: returned)

    // Then - the wait holds until that handler returns
    #expect(await !waitUntil(timeout: .milliseconds(100)) { !returned.events.isEmpty })
    handlerGate.open()
    try await idle.value
    #expect(returned.events == ["returned"])
  }

  @Test("a control frame of a connection retired by disconnect is dropped before any unpack")
  func controlFrameOfARetiredConnection() async throws {
    // Given
    let manager = fixture.manager()
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))
    manager.disconnect()

    // When - an answer of that connection reaches the pipeline afterwards
    manager.onInboundFrame(
      directFrame(
        "ack-1",
        Inbound.mediatorMessage("ack-1", type: Inbound.typeAck, body: #"{"ids":["req-1"]}"#)
      ),
      generation: 0)
    try await waitForIdle(manager)

    // Then
    #expect(fixture.navia.unpacked.isEmpty)
    #expect(waiter.completedValue == .connectionLost)
  }

  @Test("a control frame that finds Navia closed completes no waiter and reaches no handler")
  func controlFrameFindsNaviaClosed() async throws {
    // Given
    let (manager, events) = seeingManager()
    let waiter = try #require(fixture.correlator.register(connectionID: 0, id: "req-1"))
    let closedFrame = #"{"protected":"eyJ","ciphertext":"closed"}"#
    fixture.navia.stubUnpack(closedFrame) { _ in .naviaClosed }

    // When
    manager.onInboundFrame(closedFrame)
    try await waitForIdle(manager)

    // Then
    #expect(!waiter.isCompleted)
    #expect(events.events.isEmpty)
    #expect(fixture.navia.probes == 0)
  }

  @Test("the lock deadline check runs before a control frame is unpacked")
  func deadlineCheckBeforeAControlUnpack() async throws {
    // Given
    let payload = #"{"protected":"eyJ","ciphertext":"ack-1"}"#
    let steps = fixture.steps
    fixture.navia.stubUnpack(payload) { _ in
      steps.record("unpack")
      return .unpacked(
        Inbound.mediatorMessage("ack-1", type: Inbound.typeAck, body: #"{"ids":[]}"#))
    }
    let manager = fixture.manager()

    // When
    manager.onInboundFrame(payload)
    try await waitForIdle(manager)

    // Then
    #expect(steps.events == ["deadline check", "unpack"])
  }

  @Test(
    "a queued delivery whose escaped key hides its delivery id from the lane classifier keeps its place on the main lane"
  )
  func escapedDeliveryKeepsItsPlace() async throws {
    // Given - a delivery whose unpack is held, and behind it a delivery whose delivery_id is
    // spelled with an escape, which the classifier does not read as the key
    let (manager, events) = recordingManager()
    let unpackGate = holdUnpack("p-held", Inbound.message("m-held"))
    let escaped =
      #"{"delivery\u005fid":"delivery-escaped","protected":"eyJ","ciphertext":"escaped"}"#
    frame(escaped, Inbound.message("m-escaped"))
    manager.onInboundFrame(Inbound.delivery("delivery-1", "p-held"))
    manager.onInboundFrame(escaped)
    try await waitForUnpack("p-held")
    try await waitForBacklog(manager, 2)

    // Then - it waits behind the delivery ahead of it
    #expect(events.events.isEmpty)

    // When
    unpackGate.open()
    try await waitForIdle(manager)

    // Then - in order, and ACKed by its delivery id
    #expect(events.events == ["m-held", "m-escaped"])
    #expect(ackedIDs == ["delivery-1", "delivery-escaped"])
    #expect(
      fixture.logCount("Queued delivery on the control lane - handed to the main lane") == 1)
  }

  @Test(
    "main-lane order and one handler at a time hold while direct ACKs interleave, under a real multi-threaded dispatcher"
  )
  func orderWhileDirectAcksInterleave() async throws {
    // Given - deliveries and direct mediator ACKs from one producer, with the stages on the
    // cooperative pool's threads
    let total = 400
    let ackTracker = AckTracker()
    let manager = fixture.manager(ackTracker: ackTracker)
    let waiters = stride(from: 0, to: total, by: 10).map { index in
      ackTracker.register("w\(index)")
    }
    let frames = (0..<total).flatMap { index in
      let delivery = frame("f\(index)", Inbound.message("m\(index)"))
      guard index % 10 == 0 else { return [delivery] }
      let ack = directFrame(
        "ack-\(index)",
        Inbound.mediatorMessage(
          "ack-\(index)", type: Inbound.typeAck, body: #"{"ids":["w\#(index)"]}"#))
      return [delivery, ack]
    }
    let recorded = OSAllocatedUnfairLock(initialState: [Int]())
    let inFlight = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      inFlight.withLock { count in
        count.now += 1
        count.most = max(count.most, count.now)
      }
      await Task.yield()
      if Bool.random() {
        for _ in 0..<Int.random(in: 0..<10) { await Task.yield() }
      }
      recorded.withLock { $0.append(Int(Self.idOf(json).dropFirst()) ?? -1) }
      inFlight.withLock { $0.now -= 1 }
    }

    // When
    for frame in frames { manager.onInboundFrame(frame) }
    try #require(
      await waitUntil(timeout: .seconds(10)) {
        recorded.withLock { $0.count } == total && waiters.allSatisfy(\.isCompleted)
      })

    // Then - every handler in order, one at a time, and every ACK waiter resolved
    #expect(recorded.withLock { $0 } == Array(0..<total))
    #expect(inFlight.withLock { $0.most } == 1)
  }

  @Test("no log line carries a request id or a reply body")
  func noRequestIDOrReplyBodyLogged() async throws {
    // Given
    let manager = fixture.manager()
    _ = fixture.correlator.register(connectionID: 0, id: "req-secret-1")
    _ = fixture.correlator.register(connectionID: 0, id: "req-secret-2")

    // When - a NACK and a reply naming them, and a reply that names nothing pending
    manager.onInboundFrame(
      directFrame(
        "nack-1",
        Inbound.mediatorMessage(
          "nack-1", type: Inbound.typeNack,
          body: #"{"ids":["req-secret-1"],"code":"stale_session"}"#)))
    manager.onInboundFrame(
      directFrame(
        "grant-1",
        Inbound.mediatorMessage(
          "grant-1", type: Inbound.typeGrant,
          body: #"{"request_id":"req-secret-2","token":"\#(Inbound.grantToken)"}"#)))
    manager.onInboundFrame(
      directFrame(
        "grant-2",
        Inbound.mediatorMessage(
          "grant-2", type: Inbound.typeGrant,
          body: #"{"request_id":"req-secret-3","token":"\#(Inbound.grantToken)"}"#)))
    try await waitForIdle(manager)

    // Then
    let lines = fixture.sink.messages
    for secret in ["req-secret-1", "req-secret-2", "req-secret-3", Inbound.grantToken] {
      #expect(!lines.contains { $0.contains(secret) }, "\(secret) reached the log: \(lines)")
    }
  }
}
