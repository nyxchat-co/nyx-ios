import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// Tests for `WebSocketManager`'s inbound pipeline: frames are applied in socket order, the next
/// message waits for every handler of the current one, direct ACK frames from the configured
/// mediator DID whose sender Navia proved still resolve while a handler is busy, an ACK-typed
/// queued delivery or an ACK from any other DID resolves nothing, and de-duplication happens in
/// the dispatch stage, so a message counts as processed only once its handlers are about to run
/// and only when its sender is proven. The port of nyx-android's
/// `WebSocketManagerInboundPipelineTest`.
///
/// The live bug this guards: the gateway sends a whistle `accept` and then the `delivered` receipt
/// for the open text back to back. With one task per frame the receipt was looked up before the
/// accept had rebound the organisation participant, matched no conversation and was dropped for
/// good, leaving the open text on a single tick.
///
/// The control lane is covered too: a bare JSON object with neither `delivery_id` nor `json` at the
/// top level, the shape of the mediator's direct frames, is decoded on its own stage, so the
/// mediator's ACK, NACK or content reply resolves its waiter while the main lane is still unpacking
/// a delivery, and no direct frame of the mediator's is ever ACKed, recorded or handed to a handler.
///
/// Frames are fed through `WebSocketManager.onInboundFrame(_:generation:)`, the entry point the
/// socket's listener calls, so no socket is involved. Most frames are bare strings mapped to an
/// unpack result, which stay on the main lane. The stages run for real: a step that Android takes
/// with `advanceUntilIdle()` waits until `inboundBacklog` is zero, and one it takes with
/// `runCurrent()` waits for what it expects to see.
@Suite(.timeLimit(.minutes(1)))
struct WebSocketManagerInboundPipelineTests {
  let fixture = ManagerFixture()

  init() {
    // A payload with no unpack result fails as a frame that is not DIDComm, which is no fault of
    // the frame. ACKs pack, and the store probe answers.
    fixture.navia.failUnstubbed(with: Inbound.foreignFailure)
    fixture.mediatorDIDs.did = Inbound.serverFacingDID
    fixture.packer.answer { _ in .packed(Inbound.packedAck) }
  }

  // MARK: - Helpers

  /// Registers `message` as the unpack result of `payload` and returns `payload` as the frame.
  @discardableResult
  func frame(_ payload: String, _ message: UnpackedMessage) -> String {
    fixture.navia.stubUnpack(payload, to: message)
    return payload
  }

  /// Fails every unpack of `payload` with `failure` from now on.
  func failUnpack(_ payload: String, _ failure: MediatorUnpackFailure) {
    fixture.navia.stubUnpack(payload) { _ in .failed(failure) }
  }

  /// A direct frame, the shape the mediator writes its own frames in: a bare JWE object with
  /// neither `delivery_id` nor `json` at the top level, which the lane classifier sends to the
  /// control stage. Registered as the unpack result of `message` and returned as the frame.
  func directFrame(_ tag: String, _ message: UnpackedMessage) -> String {
    frame(directFrameText(tag), message)
  }

  /// The bytes of a direct frame tagged `tag`, with nothing registered to unpack it.
  func directFrameText(_ tag: String) -> String {
    #"{"protected":"eyJ","ciphertext":"\#(tag)"}"#
  }

  /// The id of the message `json` hands a handler, or `raw:` and the frame for a frame that is not
  /// a JSON object.
  static func idOf(_ json: String) -> String {
    guard let document = try? JSONObject(parsing: json) else { return "raw:\(json)" }
    return document.optString("id")
  }

  /// Every id named by the ACKs handed to the packer, in the order they were packed.
  var ackedIDs: [String] {
    fixture.packer.calls.filter { !$0.openNavia }.map { call in
      let ack = try? JSONObject(parsing: call.plaintext)
      return ack?.optJSONObject("body")?.optJSONArray("ids")?.optString(0) ?? ""
    }
  }

  /// How many ACKs were handed to the packer.
  var ackPacks: Int { fixture.packer.calls.filter { !$0.openNavia }.count }

  /// The lines of the inbound flow's category, Android's `INVITE_FLOW_RECEIVER` tag.
  var flowLines: [String] {
    fixture.sink.entries.filter { $0.category == NyxLog.Category.inbound.name }.map(\.message)
  }

