import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The routed sends, their ACKs and NACKs, and the frame budget of
/// `WebSocketManagerConnectionTests`.
extension WebSocketManagerConnectionTests {
  static let confirmTimeout = AppConstants.WebSocket.sendConfirmTimeout
  static let maxFrameBytes = AppConstants.WebSocket.maxFrameBytes

  func errorLines() -> [String] { fixture.sink.messages(at: .error) }

  private func forward(_ n: Int) -> RoutedFrame {
    RoutedFrame(frame: "forward-\(n)", ackId: "ack-\(n)")
  }

  // MARK: - The routed send

  @Test("a routed send writes the frame and is Acked on the mediator's ACK of its forward id")
  func routedSendAcked() async throws {
    // Given
    let manager = try await fixture.authenticatedManager()

    // When
    let pending = Task { try await manager.sendRouted(frames: [forward(1)]) }
    try #require(await waitUntil { socketA.sent.contains("forward-1") })
    #expect(!pending.isCancelled)

    // Then - no other frame goes behind it
    #expect(probesSent(socketA) == 0)
    fixture.deliverMediatorAck(socketA, ackedID: "ack-1")
    #expect(try await pending.value == [.acked])
  }

  @Test("a routed send whose forward the mediator NACKs is Nacked with the code, never Acked")
  func routedSendNacked() async throws {
    let manager = try await fixture.authenticatedManager()

    let pending = Task { try await manager.sendRouted(frames: [forward(1)]) }
    try #require(await waitUntil { socketA.sent.contains("forward-1") })
    fixture.deliverMediatorNack(
      socketA, ids: ["ack-1"], code: .rateLimited, retryAfterSeconds: 7)

    #expect(try await pending.value == [.nacked(code: .rateLimited, retryAfterSeconds: 7)])
    #expect(manager.updateRequired == nil)
  }

  @Test("a gone that says closed hands over the DID the forward was for, before the send returns")
  func routedSendToAClosedDid() async throws {
    let handed = OSAllocatedUnfairLock<[String]>(initialState: [])
    let manager = try await fixture.authenticatedManager(
      closedDestination: { did in handed.withLock { $0.append(did) } })
    var closed = forward(1)
    closed.destination = "did:peer:2.closed"
    var gone = forward(2)
    gone.destination = "did:peer:2.gone"

    let first = Task { [closed] in try await manager.sendRouted(frames: [closed]) }
    try #require(await waitUntil { socketA.sent.contains("forward-1") })
    fixture.deliverMediatorNack(socketA, ids: ["ack-1"], code: .gone, closed: true, frame: "nack-1")
    #expect(try await first.value == [.nacked(code: .gone, retryAfterSeconds: nil)])
    #expect(handed.withLock { $0 } == ["did:peer:2.closed"])

    let second = Task { [gone] in try await manager.sendRouted(frames: [gone]) }
    try #require(await waitUntil { socketA.sent.contains("forward-2") })
    fixture.deliverMediatorNack(socketA, ids: ["ack-2"], code: .gone, frame: "nack-2")
    #expect(try await second.value == [.nacked(code: .gone, retryAfterSeconds: nil)])
    #expect(handed.withLock { $0 } == ["did:peer:2.closed"])
  }

