import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// A `WebSocketInitializer` over a fake socket, with the real authentication state, handlers,
/// sweeps and announcer of `SocketSessionFakes`, where Android's tests mock them: its
/// `startInitializer()` fixtures.
///
/// `socket` is the socket the initializer observes, registers its handlers with, and connects and
/// disconnects through its use cases; it starts not authenticated, as Android's `connected` flow
/// does. Its settle delays run on `clock`, the virtual time of Android's test scheduler. Each
/// dependency the initializer reaches through a closure records its name in `resolved` when the
/// initializer resolves it, as Android's `recorded` Lazy does.
final class InitializerFixture: Sendable {
  /// The ids of the ten message handlers, in Android's order: `HANDLER_IDS`.
  static let handlerIds = [
    "invitation_handler",
    "chat_message_handler",
    "group_message_handler",
    "whistle_message_handler",
    "delivered_receipt_handler",
    "attachment_message_handler",
    "fetch_status_handler",
    "control_frame_handler",
    "ratchet_init_handler",
  ]

  let fakes = SocketSessionFakes()
  let socket = FakeWebSocketRepository(connected: false)
  let clock = TestClock()
  let sink = RecordingLogSink()
  let resolved = Timeline()
  /// What was resolved, but for the ratchet's sessions, which the reader of the mailboxes'
  /// sessions needs from the connect on.
  var resolvedAtFrames: [String] { resolved.events.filter { $0 != "ratchetSessions" } }

  /// Builds the initializer, without starting it.
  func makeInitializer() -> WebSocketInitializer {
    let sweeps = fakes.sweeps(over: socket)
    return WebSocketInitializer(
      authStateManager: fakes.authStateManager,
      connectWebSocketUseCase: ConnectWebSocketUseCase(
        webSocketRepository: socket, log: sink.log(.websocket)),
      disconnectWebSocketUseCase: DisconnectWebSocketUseCase(
        webSocketRepository: socket, receipts: fakes.receipts, log: sink.log(.websocket)),
      webSocketRepository: socket,
      incomingInvitationHandler: recorded("incomingInvitationHandler", fakes.invitationHandler),
      incomingChatMessageHandler: recorded("incomingChatMessageHandler", fakes.chatMessageHandler),
      incomingGroupMessageHandler: recorded(
        "incomingGroupMessageHandler", fakes.groupMessageHandler),
      incomingWhistleMessageHandler: recorded(
        "incomingWhistleMessageHandler", fakes.whistleMessageHandler),
      incomingDeliveredReceiptHandler: recorded(
        "incomingDeliveredReceiptHandler", fakes.deliveredReceiptHandler),
      incomingAttachmentMessageHandler: recorded(
        "incomingAttachmentMessageHandler", fakes.attachmentMessageHandler),
      incomingFetchStatusHandler: recorded("incomingFetchStatusHandler", fakes.fetchStatusHandler),
      incomingControlFrameHandler: recorded(
        "incomingControlFrameHandler", fakes.controlFrameHandler),
      retryFailedMessagesUseCase: recorded(
        "retryFailedMessagesUseCase", sweeps.retryFailedMessages),
      retryPendingGroupFramesUseCase: recorded(
        "retryPendingGroupFramesUseCase", sweeps.retryPendingGroupFrames),
      flushControlOutboxUseCase: recorded(
        "flushControlOutboxUseCase", sweeps.flushControlOutbox),
      resumeUnconfirmedInviteAcceptsUseCase: recorded(
        "resumeUnconfirmedInviteAcceptsUseCase", sweeps.resumeUnconfirmedInviteAccepts),
      readvertiseReceiveDidsUseCase: recorded(
        "readvertiseReceiveDidsUseCase", sweeps.readvertiseReceiveDids),
      ratchetSessions: recorded("ratchetSessions", fakes.ratchetSessions),
      syncPushRegistrationUseCase: recorded(
        "syncPushRegistrationUseCase",
        SyncPushRegistrationUseCase(repository: fakes.pushRegistration)),
      whistleSession: fakes.whistleSession,
      notificationPermissionPrompter: fakes.permissionPrompter,
      clock: clock,
      log: sink.log(.websocket))
  }

