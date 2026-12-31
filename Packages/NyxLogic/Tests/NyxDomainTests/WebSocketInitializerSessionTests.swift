import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// Pins the order in which `WebSocketInitializer` starts and ends a socket session: nyx-android's
/// `WebSocketInitializerSessionTest`.
///
/// WebSocketManager leaves a message that finds no handler unrecorded and unACKed, and it drops a
/// message whose connection `disconnect()` has retired. Both rules are only sound when every frame
/// of a live connection sees the full handler set: the handlers go in before `connect()` and come
/// out only after `disconnect()`.
///
/// Each handler is checked against the connect or disconnect call on its own, so the tests pin no
/// order among the handlers themselves. The ids registered and removed must be exactly
/// `InitializerFixture.handlerIds`, each once, so a handler added later cannot slip past the
/// ordering checks.
///
/// A `CancellationError` out of either use case must end the authentication observer rather than
/// be logged and swallowed like a failure.
///
/// Setup is completed, so the PIN alone moves the session, as Android's `isAuthenticated` flow
/// does. The authentication state is the real one (`SocketSessionFakes`), so a session opens at a
/// PIN and closes at a logout or after the app lock; the socket is the fixture's fake, whose calls
/// record the use cases' connect and disconnect in one order with the handler calls, which is
/// what Mockito's `inOrder` checks across the repository and the use cases. The last three tests
/// are iOS's: the `KeyGate` at a PIN, the close after the app lock, and `cleanup()`.
@Suite(.timeLimit(.minutes(1)))
final class WebSocketInitializerSessionTests {
  private let fixture = InitializerFixture()
  private let initializer: WebSocketInitializer

  init() {
    initializer = fixture.makeInitializer()
    fixture.fakes.authStateManager.setSetupCompletedState(true)
  }

  deinit {
    initializer.cleanup()
  }

