import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// `WebSocketRepositoryImpl.awaitConnected`, the bounded wait the send paths make for an
/// authenticated socket before they give up, and the sends it hands to the manager: ported from
/// nyx-android's `WebSocketRepositoryImplTest`.
///
/// The wait rides on `isConnected` itself, so these tests drive that state directly on a fake
/// manager and let a `TestClock` stand in for the reconnect window. The last test runs the
/// repository over a real `WebSocketManager` that never connected.
@Suite(.timeLimit(.minutes(1)))
struct WebSocketRepositoryImplTests {
  static let waitMs: Int64 = 10_000
  static let reauthMs: Int64 = 500
  static let frame = RoutedFrame(frame: "frame", ackId: "ack-1")

  let webSocketManager = FakeWebSocketManager()
  let clock = TestClock()
  let sink = RecordingLogSink()

  private var repository: WebSocketRepositoryImpl {
    WebSocketRepositoryImpl(
      webSocketManager: webSocketManager, clock: clock, log: sink.log(.websocket))
  }

  @Test("should return true at once when the socket is already authenticated")
  func trueAtOnceWhenAuthenticated() async throws {
    // Given
    webSocketManager.connected = true

    // When
    let connected = try await repository.awaitConnected(timeoutMs: Self.waitMs)

    // Then no time passed: an authenticated socket costs a send nothing
    #expect(connected)
    #expect(clock.now.offset == .zero)
    #expect(clock.sleeperCount == 0)
  }

  @Test("should return true as soon as the socket authenticates within the wait")
  func trueOnceAuthenticatedWithinTheWait() async throws {
    // Given a send that starts inside the reconnect window
    let repository = repository
    let finished = OSAllocatedUnfairLock(initialState: false)
    let waiting = Task {
      let connected = try await repository.awaitConnected(timeoutMs: Self.waitMs)
      finished.withLock { $0 = true }
      return connected
    }
    try #require(await clock.waitForSleepers(1))
    #expect(!finished.withLock { $0 })

    // When the mediator ACKs the new AUTH half a second later
    clock.advance(by: .milliseconds(Self.reauthMs))
    webSocketManager.connected = true

    // Then the wait ends on that change, not at the end of its budget
    #expect(try await waiting.value)
    #expect(clock.now.offset == .milliseconds(Self.reauthMs))
  }

  @Test("should return false once the wait runs out")
  func falseOnceTheWaitRunsOut() async throws {
    // When the socket never authenticates
    let repository = repository
    let waiting = Task { try await repository.awaitConnected(timeoutMs: Self.waitMs) }
    try #require(await clock.waitForSleepers(1))
    clock.advance(by: .milliseconds(Self.waitMs))

    // Then the caller hears false after exactly the budget
    #expect(try await !waiting.value)
    #expect(clock.now.offset == .milliseconds(Self.waitMs))
  }

  @Test("should not report a socket that authenticates only after the wait ran out")
  func lateSocketDoesNotCount() async throws {
    // Given
    let repository = repository
    let waiting = Task { try await repository.awaitConnected(timeoutMs: Self.waitMs) }
    try #require(await clock.waitForSleepers(1))

    // When the budget passes before the socket comes back
    clock.advance(by: .milliseconds(Self.waitMs + 1))
    let answer = try await waiting.value
    webSocketManager.connected = true

    // Then the send already failed; a late socket does not change that answer
    #expect(!answer)
  }

  @Test("should check once without waiting when the budget is zero")
  func zeroBudgetChecksOnce() async throws {
    // When
    let connected = try await repository.awaitConnected(timeoutMs: 0)

    // Then
    #expect(!connected)
    #expect(clock.now.offset == .zero)
    #expect(clock.sleeperCount == 0)
  }

  @Test("should rethrow the cancellation of the caller instead of reporting false")
  func rethrowsCancellation() async throws {
    // Given a send waiting for the socket
    let repository = repository
    let waiting = Task { try await repository.awaitConnected(timeoutMs: Self.waitMs) }
    try #require(await clock.waitForSleepers(1))

    // When the caller is cancelled, as a closed chat cancels its send
    waiting.cancel()

    // Then the cancellation propagates and the wait is not turned into a "not connected"
    await #expect(throws: CancellationError.self) { try await waiting.value }
    #expect(clock.now.offset == .zero)
  }