  @Test("the answers of a batch are awaited side by side and kept in order")
  func routedBatchMixedAnswers() async throws {
    let manager = try await fixture.authenticatedManager()

    let pending = Task {
      try await manager.sendRouted(frames: [forward(1), forward(2), forward(3)])
    }
    try #require(await waitUntil { socketA.sent.contains("forward-3") })
    #expect(socketA.sent.suffix(3) == ["forward-1", "forward-2", "forward-3"])
    fixture.deliverMediatorNack(socketA, ids: ["ack-2"], code: .forbidden, frame: "nack-2")
    fixture.deliverMediatorAck(socketA, ackedID: "ack-3")
    fixture.deliverMediatorAck(socketA, ackedID: "ack-1")

    #expect(
      try await pending.value == [
        .acked, .nacked(code: .forbidden, retryAfterSeconds: nil), .acked,
      ])
  }

  @Test("a routed send times out without a redial when the mediator never answers")
  func routedSendTimesOut() async throws {
    let manager = try await fixture.authenticatedManager()

    let pending = Task { try await manager.sendRouted(frames: [forward(1)]) }
    try #require(await waitUntil { socketA.sent.contains("forward-1") })
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: Self.confirmTimeout + Self.oneMillisecond)

    // The outcome is unknown to the caller, and the socket is not the send's to judge
    #expect(try await pending.value == [.timedOut])
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test("a routed send fails at once when its socket drops before the answer")
  func routedSendFailsOnADrop() async throws {
    let manager = try await fixture.authenticatedManager()
    let pending = Task { try await manager.sendRouted(frames: [forward(1)]) }
    try #require(await waitUntil { socketA.sent.contains("forward-1") })

    socketA.emit(.failed(reason: "connection reset"))

    let results = try await pending.value
    guard case .failed = try #require(results.first) else {
      Issue.record("Expected Failed but was \(results)")
      return
    }
    #expect(fixture.clock.now == .at(.zero))
  }

  @Test("a routed send writes nothing on a socket that is not authenticated")
  func routedSendUnauthenticated() async throws {
    // Given - socket A is open, its AUTH still unanswered
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)
    #expect(!manager.isConnected)

    // When
    let results = try await manager.sendRouted(frames: [forward(1), forward(2)])

    // Then - the mediator would drop the frames of a DID it has not registered yet
    #expect(results == [.notConnected, .notConnected])
    #expect(!socketA.sent.contains("forward-1"))
    #expect(try await manager.sendRouted(frames: []) == [])
  }

  @Test("a routed send whose frame the socket refuses answers it and those behind it notConnected")
  func routedSendFrameRefused() async throws {
    let manager = try await fixture.authenticatedManager()
    socketA.refuses("forward-2")

    let pending = Task {
      try await manager.sendRouted(frames: [forward(1), forward(2), forward(3)])
    }
    try #require(await waitUntil { socketA.sent.contains("forward-1") })
    fixture.deliverMediatorAck(socketA, ackedID: "ack-1")

    #expect(try await pending.value == [.acked, .notConnected, .notConnected])
    #expect(!socketA.sent.contains("forward-3"))
  }

  @Test("an unconfirmed send writes the frame and waits for nothing")
  func unconfirmedSend() async throws {
    let manager = try await fixture.authenticatedManager()

    try manager.sendRoutedUnconfirmed(forward(1))

    #expect(socketA.sent.last == "forward-1")
    #expect(manager.isConnected)
  }

  @Test("an unconfirmed send on a socket that is not authenticated throws and writes nothing")
  func unconfirmedUnauthenticated() {
    let manager = fixture.manager()

    #expect(throws: WebSocketSendError.notConnected) {
      try manager.sendRoutedUnconfirmed(forward(1))
    }
    #expect(socketA.sent.isEmpty)
  }

  @Test("no other frame lands between a batch's frames")
  func batchIsAtomic() async throws {
    // Given a batch whose first write is held inside the socket's send
    let manager = try await fixture.authenticatedManager()
    let inFirstWrite = DispatchSemaphore(value: 0)
    let releaseFirstWrite = DispatchSemaphore(value: 0)
    socketA.onSend { frame in
      guard frame == "forward-1" else { return }
      inFirstWrite.signal()
      _ = releaseFirstWrite.wait(timeout: .now() + 5)
    }
    let batch = Task {
      try await manager.sendRouted(
        frames: [forward(1), forward(2)], timeout: .seconds(1))
    }
    #expect(blockingWait(inFirstWrite, seconds: 5) == .success)

    // When a receipt is sent from another thread meanwhile
    let receiptStarted = DispatchSemaphore(value: 0)
    let receiptDone = DispatchSemaphore(value: 0)
    let receipt = forward(9)
    Thread.detachNewThread {
      receiptStarted.signal()
      try? manager.sendRoutedUnconfirmed(receipt)
      receiptDone.signal()
    }
    #expect(blockingWait(receiptStarted, seconds: 5) == .success)
    #expect(blockingWait(receiptDone, seconds: 0.01) == .timedOut)

    // Then it waits for the whole batch
    #expect(!socketA.sent.contains("forward-9"))
    releaseFirstWrite.signal()
    #expect(blockingWait(receiptDone, seconds: 5) == .success)
    #expect(socketA.sent.suffix(3) == ["forward-1", "forward-2", "forward-9"])
    batch.cancel()
  }

  // MARK: - The mediator's refusal of this build

  @Test("a NACK of update_required raises the update state, an ACK of a later probe clears it")
  func updateRequiredByNack() async throws {
    // Given - a session that names the build the mediator asks for
    let manager = try await fixture.authenticatedManager(
      session: #"{"nonce":"n-1","features":[],"min_client":\#(ManagerFixture.build)}"#)
    #expect(manager.updateRequired == nil)

    // When - the mediator refuses a forward
    let refused = Task { try await manager.sendRouted(frames: [forward(1)]) }
    try #require(await waitUntil { socketA.sent.contains("forward-1") })
    fixture.deliverMediatorNack(socketA, ids: ["ack-1"], code: .updateRequired)

    // Then
    #expect(try await refused.value == [.nacked(code: .updateRequired, retryAfterSeconds: nil)])
    #expect(manager.updateRequired != nil)

    // ...one caller per interval may probe, and the mediator's ACK of it clears the state
    #expect(!manager.claimUpdateRequiredProbe())
    fixture.wallClock.advance(by: AppConstants.Mediator.updateRequiredProbeInterval)
    #expect(manager.claimUpdateRequiredProbe())
    #expect(!manager.claimUpdateRequiredProbe())
    let probe = Task { try await manager.sendRouted(frames: [forward(2)]) }
    try #require(await waitUntil { socketA.sent.contains("forward-2") })
    fixture.deliverMediatorAck(socketA, ackedID: "ack-2")
    #expect(try await probe.value == [.acked])
    #expect(manager.updateRequired == nil)
    #expect(manager.claimUpdateRequiredProbe())
  }

  @Test("a session whose min_client is above this build raises the update state at AUTH")
  func updateRequiredBySession() async throws {
    let manager = try await fixture.authenticatedManager(
      session: #"{"nonce":"n-1","features":[],"min_client":\#(ManagerFixture.build + 1)}"#)

    #expect(manager.updateRequired == UpdateRequired(minClient: ManagerFixture.build + 1))
  }

  @Test("a session whose min_client is this build or below leaves the update state clear")
  func noUpdateRequiredBySession() async throws {
    let manager = try await fixture.authenticatedManager(
      session: #"{"nonce":"n-1","features":[],"min_client":\#(ManagerFixture.build)}"#)

    #expect(manager.updateRequired == nil)
  }

  @Test(
    "a session's recommended and latest builds set the soft update at AUTH",
    arguments: [
      (recommended: 0, latest: 0, expected: nil as SoftUpdate?),
      (recommended: 0, latest: 1, expected: SoftUpdate(isUrgent: false, build: 1)),
      (recommended: 1, latest: 1, expected: SoftUpdate(isUrgent: true, build: 1)),
    ])
  func softUpdateBySession(recommended: Int64, latest: Int64, expected: SoftUpdate?) async throws {
    let build = ManagerFixture.build
    let manager = try await fixture.authenticatedManager(
      session:
        #"{"nonce":"n-1","features":[],"recommended_client":\#(recommended == 0 ? 0 : build + recommended),"latest_client":\#(latest == 0 ? 0 : build + latest)}"#
    )

    var updates = manager.observeSoftUpdate().makeAsyncIterator()
    let soft = await updates.next()
    #expect(
      soft == expected.map { SoftUpdate(isUrgent: $0.isUrgent, build: build + $0.build) })
  }

  @Test("while an update is required the connection is redialled every release-probe interval")
  func releaseProbeRedials() async throws {
    // Given - a mediator that asks for a newer build than this one
    let manager = try await fixture.authenticatedManager(
      session: #"{"nonce":"n-1","features":[],"min_client":\#(ManagerFixture.build + 1)}"#)
    #expect(manager.updateRequired != nil)
    try await fixture.waitForSleepers(1)

    // When - the interval passes
    fixture.clock.advance(by: AppConstants.Mediator.releaseProbeInterval)

    // Then - the connection is redialled, for the AUTH ACK's current min_client
    try await fixture.waitForDials(2)
    _ = manager
  }

  // MARK: - The frame budget

  @Test("should refuse a frame over 768 KiB before it reaches the socket and keep the connection")
  func frameOverTheBudget() async throws {
    // Given
    let manager = try await fixture.authenticatedManager()
    let oversize = RoutedFrame(
      frame: String(repeating: "x", count: Self.maxFrameBytes + 1), ackId: "ack-big")

    // When
    let refused = #expect(throws: FrameTooLargeError.self) {
      try manager.sendRoutedUnconfirmed(oversize)
    }

    // Then - nothing was written, and the socket is neither closed nor redialled: the mediator
    // would have closed it, losing everything queued behind the frame
    #expect(refused?.frameBytes == Int64(Self.maxFrameBytes) + 1)
    #expect(refused?.limitBytes == Int64(Self.maxFrameBytes))
    #expect(!socketA.sent.contains(oversize.frame))
    #expect(manager.isConnected)
    fixture.clock.advance(by: .seconds(60))
    #expect(!socketA.cancelled)
    #expect(socketA.closes.isEmpty)
    #expect(fixture.connecting.dials == 1)

    // ...and the next frame goes out on the same socket
    try manager.sendRoutedUnconfirmed(forward(1))
    #expect(socketA.sent.contains("forward-1"))
  }

  @Test("should report a refused frame in one error line that carries its sizes only")
  func refusedFrameLogLine() async throws {
    // Given
    let manager = try await fixture.authenticatedManager()
    let oversize = RoutedFrame(
      frame: String(repeating: "x", count: Self.maxFrameBytes + 1), ackId: "ack-big")
    let errorsBefore = errorLines().count

    // When
    #expect(throws: FrameTooLargeError.self) { try manager.sendRoutedUnconfirmed(oversize) }

    // Then - one line, with the two sizes and nothing of the frame
    let errors = errorLines().dropFirst(errorsBefore)
    #expect(errors.count == 1, "\(errors)")
    let line = try #require(errors.first)
    #expect(line.contains("786,433") && line.contains("786,432"), "\(line)")
    #expect(!line.contains("xxxx"))
  }

  @Test("should send a frame of exactly 768 KiB")
  func frameAtTheBudget() async throws {
    let manager = try await fixture.authenticatedManager()
    let atBudget = String(repeating: "x", count: Self.maxFrameBytes)

    try manager.sendRoutedUnconfirmed(RoutedFrame(frame: atBudget, ackId: "ack-at"))

    #expect(socketA.sent.contains(atBudget))
  }

  @Test("should measure a frame in UTF-8 bytes rather than characters")
  func budgetInUTF8Bytes() async throws {
    // Given - a two-byte character, so 393 217 of them are under 786 432 characters long
    let manager = try await fixture.authenticatedManager()
    let overInBytes = String(repeating: "\u{e9}", count: Self.maxFrameBytes / 2 + 1)
    let atBudgetInBytes = String(repeating: "\u{e9}", count: Self.maxFrameBytes / 2)
    #expect(overInBytes.utf16.count < Self.maxFrameBytes)

    // When / Then
    let refused = #expect(throws: FrameTooLargeError.self) {
      try manager.sendRoutedUnconfirmed(RoutedFrame(frame: overInBytes, ackId: "ack-over"))
    }
    #expect(refused?.frameBytes == Int64(Self.maxFrameBytes) + 2)
    #expect(!socketA.sent.contains(overInBytes))

    try manager.sendRoutedUnconfirmed(RoutedFrame(frame: atBudgetInBytes, ackId: "ack-at"))
    #expect(socketA.sent.contains(atBudgetInBytes))
  }

  @Test("a routed send with a frame over the budget writes nothing")
  func routedSendOverTheBudget() async throws {
    let manager = try await fixture.authenticatedManager()
    let oversize = RoutedFrame(
      frame: String(repeating: "x", count: Self.maxFrameBytes + 1), ackId: "ack-big")

    await #expect(throws: FrameTooLargeError.self) {
      _ = try await manager.sendRouted(frames: [forward(1), oversize])
    }

    #expect(!socketA.sent.contains("forward-1"))
    #expect(!socketA.sent.contains(oversize.frame))
    #expect(manager.isConnected)
  }

  @Test("should drop a delivery ACK over the budget without writing it")
  func deliveryAckOverTheBudget() async throws {
    // Given - a delivery whose ACK packs to a frame over the budget
    let manager = try await fixture.authenticatedManager()
    let handled = Timeline()
    manager.addMessageHandler(id: "test-handler") { json in handled.record(json) }
    let deliveryFrame = fixture.stubDelivery(unpack: .zero)
    let oversizeAck = String(repeating: "x", count: Self.maxFrameBytes + 1)
    fixture.packer.answer { call in
      .packed(call.openNavia ? ManagerFixture.packedAuth : oversizeAck)
    }
    let errorsBefore = errorLines().count

    // When
    socketA.emit(.text(deliveryFrame))
    try #require(await waitUntil { errorLines().count > errorsBefore })

    // Then - the delivery was handled, its ACK never written, and the connection kept; the
    // mediator redelivers what stays unACKed
    #expect(handled.events.count == 1)
    #expect(fixture.ifOpenPacks.count == 1)
    #expect(!socketA.sent.contains(oversizeAck))
    #expect(manager.isConnected)
    #expect(errorLines().count == errorsBefore + 1, "\(errorLines())")
  }

  // MARK: - The dial loop

  @Test("should dial at once on foreground while a reconnect waits in backoff")
  func dialAtOnceOnForeground() async throws {
    // Given - socket A dropped and the reconnect is waiting out its backoff
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForSleepers(1)
    #expect(fixture.connecting.dials == 1)

    // When - the app comes back to the foreground, with no time passed
    manager.checkLiveness()

    // Then - it dials now rather than when the backoff ends
    try await fixture.waitForDials(2)
    #expect(fixture.clock.now == .at(.zero))

    // ...and the backoff that was waiting does not dial a second time
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 2)
  }

  @Test("should keep reconnecting after a reconnect attempt fails to pack")
  func reconnectAfterAFailedPack() async throws {
    // Given - the reconnect's AUTH pack fails once. A failure asked for a reconnect from inside
    // the still-active reconnect job would be dropped, and nothing scheduled again.
    let authPacks = OSAllocatedUnfairLock(initialState: 0)
    fixture.packer.answer { call in
      guard call.openNavia else { return .packed(ManagerFixture.packedProbe) }
      let attempt = authPacks.withLock { count in
        count += 1
        return count
      }
      if attempt == 2 { throw TestFailure("Navia store busy") }
      return .packed(ManagerFixture.packedAuth)
    }
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)

    // When - socket A drops, and the first reconnect (after 1 s) dials socket B, whose AUTH
    // fails to pack on its hello
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForReconnectScheduled(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    fixture.openWithHello(socketB)
    try await fixture.waitForLog("AUTH could not be packed (TestFailure)")
    #expect(fixture.connecting.dials == 2)

    // ...and the backoff (2 s) passes
    try await fixture.waitForReconnectScheduled(2)
    fixture.clock.advance(by: .milliseconds(2_001))

    // Then - the next attempt dials
    try await fixture.waitForDials(3)
    _ = manager
  }
}

/// Waits on `semaphore` for up to `seconds`, blocking the calling thread: for the tests that hold
/// a write inside the socket on another thread.
private func blockingWait(_ semaphore: DispatchSemaphore, seconds: Double) -> DispatchTimeoutResult
{
  semaphore.wait(timeout: .now() + seconds)
}
