import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// Pins the two halves of the app lock in `AuthenticationStateManager` (`docs/protocols/push.md`,
/// "What a woken app does"), the teardown order of the close, where the notification permission
/// request runs, where the push registration is taken away, and which session end takes the message
/// notifications out of Notification Center. Ported from nyx-android's
/// `AuthenticationStateManagerTest`.
///
/// - `onLocked()` marks the session locked at once and starts the `AppLockCleanup` set; the close
///   follows at once, without waiting for the cleanups.
/// - A PIN opens the session even when its caller is cancelled while the close holds the start up.
/// - The close turns `isAuthenticated` false, cancels a login's pending Navia initialise, takes the
///   mediator socket down, waits a bounded time for the inbound message in its handlers, and only
///   then closes Navia.
/// - The notification permission request runs at a PIN (login or the end of setup) and nowhere
///   before one.
/// - A logout takes the push registration away while the socket is still up; the lock leaves it.
/// - A logout takes the message notifications out of Notification Center; the lock, its cleanups
///   and its close leave them there.
/// - The attachment transfers get the PIN once Navia is open, and the lock cancels that work.
///
/// The collaborators are the real `NaviaInitializer` and use cases over the `NyxLogicTestSupport` fakes,
/// where Android mocks them: Navia's initialise and close are `FakeNaviaRepository`'s, the
/// disconnect and the inbound wait `FakeWebSocketRepository`'s. The fakes' stubs write to a
/// timeline, which is what Mockito's `inOrder` checks across mocks. The PIN, setup and logout
/// entry points and the jobs they launch run on the main actor, as the suite does, so a job the
/// manager launches runs only once the test suspends; "settled" is every such job finished, what
/// `advanceUntilIdle()` waits for. The bound of the inbound wait runs on a `TestClock`.
///
/// Eleven Android tests have no iOS counterpart: the nine about `EngagedCallHook` (the default
/// hook, and the close an engaged call defers), since the app has no calls and the close always
/// follows the lock at once; "should still end the session at logout when the push removal
/// throws", since `PushRegistrationRepository.removeRegistration()` does not throw; and "should
/// still close Navia when the database close throws", since `DatabaseLock.closeForLock()` does not
/// throw (a failing close is `NyxDatabase`'s to log, and `NyxDatabaseLockTests` closes the database
/// and Navia after a failing disconnect). Four are adapted to the close that is never deferred, and
/// two to the cleanup's second half (`finishAfterLock()`), where Android's cleanup suspends;
/// `docs/parity.md` names them.
///
/// The database (`DatabaseLock`) is `RecordingDatabaseLock`'s: the PIN's session start opens it
/// and the close closes it, between the inbound wait and Navia. The unlock and zeroing cases, where
/// Android's keys are `testKeys()` and the gate loads them at the PIN, are under "The database, the
/// unlock and the keys".
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class AuthenticationStateManagerTests {
  let naviaRepository = FakeNaviaRepository()
  let naviaInitializer: NaviaInitializer
  let webSocketRepository = FakeWebSocketRepository()
  let disconnectWebSocketUseCase: DisconnectWebSocketUseCase
  let pushRepository = FakePushRegistrationRepository()
  let access = FakeNotificationAccessRepository()
  let setting = FakePushAllowance()
  let prompter = RecordingNotificationPermissionPrompter()
  let clearer = RecordingIncomingNotificationsClearer()
  let cleanup = RecordingAppLockCleanup()
  let attachmentTransfers = FakeAttachmentTransferRepository()
  let keyGate = KeyGate(log: RecordingLogSink().log(.keys))
  let databaseLock = RecordingDatabaseLock()
  let ticket = FakeSessionTicket()
  let clock = TestClock()
  let sink = RecordingLogSink()
  let timeline = Timeline()

  lazy var manager = makeManager()

  init() {
    naviaInitializer = NaviaInitializer(
      naviaRepository: naviaRepository, log: RecordingLogSink().log(.navia))
    disconnectWebSocketUseCase = DisconnectWebSocketUseCase(
      webSocketRepository: webSocketRepository, receipts: RecordingDeliveredReceiptQueue(),
      log: RecordingLogSink().log(.websocket))

    // Android's setUp: the request needs no dialog, the disconnect and the initialise succeed
    access.requestNeeded = false
    let timeline = timeline
    webSocketRepository.stub {
      $0.disconnect = { timeline.record("disconnect") }
      $0.awaitInboundIdle = { timeline.record("inbound idle") }
    }
    naviaRepository.stub { $0.close = { timeline.record("navia cleanup") } }
    databaseLock.stub {
      $0.openForSession = { timeline.record("database open") }
      $0.closeForLock = { timeline.record("database close") }
    }
    pushRepository.stub { $0.removeRegistration = { timeline.record("push removal") } }
    attachmentTransfers.stub { $0.stopAtLogout = { timeline.record("stop transfers") } }
    clearer.onClear { _ in timeline.record("clear notifications") }
    cleanup.stub { $0.onLocked = { timeline.record("cleanup") } }
  }

  // MARK: - The close's teardown order

  @Test("should disconnect the socket before it closes Navia when the app locks")
  func disconnectsBeforeNaviaAtTheLock() async throws {
    try await signIn()

    manager.onLocked()
    await settle()

    #expect(events(["disconnect", "navia cleanup"]) == ["disconnect", "navia cleanup"])
  }

  @Test("should clear isAuthenticated before it disconnects when the app locks")
  func clearsAuthenticatedBeforeTheDisconnectAtTheLock() async throws {
    try await signIn()
    let authenticatedAtDisconnect = recordAuthenticatedAtDisconnect()

    manager.onLocked()
    await settle()

    // The disconnect ran, and ran after the flag had turned false
    #expect(authenticatedAtDisconnect.value == [false])
    #expect(!manager.isAuthenticated)
  }

  @Test("should still close Navia at the lock when the disconnect fails")
  func closesNaviaWhenTheDisconnectFails() async throws {
    try await signIn()
    let timeline = timeline
    webSocketRepository.stub {
      $0.disconnect = {
        timeline.record("disconnect")
        throw TestFailure("Failed to disconnect")
      }
    }

    manager.onLocked()
    await settle()

    // The failed disconnect was attempted first, and the database and Navia were closed all the
    // same, in the order of a close that did not fail
    #expect(
      events(["disconnect", "database close", "navia cleanup"])
        == ["disconnect", "database close", "navia cleanup"])
    #expect(!manager.isAuthenticated)
    #expect(!keyGate.isOpen)
  }

  @Test(
    "should close the socket and Navia, and nothing else, when the session closes after a lock")
  func closesOnlyTheSocketAndNavia() async throws {
    try await signIn()

    manager.onLocked()
    await settle()

    // The close asks nothing else of the socket or Navia, and closes the database once
    // (onSessionClosed's doc comment records why, against R7)
    #expect(databaseLock.calls.filter { $0 == .closeForLock }.count == 1)
    #expect(webSocketRepository.calls == [.disconnect, .awaitInboundIdle])
    #expect(naviaRepository.calls == [.initialize, .close])
  }

  @Test(
    "should wait for the inbound handlers after the disconnect and before it closes Navia, at the lock and at logout"
  )
  func waitsForTheInboundHandlersAtEachEnd() async throws {
    for end in ["lock", "logout"] {
      try await signIn()
      let start = timeline.events.count

      if end == "lock" { manager.onLocked() } else { try await manager.onLogout() }
      await settle()

      let teardown = timeline.events.dropFirst(start).filter {
        ["disconnect", "inbound idle", "navia cleanup"].contains($0)
      }
      #expect(teardown == ["disconnect", "inbound idle", "navia cleanup"], "at the \(end)")
    }
  }

  @Test("should close Navia only once the inbound message in the handlers has finished")
  func closesNaviaOnceTheHandlersFinish() async throws {
    // Given - a message is in its handlers when the session closes
    try await signIn()
    let handlersDone = TestGate()
    webSocketRepository.stub { $0.awaitInboundIdle = { try await handlersDone.wait() } }

    manager.onLocked()
    #expect(await waitUntil { webSocketRepository.calls.contains(.awaitInboundIdle) })

    // Then - the socket is down and the gate shut, and Navia stays open for the handler
    #expect(webSocketRepository.calls.contains(.disconnect))
    #expect(!keyGate.isOpen)
    #expect(!naviaRepository.calls.contains(.close))

    // When - the handlers return
    handlersDone.open()
    await settle()

    #expect(naviaRepository.calls.contains(.close))
    #expect(!sink.messages(at: .warning).contains { $0.hasPrefix("Inbound message handlers") })
  }

  @Test(
    "should close Navia at the bound when the inbound handlers are still running, with a warning")
  func closesNaviaAtTheBound() async throws {
    // Given - a handler that never returns
    try await signIn()
    webSocketRepository.stub { $0.awaitInboundIdle = { try await awaitCancellation() } }

    // When - the session closes, and the bound runs all but out
    manager.onLocked()
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: AppConstants.WebSocket.sessionCloseInboundWait - .milliseconds(1))
    await letQueuedWorkRun()

    // Then - Navia is still open
    #expect(!naviaRepository.calls.contains(.close))

    // When - the bound passes
    clock.advance(by: .milliseconds(2))
    await settle()

    // Then - Navia is closed without the handler, and the log says so in a fixed line
    #expect(naviaRepository.calls.contains(.close))
    #expect(
      sink.messages(at: .warning).contains(
        "Inbound message handlers still running - Navia closes without them"))
    #expect(!manager.isAuthenticated)
  }

  @Test("should still close Navia when the wait for the inbound handlers fails")
  func closesNaviaWhenTheWaitFails() async throws {
    try await signIn()
    webSocketRepository.stub { $0.awaitInboundIdle = { throw TestFailure("graph") } }

    manager.onLocked()
    await settle()

    // Navia is closed all the same, and the failure is logged by its type
    #expect(naviaRepository.calls.contains(.close))
    #expect(
      sink.messages(at: .warning).contains(
        "Wait for the inbound message handlers failed: TestFailure"))
  }

  @Test(
    "should let the inbound handlers finish before it closes Navia even when the logout's caller is cancelled during the wait"
  )
  func inboundWaitOutlivesTheLogoutsCaller() async throws {
    // Given - a message in its handlers, and a logout whose caller goes away while it waits
    try await signIn()
    let handlersDone = TestGate()
    webSocketRepository.stub { $0.awaitInboundIdle = { try await handlersDone.wait() } }
    let manager = manager
    let logout = Task { try await manager.onLogout() }
    #expect(await waitUntil { webSocketRepository.calls.contains(.awaitInboundIdle) })

    // When
    logout.cancel()
    await letQueuedWorkRun()

    // Then - the cancellation did not cut the wait short: Navia stays open for the handler
    #expect(!naviaRepository.calls.contains(.close))

    // When - the handlers return
    handlersDone.open()
    _ = await logout.result

    // Then - Navia is closed
    #expect(naviaRepository.calls.contains(.close))
    #expect(!manager.isAuthenticated)
  }

  @Test("onLogout disconnects the socket before it closes Navia")
  func logoutDisconnectsBeforeNavia() async throws {
    try await signIn()

    try await manager.onLogout()

    #expect(events(["disconnect", "navia cleanup"]) == ["disconnect", "navia cleanup"])
    #expect(!manager.isAuthenticated)
  }

  @Test("should clear isAuthenticated before it disconnects when the user logs out")
  func clearsAuthenticatedBeforeTheDisconnectAtLogout() async throws {
    try await signIn()
    let authenticatedAtDisconnect = recordAuthenticatedAtDisconnect()

    try await manager.onLogout()

    #expect(authenticatedAtDisconnect.value == [false])
    #expect(!manager.isAuthenticated)
  }

  @Test("should not build the disconnect use case until a session ends")
  func buildsTheDisconnectAtTheEnd() async throws {
    // Given - a manager whose use case is counted each time it is resolved: the app builds this
    // manager before the database is open, and the use case reaches the socket
    let resolved = StateValue(0)
    let disconnectWebSocketUseCase = disconnectWebSocketUseCase
    let lazyManager = makeManager(disconnect: {
      resolved.value += 1
      return disconnectWebSocketUseCase
    })

    // When the session starts
    lazyManager.setSetupCompletedState(true)
    try await login(lazyManager)
    await settle(lazyManager)

    // Then nothing has built the use case yet
    #expect(resolved.value == 0)

    // And the lock is what builds it
    lazyManager.onLocked()
    await settle(lazyManager)
    #expect(resolved.value == 1)
    #expect(webSocketRepository.calls.contains(.disconnect))
  }

  @Test("should not open Navia after the lock when the login's initialise had not started yet")
  func noInitialiseAfterTheLock() async throws {
    // Given - a login launched the Navia initialise, and the lock lands before that job runs
    manager.setSetupCompletedState(true)
    try await login(manager)

    // When
    manager.onLocked()
    await settle()

    // Then - Navia was closed, and the pending initialise never ran to reopen it
    #expect(naviaRepository.calls == [.close])
  }

  @Test("should not open Navia after logout when the login's initialise had not started yet")
  func noInitialiseAfterTheLogout() async throws {
    // Given - a login launched the Navia initialise, and the logout lands before that job runs
    manager.setSetupCompletedState(true)
    try await login(manager)

    // When
    try await manager.onLogout()
    await settle()

    // Then - Navia was closed, and the pending initialise never ran to reopen it. The transfers'
    // stop let the main actor go before the session ended, so this pins the cancel as the logout
    // starts (`docs/parity.md`)
    #expect(naviaRepository.calls == [.close])
  }

  @Test("should cancel the login's running Navia initialise when the app locks")
  func cancelsTheRunningInitialise() async throws {
    // Given - the login's initialise is running and has not finished
    manager.setSetupCompletedState(true)
    let initialiseCancelled = StateValue(false)
    naviaRepository.stub {
      $0.initialize = {
        do {
          try await awaitCancellation()
        } catch {
          initialiseCancelled.value = true
          throw error
        }
      }
    }
    try await login(manager)
    #expect(await waitUntil { naviaRepository.calls.contains(.initialize) })

    // When
    manager.onLocked()
    await settle()

    // Then
    #expect(initialiseCancelled.value)
    #expect(naviaRepository.calls.contains(.close))
  }

  @Test("should not report a cancelled Navia initialise as a failure")
  func cancelledInitialiseIsQuiet() async throws {
    // Given - the initialise is cancelled
    manager.setSetupCompletedState(true)
    naviaRepository.stub { $0.initialize = { throw CancellationError() } }

    // When
    try await login(manager)
    await settle()

    // Then - the cancellation propagated instead of being logged as an initialise error
    #expect(naviaRepository.calls == [.initialize])
    expectNoErrorLogs()
  }
}