  // MARK: - The connection

  /// Waits until each of the three connection observers has taken the state the socket starts in,
  /// not authenticated, and come back for the next one: the `runCurrent()` that ends Android's
  /// `startInitializer()`. Each has then handed that state to a run of its own.
  func awaitConnectionObservers(sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let socket = socket
    try await waitFor(
      "the connection observers did not read the initial state", sourceLocation: sourceLocation
    ) { socket.connectionReadersPastFirstValue == 3 }
  }

  /// Expects no settle delay to be asked for within 100 ms of real time. An observer that acts on
  /// a connection that is not authenticated asks for its delay as soon as its run for that state
  /// starts, which no fake can wait for, so the window stands in for the rest of `runCurrent()`.
  /// A delay that has parked, or that an advance has already released, is counted all the same.
  func expectNoSettleDelay(sourceLocation: SourceLocation = #_sourceLocation) async {
    let clock = clock
    #expect(
      await !waitUntil(timeout: .milliseconds(100)) { clock.sleepRequestCount > 0 },
      "\(clock.sleepRequestCount) settle delay(s) asked for", sourceLocation: sourceLocation)
  }

  /// The connection authenticates: each of the three connection observers parks on its settle
  /// delay, which a test then advances past.
  func authenticate(sourceLocation: SourceLocation = #_sourceLocation) async throws {
    socket.connected = true
    try #require(
      await clock.waitForSleepers(3), "\(clock.sleeperCount) settle delay(s) parked",
      sourceLocation: sourceLocation)
  }

  /// Expects a settle delay still parked on the clock with its deadline at `milliseconds` of
  /// virtual time, so the work behind it has not started. The clock drops a sleeper it releases
  /// before `advance` returns, so this does not race the observers an advance resumes, as an
  /// `#expect` on their work would; and as the tests authenticate at virtual zero, a delay any
  /// shorter or longer than `milliseconds` fails it.
  func expectSettleDelayParked(
    until milliseconds: Int64, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let deadlines = clock.deadlines
    #expect(
      deadlines.contains(.at(.milliseconds(milliseconds))),
      "parked deadlines: \(deadlines)", sourceLocation: sourceLocation)
  }

  /// Moves the virtual time on by `milliseconds`: Android's `advanceTimeBy`.
  func advance(_ milliseconds: Int64) {
    clock.advance(by: .milliseconds(milliseconds))
  }

  /// Waits until `condition` holds, and fails the test when it does not in time.
  func waitFor(
    _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
  ) async throws {
    try #require(await waitUntil(condition), comment, sourceLocation: sourceLocation)
  }

  // MARK: - Reading the fakes

  /// How many times the socket was asked for `call`.
  func socketCalls(_ call: FakeWebSocketRepository.Call) -> Int {
    socket.calls.filter { $0 == call }.count
  }

  /// The handler ids the socket registered, in order.
  var registeredIds: [String] {
    socket.calls.compactMap { call in
      guard case .addMessageHandler(let id) = call else { return nil }
      return id
    }
  }

  /// The handler ids the socket removed, in order.
  var removedIds: [String] {
    socket.calls.compactMap { call in
      guard case .removeMessageHandler(let id) = call else { return nil }
      return id
    }
  }

  /// How many push registration passes ran.
  var pushPasses: Int {
    fakes.pushRegistration.calls.filter { $0 == .syncOnConnection }.count
  }

  /// How many re-advertise passes ran: each one reads the pending invites' DIDs first.
  var readvertisePasses: Int {
    fakes.invites.calls.filter { $0 == .pendingInviteDids }.count
  }

  /// How many accept resumes ran.
  var acceptResumes: Int {
    fakes.invites.calls.filter { $0 == .resumeUnconfirmedAccepts }.count
  }

  /// The lines the initializer logged at the error level.
  var errorLines: [String] { sink.messages(at: .error) }

  // MARK: - Fixtures

  /// A dependency that records `name` each time the initializer resolves it.
  private func recorded<Value: Sendable>(_ name: String, _ value: Value) -> @Sendable () -> Value {
    let resolved = resolved
    return {
      resolved.record(name)
      return value
    }
  }
}