  /// The warnings of the inbound flow's category.
  var flowWarnings: [String] {
    fixture.sink.entries.filter {
      $0.category == NyxLog.Category.inbound.name && $0.level == .warning
    }.map(\.message)
  }

  /// The warnings of the manager's own category, Android's `WebSocketManager` tag.
  var managerWarnings: [String] {
    fixture.sink.entries.filter {
      $0.category == NyxLog.Category.websocket.name && $0.level == .warning
    }.map(\.message)
  }

  /// Waits until every frame fed so far has been through the pipeline, its ACK included.
  func waitForIdle(
    _ manager: WebSocketManager, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try #require(
      await waitUntil { manager.inboundBacklog == 0 },
      "\(manager.inboundBacklog) item(s) still in the pipeline", sourceLocation: sourceLocation)
  }

  /// Waits until `count` items are queued or in a stage: the frames a held stage keeps behind it.
  func waitForBacklog(
    _ manager: WebSocketManager, _ count: Int, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try #require(
      await waitUntil { manager.inboundBacklog == count },
      "\(manager.inboundBacklog) item(s) in the pipeline", sourceLocation: sourceLocation)
  }

  /// Waits until `timeline` holds `count` events.
  func waitForEvents(
    _ timeline: Timeline, _ count: Int, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try #require(
      await waitUntil { timeline.events.count >= count }, "\(timeline.events)",
      sourceLocation: sourceLocation)
  }

  /// A manager whose handler records the id of every message it is handed.
  func recordingManager(ackTracker: any AckTracking = AckTracker()) -> (WebSocketManager, Timeline)
  {
    let manager = fixture.manager(ackTracker: ackTracker)
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in events.record(Self.idOf(json)) }
    return (manager, events)
  }

  /// A manager whose handler records every document it is handed, as it was handed.
  func seeingManager() -> (WebSocketManager, Timeline) {
    let manager = fixture.manager()
    let seen = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in seen.record(json) }
    return (manager, seen)
  }

  // MARK: - The mediator's received time

  /// Fails socket A and lets the backoff run out until socket B is dialled.
  func dropSocketAAndWaitForSocketB() async throws {
    fixture.socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForLog("Scheduling reconnect")
    try #require(
      await waitUntil {
        fixture.clock.advance(by: .milliseconds(1_001))
        return fixture.connecting.dials >= 2
      }, "socket B was not dialled")
  }

  /// A delivery of `payload` that carries `receivedAt` next to its delivery id.
  static func timedDelivery(_ deliveryID: String, _ payload: String, receivedAt: Int64) -> String {
    #"{"delivery_id":"\#(deliveryID)","received_at":\#(receivedAt),"json":"\#(payload)"}"#
  }

  @Test("the mediator's received_at reaches the handler document")
  func receivedAtReachesHandler() async throws {
    // Given - a delivery frame that carries the mediator's time, within the last minute
    let receivedAt = fixture.wallClock.currentTimeMillis - 30_000
    let wrapped = Self.timedDelivery(
      "delivery-rt", frame("rt-1", Inbound.message("m-rt")), receivedAt: receivedAt)
    let (manager, seen) = seeingManager()
    // The mediator's clock matches this device's, as its upgrade reply's Date told us
    let now = fixture.wallClock.currentTimeMillis
    manager.clockOffset(of: 0).seed(serverTime: now, now: now)

    // When
    manager.onInboundFrame(wrapped)
    try await waitForIdle(manager)

    // Then
    let document = try JSONObject(parsing: try #require(seen.events.first))
    #expect(document.optLong("received_at") == receivedAt)
  }

  @Test("the queue moves with each delivery, and settles as far as the last one stored")
  func queueProgressFollowsTheDeliveries() async throws {
    // Given
    let now = fixture.wallClock.currentTimeMillis
    let (manager, _) = seeingManager()
    manager.clockOffset(of: 0).seed(serverTime: now, now: now)
    #expect(manager.queueProgress == QueueProgress())

    // When
    manager.onInboundFrame(
      Self.timedDelivery("d-1", frame("rt-1", Inbound.message("m-1")), receivedAt: now - 30_000))
    try await waitForIdle(manager)

    // Then - it arrived and was settled
    #expect(manager.queueProgress == QueueProgress(steps: 2, settledUntil: now - 30_000))
  }

  @Test("a frame's received_at is moved onto the device clock by the connection's offset")
  func receivedAtMovedByOffset() async throws {
    // Given - this device runs 2 minutes ahead of the mediator, as the upgrade reply's Date said
    let now = fixture.wallClock.currentTimeMillis
    let sentAt = now - 120_000 - 30_000
    let (manager, seen) = seeingManager()
    manager.clockOffset(of: 0).seed(serverTime: now - 120_000, now: now)

    // When
    manager.onInboundFrame(
      Self.timedDelivery("d-1", frame("rt-2", Inbound.message("m-2")), receivedAt: sentAt))
    try await waitForIdle(manager)

    // Then
    let document = try JSONObject(parsing: try #require(seen.events.first))
    #expect(document.optLong("received_at") == sentAt + 120_000)
  }

  @Test("the upgrade reply's Date seeds the offset, so a queue of old frames keeps its sent times")
  func upgradeDateSeedsOffset() async throws {
    // Given - this device runs 2 minutes ahead of the mediator, and the socket's upgrade reply
    // carried the mediator's Date
    let now = fixture.wallClock.currentTimeMillis
    let manager = fixture.manager()
    let seen = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in seen.record(json) }
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.socketA.upgradeDateMillis = now - 120_000
    fixture.openWithHello(fixture.socketA)
    try #require(await waitUntil { !fixture.socketA.sent.isEmpty }, "no AUTH written")

    // When - a frame that waited three hours in the queue arrives
    let sentAt = now - 3 * 60 * 60 * 1_000
    manager.onInboundFrame(
      Self.timedDelivery("d-1", frame("rt-4", Inbound.message("m-4")), receivedAt: sentAt))
    try await waitForIdle(manager)

    // Then - the frames could not have taught the offset, the Date did
    let document = try JSONObject(parsing: try #require(seen.events.first))
    #expect(document.optLong("received_at") == sentAt + 120_000)
  }

  @Test("a redial leaves the offset of the connection a queued frame arrived on alone")
  func redialKeepsOffsetOfEarlierConnection() async throws {
    // Given - this device runs 2 minutes ahead of the mediator, as socket A's upgrade reply said
    let now = fixture.wallClock.currentTimeMillis
    let (manager, seen) = seeingManager()
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.socketA.upgradeDateMillis = now - 120_000
    fixture.openWithHello(fixture.socketA)
    try #require(await waitUntil { !fixture.socketA.sent.isEmpty }, "no AUTH written")

    // When - socket A drops and socket B is dialled, and only then the decode stage reaches a
    // frame that A received three hours ago, queued behind a backlog
    try await dropSocketAAndWaitForSocketB()
    let sentAt = now - 3 * 60 * 60 * 1_000
    // The first dial claims generation 1
    manager.onInboundFrame(
      Self.timedDelivery("d-1", frame("rt-5", Inbound.message("m-5")), receivedAt: sentAt),
      generation: 1)
    try await waitForIdle(manager)

    // Then - the frame is read with A's estimate, not with the empty one of B's dial
    let document = try JSONObject(parsing: try #require(seen.events.first))
    #expect(document.optLong("received_at") == sentAt + 120_000)
  }

  @Test("each connection learns its own offset")
  func connectionsLearnTheirOwnOffset() async throws {
    // Given - socket A's upgrade reply said this device runs 2 minutes ahead; socket B's, that
    // the clocks agree
    let now = fixture.wallClock.currentTimeMillis
    let (manager, seen) = seeingManager()
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.socketA.upgradeDateMillis = now - 120_000
    fixture.openWithHello(fixture.socketA)
    try #require(await waitUntil { !fixture.socketA.sent.isEmpty }, "no AUTH written")
    try await dropSocketAAndWaitForSocketB()
    fixture.socketB.upgradeDateMillis = now
    fixture.openWithHello(fixture.socketB)
    try #require(await waitUntil { !fixture.socketB.sent.isEmpty }, "no AUTH written")

    // When - each connection delivers a frame stamped three hours ago
    let sentAt = now - 3 * 60 * 60 * 1_000
    manager.onInboundFrame(
      Self.timedDelivery("d-1", frame("rt-6", Inbound.message("m-6")), receivedAt: sentAt),
      generation: 1)
    manager.onInboundFrame(
      Self.timedDelivery("d-2", frame("rt-7", Inbound.message("m-7")), receivedAt: sentAt))
    try await waitForIdle(manager)

    // Then
    let stamps = try seen.events.map { try JSONObject(parsing: $0).optLong("received_at") }
    #expect(stamps == [sentAt + 120_000, sentAt])
  }

  @Test("a delivery with no received_at gives the handlers a document without one")
  func noReceivedAtNoField() async throws {
    let (manager, seen) = seeingManager()

    manager.onInboundFrame(Inbound.delivery("d-1", frame("rt-3", Inbound.message("m-3"))))
    try await waitForIdle(manager)

    #expect(try !JSONObject(parsing: try #require(seen.events.first)).has("received_at"))
  }

  @Test("a raw frame that failed to unpack reaches no handler, whatever it claims for itself")
  func rawFrameReachesNoHandler() async throws {
    // Given - an object that is no DIDComm and claims a time of its own
    let raw =
      #"{"id":"raw-1","type":"\#(Inbound.typeChat)","from":"x","received_at":1700000000000}"#
    let (manager, seen) = seeingManager()

    manager.onInboundFrame(raw)
    try await waitForIdle(manager)

    #expect(seen.events.isEmpty)
  }

  // MARK: - Wire 2.0: the proof of a sender and the verdicts of the clock

  @Test(
    "a frame whose sender Navia cannot prove reaches no handler and is ACKed by its delivery id")
  func unprovenSenderReachesNoHandler() async throws {
    // Given
    failUnpack("unproven-1", Inbound.senderNotProven)
    let (manager, seen) = seeingManager()

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-unproven", "unproven-1"))
    try await waitForIdle(manager)

    // Then - a forged sender is settled, never dispatched
    #expect(seen.events.isEmpty)
    #expect(ackedIDs == ["delivery-unproven"])
  }

  /// A manager whose socket is authenticated: the packer answers the AUTH as the manager tests do
  /// and the ACKs as this suite does.
  private func authenticatedManager() async throws -> WebSocketManager {
    fixture.packer.answer { call in
      .packed(call.openNavia ? ManagerFixture.packedAuth : Inbound.packedAck)
    }
    return try await fixture.authenticatedManager()
  }

  private static let expired = MediatorUnpackFailure(kind: .timeVerdict, name: "Expired")
  private static let notYetValid = MediatorUnpackFailure(kind: .timeVerdict, name: "NotYetValid")

  @Test("a delivery the clock refuses is not ACKed before the AUTH is accepted, and not dispatched")
  func timeVerdictBeforeAuthIsNotAcked() async throws {
    // Given - a connection that has not authenticated: the mediator's AUTH ACK is stamped with its
    // own time, so a phone whose clock is days off never gets that far
    failUnpack("late-1", Self.expired)
    let (manager, seen) = seeingManager()

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-late", "late-1"))
    try await waitForIdle(manager)

    // Then - the queue the mediator holds is left alone, and nothing reached a handler
    #expect(ackPacks == 0)
    #expect(seen.events.isEmpty)
    #expect(manager.timeDroppedCount == 1)
  }

  @Test("a delivery the clock refuses is ACKed on an authenticated connection and raises the fault")
  func timeVerdictAfterAuthIsAckedAndFlagged() async throws {
    // Given
    let manager = try await authenticatedManager()
    let acksBefore = ackPacks
    failUnpack("late-1", Self.notYetValid)
    #expect(!manager.clockFault)

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-late", "late-1"))
    try await waitForIdle(manager)

    // Then
    try #require(await waitUntil { ackPacks == acksBefore + 1 })
    #expect(ackedIDs.last == "delivery-late")
    #expect(manager.clockFault)
  }

  @Test("the clock fault ends when a frame passes the clock again")
  func clockFaultEndsOnTheNextFrame() async throws {
    // Given
    let manager = try await authenticatedManager()
    failUnpack("late-1", Self.expired)
    manager.onInboundFrame(Inbound.delivery("delivery-late", "late-1"))
    try #require(await waitUntil { manager.clockFault })

    // When a frame that unpacks arrives
    fixture.navia.stubUnpack("ok-1", to: Inbound.message("m-ok"))
    manager.onInboundFrame(Inbound.delivery("delivery-ok", "ok-1"))
    try await waitForIdle(manager)

    // Then
    try #require(await waitUntil { !manager.clockFault })
  }

  @Test("a lock or a disconnect ends the clock fault")
  func disconnectEndsTheClockFault() async throws {
    // Given
    let manager = try await authenticatedManager()
    failUnpack("late-1", Self.expired)
    manager.onInboundFrame(Inbound.delivery("delivery-late", "late-1"))
    try #require(await waitUntil { manager.clockFault })

    // When
    manager.disconnect()

    // Then
    #expect(!manager.clockFault)
  }

  /// Dials once, opens socket A with an upgrade reply dated `offsetMillis` from this device's
  /// clock, and returns the manager: the connection has no AUTH ACK and no frame.
  private func openedManager(upgradeDateOffsetMillis offsetMillis: Int64) async throws
    -> WebSocketManager
  {
    let now = fixture.wallClock.currentTimeMillis
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.socketA.upgradeDateMillis = now + offsetMillis
    fixture.openWithHello(fixture.socketA)
    try #require(await waitUntil { !fixture.socketA.sent.isEmpty }, "no AUTH written")
    return manager
  }

  private static let hourMillis: Int64 = 60 * 60 * 1_000

  @Test("an upgrade Date a day or more behind the phone raises the clock fault with no frame")
  func upgradeDateBehindRaisesFault() async throws {
    // Given - the phone is two days ahead of the mediator, which drops its AUTH without a word
    let manager = try await openedManager(upgradeDateOffsetMillis: -48 * Self.hourMillis)

    // Then - no frame ever failed the time check here, the header said it
    #expect(manager.clockFault)
    #expect(manager.timeDroppedCount == 0)
  }

  @Test("an upgrade Date a month or more ahead of the phone raises the clock fault")
  func upgradeDateAheadRaisesFault() async throws {
    // Given - the phone is 40 days behind, so its AUTH is already expired
    let manager = try await openedManager(upgradeDateOffsetMillis: 40 * 24 * Self.hourMillis)

    // Then
    #expect(manager.clockFault)
  }

  @Test("an upgrade Date close to the phone's clock raises nothing")
  func upgradeDateCloseRaisesNothing() async throws {
    // Given - the phone is 22 hours ahead, under the bound that sits an hour short of the
    // mediator's day
    let manager = try await openedManager(upgradeDateOffsetMillis: -22 * Self.hourMillis)

    // Then
    #expect(!manager.clockFault)
  }

  @Test("the clock fault the upgrade Date raised is told to its observers")
  func upgradeDateFaultIsObserved() async throws {
    // Given
    let now = fixture.wallClock.currentTimeMillis
    let manager = fixture.manager()
    var values = manager.observeClockFault().makeAsyncIterator()
    #expect(await values.next() == false)
    manager.connect()
    try await fixture.waitForDials(1)

    // When
    fixture.socketA.upgradeDateMillis = now - 48 * Self.hourMillis
    fixture.openWithHello(fixture.socketA)

    // Then
    #expect(await values.next() == true)
  }

  @Test("a delivery the clock refuses is left unACKed once the clock was set after the AUTH")
  func timeVerdictAfterClockSetIsNotAcked() async throws {
    // Given - an authenticated connection whose AUTH ACK passed on a right clock, and the user
    // then sets the date back two days
    let manager = try await authenticatedManager()
    let acksBefore = ackPacks
    fixture.wallClock.setWall(fixture.wallClock.wallNow.addingTimeInterval(-2 * 24 * 60 * 60))
    failUnpack("late-1", Self.notYetValid)
    let seen = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in seen.record(json) }

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-late", "late-1"))
    try await waitForIdle(manager)

    // Then - the mediator keeps the delivery, and the fault is raised
    #expect(ackPacks == acksBefore)
    #expect(seen.events.isEmpty)
    #expect(manager.clockFault)
    #expect(manager.timeDroppedCount == 1)
  }

  @Test("a clock set after the AUTH redials the connection, so its AUTH proves the clock again")
  func clockSetAfterAuthRedials() async throws {
    // Given
    let manager = try await authenticatedManager()
    #expect(fixture.connecting.dials == 1)
    fixture.wallClock.setWall(fixture.wallClock.wallNow.addingTimeInterval(2 * 24 * 60 * 60))
    failUnpack("late-1", Self.expired)

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-late", "late-1"))

    // Then - the old connection is replaced
    try await fixture.waitForDials(2)
    #expect(!manager.isConnected)
  }

  @Test("a delivery the clock refuses is still ACKed when the clock ran on as it should")
  func timeVerdictAfterTimePassedIsAcked() async throws {
    // Given - hours pass on both clocks since the AUTH, as a long-lived connection sees
    let manager = try await authenticatedManager()
    let acksBefore = ackPacks
    fixture.wallClock.advance(by: .seconds(6 * 60 * 60))
    failUnpack("late-1", Self.expired)

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-late", "late-1"))
    try await waitForIdle(manager)

    // Then - a frame that really expired is settled, and the connection stays
    try #require(await waitUntil { ackPacks == acksBefore + 1 })
    #expect(ackedIDs.last == "delivery-late")
    #expect(fixture.connecting.dials == 1)
  }

  @Test("a small step of the clock after the AUTH does not stop a refused delivery being ACKed")
  func timeVerdictAfterSmallStepIsAcked() async throws {
    // Given - a time sync moved the clock by a few minutes
    let manager = try await authenticatedManager()
    let acksBefore = ackPacks
    fixture.wallClock.setWall(fixture.wallClock.wallNow.addingTimeInterval(-5 * 60))
    failUnpack("late-1", Self.expired)

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-late", "late-1"))
    try await waitForIdle(manager)

    // Then
    try #require(await waitUntil { ackPacks == acksBefore + 1 })
    #expect(ackedIDs.last == "delivery-late")
  }

  // MARK: - Ordering

  @Test("handlers see messages in socket order when the first handler suspends")
  func socketOrder() async throws {
    // Given - the accept's handler takes a while, as the whistle rebind does in production
    let accept = frame("accept-frame", Inbound.message("accept-1", type: Inbound.typeWhistleAccept))
    let delivered = frame(
      "delivered-frame",
      Inbound.message("delivered-1", type: Inbound.typeDelivered, body: #"{"ids":["open-1"]}"#))
    let manager = fixture.manager()
    let events = Timeline()
    let clock = fixture.clock
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let id = Self.idOf(json)
      if id == "accept-1" {
        events.record("accept:start")
        try await clock.sleep(for: .milliseconds(500))
        events.record("accept:end")
      } else {
        events.record(id)
      }
    }

    // When - both arrive back to back
    manager.onInboundFrame(accept)
    manager.onInboundFrame(delivered)
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .milliseconds(500))
    try await waitForIdle(manager)

    // Then
    #expect(events.events == ["accept:start", "accept:end", "delivered-1"])
  }

  @Test("the next message waits until every handler has returned")
  func nextMessageWaits() async throws {
    // Given
    let gate = TestGate()
    let first = frame("f-1", Inbound.message("m-1"))
    let second = frame("f-2", Inbound.message("m-2"))
    let manager = fixture.manager()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let id = Self.idOf(json)
      if id == "m-1" { try await gate.wait() }
      events.record(id)
    }

    // When - the first handler is held
    manager.onInboundFrame(first)
    manager.onInboundFrame(second)
    try await waitForBacklog(manager, 2)

    // Then - the second message has not been handed out
    #expect(events.events.isEmpty)

    // When - the first handler returns
    gate.open()
    try await waitForIdle(manager)

    // Then
    #expect(events.events == ["m-1", "m-2"])
  }

  @Test("ordering holds under a real multi-threaded dispatcher")
  func orderingUnderRealThreads() async throws {
    // Given - handlers that yield a random number of times
    let total = 500
    let frames = (0..<total).map { index in frame("f\(index)", Inbound.message("m\(index)")) }
    let manager = fixture.manager()
    let recorded = OSAllocatedUnfairLock(initialState: [Int]())
    let inFlight = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      inFlight.withLock { count in
        count.now += 1
        count.most = max(count.most, count.now)
      }
      let index = Int(Self.idOf(json).dropFirst()) ?? -1
      await Task.yield()
      if index % 2 == 0 {
        for _ in 0..<Int.random(in: 0..<20) { await Task.yield() }
      }
      recorded.withLock { $0.append(index) }
      inFlight.withLock { $0.now -= 1 }
    }

    // When - every frame is produced from one thread, as the socket's listener does
    for frame in frames { manager.onInboundFrame(frame) }
    try #require(
      await waitUntil(timeout: .seconds(10)) { recorded.withLock { $0.count } == total })

    // Then
    #expect(recorded.withLock { $0 } == Array(0..<total))
    #expect(inFlight.withLock { $0.most } == 1)
  }
}