  @Test("should hand a confirmed send and its budget to the manager")
  func confirmedSendGoesToTheManager() async throws {
    // Given
    webSocketManager.routedAnswer = [.acked]

    // When
    let result = try await repository.sendRoutedAndConfirm(Self.frame, timeoutMs: Self.waitMs)

    // Then
    #expect(result == .acked)
    #expect(
      webSocketManager.calls == [
        .sendRouted(frames: [Self.frame], timeout: .milliseconds(Self.waitMs))
      ])
  }

  @Test("should return from a send the mediator ACKed, and throw for every other answer")
  func sendRoutedReadsTheAnswer() async throws {
    let repository = repository

    webSocketManager.routedAnswer = [.acked]
    try await repository.sendRouted(Self.frame)

    webSocketManager.routedAnswer = [.nacked(code: .rateLimited, retryAfterSeconds: 9)]
    await #expect(throws: MediatorNackedError(code: .rateLimited, retryAfterSeconds: 9)) {
      try await repository.sendRouted(Self.frame)
    }
    webSocketManager.routedAnswer = [.timedOut]
    await #expect(throws: SendUnconfirmedError.self) {
      try await repository.sendRouted(Self.frame)
    }
    webSocketManager.routedAnswer = [.notConnected]
    await #expect(throws: WebSocketSendError.notConnected) {
      try await repository.sendRouted(Self.frame)
    }
  }

  @Test(
    "should hand the mediator's refusal of this build, the clock's and the dial's state on as they are"
  )
  func updateAndClockStatesPassThrough() async throws {
    let repository = repository
    webSocketManager.updateRequired = UpdateRequired(minClient: 77)
    webSocketManager.clockFault = true

    #expect(repository.updateRequired == UpdateRequired(minClient: 77))
    #expect(repository.clockFault)
    var updates = repository.observeUpdateRequired().makeAsyncIterator()
    #expect(await updates.next() == UpdateRequired(minClient: 77))
    var faults = repository.observeClockFault().makeAsyncIterator()
    #expect(await faults.next() == true)
    webSocketManager.isDialling = true
    var dialling = repository.observeIsDialling().makeAsyncIterator()
    #expect(await dialling.next() == true)
    #expect(repository.claimUpdateRequiredProbe())
    #expect(webSocketManager.calls == [.claimUpdateRequiredProbe])
  }

  // MARK: Not on Android

  @Test("should log the wait and its end by the budget only")
  func logsTheWait() async throws {
    _ = try await repository.awaitConnected(timeoutMs: 0)

    #expect(
      sink.messages(at: .debug) == [
        "Socket not authenticated yet - waiting up to 0ms before sending"
      ])
    #expect(sink.messages(at: .warning) == ["Socket still not authenticated after 0ms"])
  }

  @Test("should hand every other call to the manager as it is")
  func delegatesTheRest() async throws {
    let repository = repository

    try await repository.connect()
    try await repository.disconnect()
    try await repository.awaitInboundIdle()
    try await repository.sendRoutedUnconfirmed(Self.frame)
    repository.addMessageHandler(id: "chat") { _ in }
    repository.removeMessageHandler(id: "chat")

    #expect(
      webSocketManager.calls == [
        .connect, .disconnect, .awaitInboundIdle, .sendRoutedUnconfirmed(Self.frame),
        .addMessageHandler(id: "chat"), .removeMessageHandler(id: "chat"),
      ])
  }

  @Test("should report a real manager that never connected as not connected")
  func realManagerNeverConnected() async throws {
    let database = try TestDatabase()
    let endpoint = try #require(
      MediatorEndpoint(webSocketURL: "wss://mediator.example.org/ws", mediatorDID: "did:peer:2.m"))
    let manager = WebSocketManager(
      dialer: ClearnetMediatorDialer(connecting: IdleConnecting(), url: endpoint.webSocketURL),
      routeStore: MediatorRouteStore.chosen(),
      powSolver: FakePowSolver(),
      endpoint: endpoint,
      packer: ClosedFramePacker(), navia: ClosedSocketNavia(),
      readSocketDID: { nil }, saveSocketDID: { _ in },
      mediatorDidRepository: FakeMediatorDidRepository(),
      inboxJournal: { InboxJournalRecorder(store: database.inboxJournal, maxAttempts: 5) },
      ackTracker: AckTracker(), controlCorrelator: ControlCorrelator(),
      lockDeadlineCheck: FakeLockDeadlineCheck(), keyGate: KeyGate(), isInForeground: { true },
      deviceEpoch: FakeDeviceEpoch(), supersededState: FakeSuperseded(), buildNumber: 1,
      closedRefusal: NoClosedRefusal(), closedDestination: { _ in })
    let repository = WebSocketRepositoryImpl(webSocketManager: manager)

    #expect(!repository.isConnected)
    var states = repository.observeIsConnected().makeAsyncIterator()
    #expect(await states.next() == false)
    #expect(try await !repository.awaitConnected(timeoutMs: 0))
    await #expect(throws: WebSocketSendError.notConnected) {
      try await repository.sendRoutedUnconfirmed(Self.frame)
    }
    #expect(
      try await repository.sendRoutedAndConfirm(Self.frame, timeoutMs: 1_000) == .notConnected)
  }
}