  @Test("should register every handler before it connects")
  func registersEveryHandlerBeforeConnecting() async throws {
    // Given
    try await fixture.fakes.signIn()

    // When
    initializer.start()

    // Then
    try await waitForConnect()
    let calls = fixture.socket.calls
    let connect = try #require(calls.firstIndex(of: .connect))
    for id in InitializerFixture.handlerIds {
      let registered = try #require(
        calls.firstIndex(of: .addMessageHandler(id: id)), "\(id) was not registered")
      #expect(registered < connect, "\(id) was registered after the connect")
    }
    #expect(fixture.registeredIds.sorted() == InitializerFixture.handlerIds.sorted())
  }

  @Test("should replay the pending inbound messages after the handlers and before it connects")
  func replaysTheJournalBeforeConnecting() async throws {
    // Given
    try await fixture.fakes.signIn()

    // When
    initializer.start()

    // Then the frames an earlier session left PENDING run with the whole handler set, and before
    // the first frame of the new socket
    try await waitForConnect()
    let calls = fixture.socket.calls
    let connect = try #require(calls.firstIndex(of: .connect))
    let replay = try #require(calls.firstIndex(of: .replayInbox))
    #expect(replay < connect)
    for id in InitializerFixture.handlerIds {
      let registered = try #require(calls.firstIndex(of: .addMessageHandler(id: id)))
      #expect(registered < replay, "\(id) was registered after the replay")
    }
  }

  @Test("should disconnect before it removes any handler")
  func disconnectsBeforeRemovingHandlers() async throws {
    // Given a live session
    try await fixture.fakes.signIn()
    initializer.start()
    try await waitForConnect()

    // When the user is no longer authenticated
    try await fixture.fakes.signOut()

    // Then every handler comes out, and only after the disconnect
    try await waitForRemovals()
    let calls = fixture.socket.calls
    let disconnect = try #require(calls.firstIndex(of: .disconnect))
    for id in InitializerFixture.handlerIds {
      let removed = try #require(
        calls.firstIndex(of: .removeMessageHandler(id: id)), "\(id) was not removed")
      #expect(disconnect < removed, "\(id) was removed before the disconnect")
    }
    #expect(fixture.removedIds.sorted() == InitializerFixture.handlerIds.sorted())
  }

  @Test("should end the auth collector when connecting is cancelled")
  func connectCancellationEndsTheCollector() async throws {
    // Given a connect that is cancelled
    fixture.socket.stub { $0.connect = { throw CancellationError() } }
    try await fixture.fakes.signIn()
    initializer.start()
    try await waitForConnect()
    // The reader of the mailboxes' sessions stays with the session
    try await waitForAuthCollectorToEnd(mailboxReader: true)

    // When the user is no longer authenticated
    try await fixture.fakes.signOut()

    // Then the collector is gone: the cancellation was not swallowed as a failed connect
    #expect(fixture.socketCalls(.connect) == 1)
    #expect(fixture.socketCalls(.disconnect) == 0)
    #expect(fixture.errorLines == [])
  }

  @Test("should end the auth collector when disconnecting is cancelled")
  func disconnectCancellationEndsTheCollector() async throws {
    // Given a live session whose disconnect is cancelled
    fixture.socket.stub { $0.disconnect = { throw CancellationError() } }
    try await fixture.fakes.signIn()
    initializer.start()
    try await waitForConnect()
    try await fixture.fakes.signOut()
    try await fixture.waitFor("no disconnect") { fixture.socketCalls(.disconnect) == 1 }
    try await waitForAuthCollectorToEnd()

    // When the user signs in again
    try await fixture.fakes.signIn()

    // Then the collector is gone: the cancellation was not swallowed as a failed disconnect
    #expect(fixture.socketCalls(.connect) == 1)
    #expect(fixture.removedIds == [])
    #expect(fixture.errorLines == [])
  }

  @Test(
    "should resolve no handler and no sweep to start, or at the first unauthenticated state")
  func resolvesNothingBeforeAPin() async throws {
    // Given - the login screen: the app builds the initializer before any PIN

    // When
    initializer.start()

    // Then - the handlers and sweeps, and the repositories and database behind them, are not
    // built
    try await fixture.waitFor("no disconnect") { fixture.socketCalls(.disconnect) == 1 }
    try await waitForRemovals()
    #expect(fixture.resolved.events == [])
  }

  @Test("should resolve a handler only when a frame reaches it")
  func resolvesAHandlerAtItsFrame() async throws {
    // Given - a session, its handlers registered
    try await fixture.fakes.signIn()
    initializer.start()
    try await waitForConnect()
    #expect(fixture.registeredIds.count == InitializerFixture.handlerIds.count)
    #expect(fixture.resolvedAtFrames == [], "registering resolved a handler")

    // When - a frame reaches the chat handler
    try await deliver("{}", to: "chat_message_handler")

    // Then
    #expect(fixture.resolvedAtFrames == ["incomingChatMessageHandler"])
  }

  @Test("should resolve the attachment handlers only when a frame reaches each")
  func resolvesTheAttachmentHandlersAtTheirFrames() async throws {
    // Given - a session, its handlers registered
    try await fixture.fakes.signIn()
    initializer.start()
    try await waitForConnect()
    #expect(fixture.registeredIds.count == InitializerFixture.handlerIds.count)
    #expect(fixture.resolvedAtFrames == [], "registering resolved a handler")

    // When - a frame reaches the descriptor handler, then the fetch-status handler
    try await deliver("{}", to: "attachment_message_handler")
    try await deliver("{}", to: "fetch_status_handler")

    // Then - each was built by its own frame, and the transfer layer behind them by neither
    #expect(
      fixture.resolvedAtFrames == [
        "incomingAttachmentMessageHandler", "incomingFetchStatusHandler",
      ])
  }

  @Test("should resolve the control frame handler only when a frame reaches it")
  func resolvesTheControlFrameHandlerAtItsFrame() async throws {
    // Given - a session, its handlers registered
    try await fixture.fakes.signIn()
    initializer.start()
    try await waitForConnect()
    #expect(fixture.registeredIds.contains("control_frame_handler"))
    #expect(fixture.resolvedAtFrames == [], "registering resolved a handler")

    // When - a frame reaches the control frame handler
    try await deliver("{}", to: "control_frame_handler")

    // Then - it was built by that frame alone
    #expect(fixture.resolvedAtFrames == ["incomingControlFrameHandler"])
  }

  // MARK: - iOS: the KeyGate, the app lock and cleanup

  @Test("should connect with the KeyGate already open at a PIN")
  func connectsWithTheKeyGateOpen() async throws {
    // Given - the login screen, the gate closed; the connect reads the gate
    let gateAtConnect = StateValue<[Bool]>([])
    let keyGate = fixture.fakes.keyGate
    fixture.socket.stub { $0.connect = { gateAtConnect.value += [keyGate.isOpen] } }
    initializer.start()
    try await fixture.waitFor("no disconnect") { fixture.socketCalls(.disconnect) == 1 }
    #expect(!keyGate.isOpen)

    // When - the PIN is entered
    try await fixture.fakes.signIn()

    // Then - the AUTH the connect packs finds the gate open
    try await waitForConnect()
    #expect(gateAtConnect.value == [true])
  }

  @Test("should disconnect and then remove every handler when the session closes after the lock")
  func disconnectsAtTheCloseAfterTheLock() async throws {
    // Given a live session
    try await fixture.fakes.signIn()
    initializer.start()
    try await waitForConnect()

    // When the app lock deadline passes
    #expect(fixture.fakes.authStateManager.onLocked())

    // Then the close that follows takes the session down: the gate closes, and the initializer
    // disconnects and only then removes every handler
    try await waitForRemovals()
    let calls = fixture.socket.calls
    let disconnect = try #require(calls.firstIndex(of: .disconnect))
    for id in InitializerFixture.handlerIds {
      let removed = try #require(calls.firstIndex(of: .removeMessageHandler(id: id)))
      #expect(disconnect < removed, "\(id) was removed before the disconnect")
    }
    let sessionSocket = fixture.fakes.sessionSocket
    let keyGate = fixture.fakes.keyGate
    try await fixture.waitFor("the session's own socket stayed up") {
      sessionSocket.calls.contains(.disconnect)
    }
    #expect(!keyGate.isOpen)
  }

  @Test("should end every observer at cleanup, and start them again at the next start")
  func cleanupEndsEveryObserver() async throws {
    // Given a live session
    try await fixture.fakes.signIn()
    initializer.start()
    try await waitForConnect()
    #expect(initializer.runningJobCount == 6)

    // When
    initializer.cleanup()

    // Then
    try await fixture.waitFor("an observer outlived cleanup") { initializer.runningJobCount == 0 }
    #expect(fixture.errorLines == [])

    // And a later start runs them afresh, and connects again
    initializer.start()
    try await fixture.waitFor("no second connect") { fixture.socketCalls(.connect) == 2 }
    #expect(initializer.runningJobCount == 6)
  }

  // MARK: - Fixtures

  private func waitForConnect(sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try await fixture.waitFor("no connect", sourceLocation: sourceLocation) {
      fixture.socketCalls(.connect) >= 1
    }
  }

  private func waitForRemovals(sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try await fixture.waitFor("not every handler was removed", sourceLocation: sourceLocation) {
      fixture.removedIds.count >= InitializerFixture.handlerIds.count
    }
  }

  /// Waits until the authentication observer has ended, the four connection observers still
  /// running.
  private func waitForAuthCollectorToEnd(
    mailboxReader: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try await fixture.waitFor("the auth collector still runs", sourceLocation: sourceLocation) {
      initializer.runningJobCount == (mailboxReader ? 5 : 4)
    }
  }

  /// Hands `message` to the handler registered under `id`, as a frame of the socket would.
  private func deliver(_ message: String, to id: String) async throws {
    let handler = try #require(fixture.socket.handler(id: id), "\(id) is not registered")
    try await handler(message)
  }
}