/// The types, DIDs, frames and failures of `WebSocketManagerInboundPipelineTests`.
enum Inbound {
  static let typeChat = "https://example.org/protocols/basic/1.0/message"
  static let typeAck = "https://didcomm.org/navia/1.0/ack"
  static let typeDelivered = "https://didcomm.org/navia/1.0/delivered"
  static let typeWhistleAccept = "https://didcomm.org/navia-whistle/2.0/accept"
  static let typeGroupMembers = "https://didcomm.org/navia/1.0/group-members"
  static let typeNack = "https://didcomm.org/navia/1.0/nack"

  /// A content reply's type, as attachments' upload grant is.
  static let typeGrant = "https://didcomm.org/navia/1.0/blob-upload-grant"

  /// A reply body's secret: a grant carries URLs and tokens.
  static let grantToken = "grant-token-secret"
  static let peerDID = "did:peer:2.EzPeerDid"

  /// A DID of the sender's own, minted to authcrypt a frame to one of ours.
  static let throwawayDID = "did:peer:2.EzThrowawaySenderDid"
  static let ownDID = "did:peer:2.EzOwnDid"
  static let serverFacingDID = "did:peer:2.EzServerFacingDid"
  static let handlerID = "recorder"
  static let packedAck = "packed-ack"

  /// The warning for a message whose handlers met the closed key gate.
  static let keyGateWarning =
    "Inbound message handlers met the closed key gate - message left incomplete"