/// A `WebSocketManaging` whose connection state the test sets and whose sends answer as it
/// scripts them, recording every call.
final class FakeWebSocketManager: WebSocketManaging {
  let queueProgress = QueueProgress()
  enum Call: Equatable, Sendable {
    case connect
    case disconnect
    case awaitInboundIdle
    case claimUpdateRequiredProbe
    case sendRoutedUnconfirmed(RoutedFrame)
    case sendRouted(frames: [RoutedFrame], timeout: Duration)
    case addMessageHandler(id: String)
    case removeMessageHandler(id: String)
    case replayInbox
  }

  private let connection = StateValue(false)
  private let updateState = StateValue<UpdateRequired?>(nil)
  private let softUpdateState = StateValue<SoftUpdate?>(nil)
  private let clockState = StateValue(false)
  private let diallingState = StateValue(false)
  private let state = OSAllocatedUnfairLock(
    initialState: (calls: [Call](), routedAnswer: [AckResult]()))

  var calls: [Call] { state.withLock { $0.calls } }

  /// What `isConnected` answers, and what `observeIsConnected()` streams.
  var connected: Bool {
    get { connection.value }
    set { connection.value = newValue }
  }

  /// What `updateRequired` answers, and what `observeUpdateRequired()` streams.
  var updateRequired: UpdateRequired? {
    get { updateState.value }
    set { updateState.value = newValue }
  }

  /// What `observeIsDialling()` streams.
  var isDialling: Bool {
    get { diallingState.value }
    set { diallingState.value = newValue }
  }

  /// What `clockFault` answers, and what `observeClockFault()` streams.
  var clockFault: Bool {
    get { clockState.value }
    set { clockState.value = newValue }
  }

  /// What `sendRouted` answers, frame by frame; `notConnected` for a frame it has no answer for.
  var routedAnswer: [AckResult] {
    get { state.withLock { $0.routedAnswer } }
    set { state.withLock { $0.routedAnswer = newValue } }
  }

  private func record(_ call: Call) {
    state.withLock { $0.calls.append(call) }
  }

  var isConnected: Bool { connection.value }

  func observeIsConnected() -> AsyncStream<Bool> { connection.observe() }

  func observeUpdateRequired() -> AsyncStream<UpdateRequired?> { updateState.observe() }

  func observeSoftUpdate() -> AsyncStream<SoftUpdate?> { softUpdateState.observe() }

  func observeClockFault() -> AsyncStream<Bool> { clockState.observe() }

  func observeIsDialling() -> AsyncStream<Bool> { diallingState.observe() }

  func claimUpdateRequiredProbe() -> Bool {
    record(.claimUpdateRequiredProbe)
    return true
  }

  func connect() { record(.connect) }

  func disconnect() { record(.disconnect) }

  func awaitInboundIdle() async throws { record(.awaitInboundIdle) }

  func sendRoutedUnconfirmed(_ frame: RoutedFrame) throws {
    record(.sendRoutedUnconfirmed(frame))
  }

  func sendRouted(frames: [RoutedFrame], timeout: Duration) async throws
    -> [AckResult]
  {
    record(.sendRouted(frames: frames, timeout: timeout))
    let answers = routedAnswer
    return frames.indices.map { $0 < answers.count ? answers[$0] : .notConnected }
  }

  func addMessageHandler(id: String, _ handler: @escaping WebSocketManager.MessageHandler) {
    record(.addMessageHandler(id: id))
  }

  func removeMessageHandler(id: String) { record(.removeMessageHandler(id: id)) }

  func replayInbox() async { record(.replayInbox) }
}

/// A `WebSocketConnecting` whose sockets never open, for a manager that is not dialled.
struct IdleConnecting: WebSocketConnecting {
  func connect(to url: URL) -> any WebSocketTransport { IdleTransport() }
}

/// A `WebSocketTransport` that never opens and takes no frame.
final class IdleTransport: WebSocketTransport {
  let events = AsyncStream<WebSocketEvent> { _ in }
  func send(_ text: String) -> Bool { false }
  func close(code: Int, reason: String?) {}
  func cancel() {}
}

/// A `MediatorFramePacking` whose Navia is closed.
private struct ClosedFramePacker: MediatorFramePacking {
  func packDirect(_ plaintext: String, from: String, to: String, openNavia: Bool) async throws
    -> MediatorPack
  {
    .naviaClosed
  }
}

/// A `MediatorSocketNavia` whose Navia is closed.
private struct ClosedSocketNavia: MediatorSocketNavia {
  func generateDid(uri: String, routingKeys: [String]) async throws -> String {
    throw TestFailure("Navia is closed")
  }

  func unpackIfOpen(_ packedMessage: String) async throws -> MediatorUnpack { .naviaClosed }

  func whistleVerdictIfOpen(_ did: String) async throws -> WhistleDidVerdict { .naviaClosed }

  func getIfOpen(category: String, key: String) async throws -> String {
    throw TestFailure("Navia is closed")
  }
}