  /// A Navia store category a handler reads.
  static let category = "whistles"

  static let ackQueued = "ACK ignored: arrived as a queued delivery"
  static let ackNotMediator = "ACK ignored: sender is not the mediator"

  /// The entry the store probe reads, as `FakeSocketNavia.probedEntries` records it.
  static let probeEntry =
    "\(AppConstants.WebSocket.storeProbeCategory)/\(AppConstants.WebSocket.storeProbeKey)"

  /// Navia's failures, by kind: a fault of the frame, and the ones that may clear on redelivery.
  static let unpackingError = MediatorUnpackFailure(kind: .frameFault, name: "UnpackingError")
  static let databaseError = MediatorUnpackFailure(kind: .other, name: "DatabaseError")
  static let generalError = MediatorUnpackFailure(kind: .other, name: "GeneralError")
  static let senderNotProven = MediatorUnpackFailure(kind: .frameFault, name: "SenderNotProven")

  /// A failure from outside Navia's error type, as a payload that is not DIDComm fails.
  static let foreignFailure = MediatorUnpackFailure(kind: .other, name: "TestFailure")

  /// A Rust panic in the unpack, which UniFFI reports as an internal error.
  static let rustPanic = MediatorUnpackFailure(kind: .other, name: "UniffiInternalError")

  /// An unpacked message, from `peerDID` unless `from` names another sender. Navia unpacks only a
  /// frame whose sender it proved, so every message here is a proven one; a frame it cannot prove
  /// fails to unpack (`senderNotProven`).
  static func message(
    _ id: String, type: String = typeChat, body: String = "{}", from: String = peerDID
  ) -> UnpackedMessage {
    UnpackedMessage(
      id: id, msgType: type, body: body, from: from, to: [ownDID],
      createdTime: 1_750_000_000, expiresTime: 1_750_086_400)
  }

  /// A frame of the mediator's own: authcrypted from the configured mediator DID, its sender
  /// proven.
  static func mediatorMessage(_ id: String, type: String, body: String) -> UnpackedMessage {
    message(id, type: type, body: body, from: ManagerFixture.mediatorDID)
  }

  /// A mediator delivery frame carrying `deliveryID` around `payload`.
  static func delivery(_ deliveryID: String, _ payload: String) -> String {
    #"{"delivery_id":"\#(deliveryID)","json":"\#(payload)"}"#
  }

  /// A mediator delivery of a stored JSON object, `deliveryID` inserted after it as navia-server
  /// does. The payload that reaches the unpack is `jsonPayload` exactly, since it is compact.
  static func objectDelivery(_ deliveryID: String, _ jsonPayload: String) -> String {
    #"{"json":\#(jsonPayload),"delivery_id":"\#(deliveryID)"}"#
  }

  /// A queued delivery of a stored JWE-shaped object with a top-level `1e999` member: navia-server
  /// relays the number verbatim and inserts `deliveryID` beside it, and org.json refuses to read
  /// the result. Navia ignores both extra members, so the frame itself is what gets unpacked.
  static func unreadableDelivery(_ deliveryID: String) -> String {
    #"{"protected":"eyJ","ciphertext":"c","x":1e999,"delivery_id":"\#(deliveryID)"}"#
  }
}
