import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// The tests of `AuthenticationStateManagerTests` on the key gate; the database, the unlock and the keys; the wait for the close of a lock; not on Android; fixtures.
extension AuthenticationStateManagerTests {
  // MARK: - The key gate

  @Test("should keep the key gate closed until a PIN")
  func gateClosedUntilAPin() async {
    // Given - a returning user at the login screen
    #expect(!keyGate.isOpen, "after construction")

    manager.setSetupCompletedState(true)
    await settle()

    #expect(!keyGate.isOpen, "after the setup state is restored")
    #expect(keyGate.refusalCount() == 0)
  }

  @Test("should open the key gate at the login PIN before the session turns authenticated")
  func gateOpensBeforeTheLoginFlip() async throws {
    manager.setSetupCompletedState(true)
    let gateAtFlip = recordGateWhenAuthenticated()

    try await login(manager)
    await settle()

    // Then - the socket's starter dials on this flip and packs AUTH with a lazy Navia open
    #expect(gateAtFlip.value == [true])
  }

  @Test("should open the key gate at the end of setup before the session turns authenticated")
  func gateOpensBeforeTheSetupFlip() async throws {
    let gateAtFlip = recordGateWhenAuthenticated()

    try await completeSetup(manager)
    await settle()

    #expect(gateAtFlip.value == [true])
    #expect(keyGate.isOpen)
  }

  @Test(
    "should close the key gate at the session close before the socket goes down and Navia is closed"
  )
  func gateClosesBeforeTheTeardownAtTheLock() async throws {
    try await signIn()
    let gateAtTeardown = recordGateAtTeardown()

    manager.onLocked()
    await settle()

    // Then - a handler or dial still running after this point cannot open Navia again
    #expect(gateAtTeardown.events == ["disconnect: closed", "navia cleanup: closed"])
  }

  @Test("should close the key gate at logout before the socket goes down and Navia is closed")
  func gateClosesBeforeTheTeardownAtLogout() async throws {
    try await signIn()
    let gateAtTeardown = recordGateAtTeardown()

    try await manager.onLogout()
    await settle()

    #expect(gateAtTeardown.events == ["disconnect: closed", "navia cleanup: closed"])
    #expect(!keyGate.isOpen)
  }

  @Test("should open the key gate again at the PIN after a lock")
  func gateOpensAgainAtThePin() async throws {
    // Given - a session that was locked and closed
    try await signIn()
    manager.onLocked()
    await settle()
    #expect(!keyGate.isOpen)

    try await login(manager)
    await settle()

    #expect(keyGate.isOpen)
  }

  // MARK: - The database, the unlock and the keys

  @Test(
    "should close the database after the inbound handlers and before Navia on a lock and on a logout",
    arguments: ["lock", "logout"])
  func closesTheDatabaseBetweenTheHandlersAndNavia(end: String) async throws {
    // Given
    try await signIn()

    // When
    if end == "lock" { manager.onLocked() } else { try await manager.onLogout() }
    await settle()

    // Then
    #expect(
      events(["inbound idle", "database close", "navia cleanup"])
        == ["inbound idle", "database close", "navia cleanup"])
    #expect(databaseLock.calls.filter { $0 == .closeForLock }.count == 1)
  }

  @Test("should not close the database while a message's handlers are still running")
  func databaseWaitsForTheHandlers() async throws {
    // Given
    try await signIn()
    let handlersDone = TestGate()
    let timeline = timeline
    webSocketRepository.stub {
      $0.awaitInboundIdle = {
        try? await handlersDone.wait()
        timeline.record("inbound idle")
      }
    }

    // When
    manager.onLocked()
    await letQueuedWorkRun()

    // Then
    #expect(!databaseLock.calls.contains(.closeForLock))
    handlersDone.open()
    await settle()
    #expect(databaseLock.calls.contains(.closeForLock))
    #expect(events(["inbound idle", "database close"]) == ["inbound idle", "database close"])
  }

  @Test("should close the database with the key gate already closed, so no handler can reopen it")
  func databaseClosesBehindTheGate() async throws {
    try await signIn()
    let keyGate = keyGate
    let seen = Timeline()
    databaseLock.stub {
      $0.closeForLock = { seen.record(keyGate.isOpen ? "database: open gate" : "database: closed") }
    }

    manager.onLocked()
    await settle()

    #expect(seen.events == ["database: closed"])
  }

  @Test("should open the database at the login PIN before the session turns authenticated")
  func databaseOpensBeforeTheLoginFlip() async throws {
    manager.setSetupCompletedState(true)
    let databaseAtFlip = recordDatabaseWhenAuthenticated()

    try await login(manager)
    await settle()

    #expect(databaseAtFlip.value == [true])
    #expect(databaseLock.calls.filter { $0 == .openForSession }.count == 1)
  }

  @Test("should open the database at the end of setup before the session turns authenticated")
  func databaseOpensBeforeTheSetupFlip() async throws {
    let databaseAtFlip = recordDatabaseWhenAuthenticated()

    try await completeSetup(manager)
    await settle()

    #expect(databaseAtFlip.value == [true])
  }

  @Test("should not start the session, and close the gate, when the database cannot be opened")
  func failedDatabaseOpenEndsTheStart() async throws {
    // Given
    manager.setSetupCompletedState(true)
    databaseLock.stub { $0.openForSession = { throw TestFailure("sqlcipher") } }
    let keys = UnwrappedKeys.testKeys()
    keyGate.load(keys)

    // When / Then - the start throws what the open threw
    await #expect(throws: TestFailure("sqlcipher")) { try await manager.onLoginSuccess() }
    await settle()

    // And nothing of the session is left: not authenticated, the gate closed, the keys wiped
    #expect(!manager.isAuthenticated)
    #expect(!keyGate.isOpen)
    #expect(keys.isZero)
    #expect(naviaRepository.calls.isEmpty)
  }

  @Test("should not let a lock's close zero the keys of a PIN that is being unlocked")
  func closeDoesNotZeroTheKeysOfAnUnlock() async throws {
    // Given - a session that locked, its close still closing Navia
    try await signIn()
    let naviaClosing = TestGate()
    naviaRepository.stub { $0.close = { try? await naviaClosing.wait() } }
    manager.onLocked()
    #expect(await waitUntil { naviaRepository.calls.contains(.close) })

    // When - the PIN is checked meanwhile, which loads the keys once it runs
    let keyGate = keyGate
    let unlocked = StateValue(false)
    let manager = manager
    let login = Task {
      try await manager.unlockAndStartSession(
        unlock: {
          keyGate.load(.testKeys())
          unlocked.value = true
          return true
        },
        opened: { $0 })
    }
    await letQueuedWorkRun()
    #expect(!unlocked.value, "the unlock waits for the close, which holds the session lock")
    naviaClosing.open()
    #expect(try await login.value)
    await settle()

    // Then - the close came first, and the unlock then found a closed session to open
    #expect(manager.isAuthenticated)
    #expect(!manager.isLocked)
    #expect(keyGate.isOpen)
    let passphrase = try keyGate.dbPassphrase()
    #expect(passphrase.withUnsafeBytes { Array($0) } == [UInt8](repeating: 0x42, count: 32))
    #expect(naviaRepository.calls.filter { $0 == .close }.count == 1)
    #expect(databaseLock.calls.filter { $0 == .closeForLock }.count == 1)
  }

  @Test(
    "an unlock nobody waits for leaves a session a call holds past the lock locked, with its keys")
  func unwantedUnlockOfAHeldSession() async throws {
    try await signIn()
    let hold = BackupWorkHold()
    hold.acquire()
    manager.onLocked(closeAfter: hold)
    await letQueuedWorkRun()

    let keyGate = keyGate
    _ = try await manager.unlockAndStartSession(
      unlock: {
        keyGate.load(.testKeys())
        return true
      },
      opened: { $0 }, wanted: { false })

    #expect(manager.isLocked)
    #expect(manager.isAuthenticated)
    #expect(keyGate.isOpen)
    hold.release()
    await settle()
    #expect(!keyGate.isOpen)
  }

  @Test("should close after a failed unlock once the unlock gives up the session")
  func failedUnlockLeavesTheClosedSession() async throws {
    // Given - a locked session
    try await signIn()
    manager.onLocked()

    // When - a wrong PIN
    let opened = try await manager.unlockAndStartSession(unlock: { false }, opened: { $0 })
    await settle()

    // Then - the lock's close ran as it would have, and the failed unlock opened nothing
    #expect(!opened)
    #expect(!manager.isAuthenticated)
    #expect(!keyGate.isOpen)
    #expect(naviaRepository.calls.filter { $0 == .close }.count == 1)
    #expect(databaseLock.calls.filter { $0 == .closeForLock }.count == 1)
  }

  @Test("should wipe the keys an unlock loaded when the unlock then throws")
  func unlockThatThrowsAfterLoadingLeavesNoKeys() async throws {
    // Given - an unlock that loads the keys and fails on the step after, which the test keeps by
    // reference
    let keys = UnwrappedKeys.testKeys()
    let keyGate = keyGate

    // When
    await #expect(throws: TestFailure("attempts")) {
      try await manager.unlockAndStartSession(
        unlock: {
          keyGate.load(keys)
          throw TestFailure("attempts")
        },
        opened: { (_: Bool) in true })
    }

    // Then - a closed gate holds nothing, and nothing of the session started
    #expect(keys.isZero)
    #expect(keyGate.isCleared)
    #expect(!keyGate.isOpen)
    #expect(!manager.isAuthenticated)
    #expect(!databaseLock.calls.contains(.openForSession))
  }

  @Test("should wipe the keys an unlock loaded when it says the session is not to open")
  func unlockThatDeclinesAfterLoadingLeavesNoKeys() async throws {
    // Given - an unlock that loads the keys and then reports a failure, as a biometric block that
    // reads back wrong does
    let keys = UnwrappedKeys.testKeys()
    let keyGate = keyGate

    // When
    let opened = try await manager.unlockAndStartSession(
      unlock: {
        keyGate.load(keys)
        return false
      },
      opened: { $0 })

    // Then
    #expect(!opened)
    #expect(keys.isZero)
    #expect(keyGate.isCleared)
    #expect(!manager.isAuthenticated)
  }

  @Test("should zero the data keys when the session closes")
  func zeroesTheKeysAtTheClose() async throws {
    // Given - the keys the PIN's unlock loaded, which the test keeps by reference
    let keys = UnwrappedKeys.testKeys()
    manager.setSetupCompletedState(true)
    keyGate.load(keys)
    try await manager.onLoginSuccess()
    await settle()
    #expect(!keys.isZero)

    // When
    manager.onLocked()
    await settle()

    // Then - a closed gate holds nothing
    #expect(keys.isZero)
    #expect(keyGate.isCleared)
  }

  @Test("should zero the data keys when the user logs out")
  func zeroesTheKeysAtLogout() async throws {
    let keys = UnwrappedKeys.testKeys()
    manager.setSetupCompletedState(true)
    keyGate.load(keys)
    try await manager.onLoginSuccess()
    await settle()

    try await manager.onLogout()
    await settle()

    #expect(keys.isZero)
    #expect(keyGate.isCleared)
  }

  @Test("should refuse to open the key gate when no keys were loaded")
  func refusesWithNoKeys() async {
    // Given - a PIN path that forgot to load the keys
    manager.setSetupCompletedState(true)

    // When / Then
    await #expect(throws: KeyGateNoKeysError.self) { try await manager.onLoginSuccess() }
    #expect(!keyGate.isOpen)
    #expect(!manager.isAuthenticated)
    #expect(!databaseLock.calls.contains(.openForSession))
  }

  // MARK: - The wait for the close of a lock

  @Test("should return at once from the wait for a close when no lock ran")
  func awaitLockCloseWithoutALock() async throws {
    await manager.awaitLockClose()
    try await signIn()

    await manager.awaitLockClose()

    #expect(manager.isAuthenticated)
  }

  @Test("should wait for Navia to close after a lock, not only for isAuthenticated to turn false")
  func awaitLockCloseWaitsForNavia() async throws {
    // Given - a lock whose close is still closing Navia, with isAuthenticated already false
    let manager = manager
    try await signIn()
    let naviaClosing = TestGate()
    naviaRepository.stub { $0.close = { try? await naviaClosing.wait() } }
    manager.onLocked()
    #expect(await waitUntil { !manager.isAuthenticated })
    let waited = OSAllocatedUnfairLock(initialState: false)

    // When
    let waiting = Task {
      await manager.awaitLockClose()
      waited.withLock { $0 = true }
    }
    await letQueuedWorkRun()

    // Then - it waits while Navia closes, and returns once it has
    #expect(!waited.withLock { $0 })
    naviaClosing.open()
    await waiting.value
    #expect(naviaRepository.calls.contains(.close))
  }

  @Test("should return from the wait for a close when a PIN cancelled the close")
  func awaitLockCloseAfterAPin() async throws {
    try await signIn()
    manager.onLocked()
    try await login(manager)

    await manager.awaitLockClose()
    await settle()

    #expect(manager.isAuthenticated)
  }

  // MARK: - Not on Android

  @Test("should close Navia at the bound without waiting for a handler that ignores cancellation")
  func boundDoesNotWaitForAStuckHandler() async throws {
    // Given - a handler that neither returns nor stops when cancelled
    try await signIn()
    let handlersDone = TestGate()
    webSocketRepository.stub {
      $0.awaitInboundIdle = { _ = await Task { try? await handlersDone.wait() }.value }
    }

    // When - the bound passes
    manager.onLocked()
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: AppConstants.WebSocket.sessionCloseInboundWait)

    // Then - Navia is closed with the handler still in its wait
    #expect(await waitUntil { naviaRepository.calls.contains(.close) })
    #expect(!manager.isAuthenticated)
    handlersDone.open()
  }

  @Test(
    "should log nothing out when the logout's caller is cancelled while the close holds the lock")
  func cancelledLogoutWhileTheCloseRuns() async throws {
    let manager = manager
    // Given - a lock whose close is still closing Navia
    try await signIn()
    let naviaClosing = TestGate()
    naviaRepository.stub { $0.close = { try? await naviaClosing.wait() } }
    manager.onLocked()
    #expect(await waitUntil { naviaRepository.calls.contains(.close) })

    // When - a logout waits for the session lock, and its caller goes away
    let logout = Task { try await manager.onLogout() }
    await letQueuedWorkRun()
    logout.cancel()
    let result = await logout.result

    // Then - the logout threw the cancellation and did none of its work
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(!attachmentTransfers.calls.contains(.stopAtLogout))
    #expect(pushRepository.calls.isEmpty)
    #expect(clearer.cleared.isEmpty)

    // And the close it waited behind still ends
    naviaClosing.open()
    await settle()
    #expect(!manager.isAuthenticated)
    #expect(naviaRepository.calls.filter { $0 == .close }.count == 1)
  }

  // MARK: - Fixtures

  func makeManager(
    disconnect: (@Sendable () -> DisconnectWebSocketUseCase)? = nil,
    cleanups: (@Sendable () throws -> [any AppLockCleanup])? = nil,
    pushRemoval: (@Sendable () -> RemovePushRegistrationUseCase)? = nil
  ) -> AuthenticationStateManager {
    let disconnectWebSocketUseCase = disconnectWebSocketUseCase
    let removePushRegistration = RemovePushRegistrationUseCase(repository: pushRepository)
    let cleanup = cleanup
    let attachmentTransfers = attachmentTransfers
    return AuthenticationStateManager(
      naviaInitializer: naviaInitializer,
      disconnectWebSocketUseCase: disconnect ?? { disconnectWebSocketUseCase },
      removePushRegistration: pushRemoval ?? { removePushRegistration },
      requestNotificationPermission: RequestNotificationPermissionUseCase(
        accessRepository: access, pushAllowed: setting.read, prompter: prompter),
      clearIncomingNotifications: ClearIncomingNotificationsUseCase(clearer: clearer),
      appLockCleanups: cleanups ?? { [cleanup] },
      attachmentTransfers: { attachmentTransfers },
      keyGate: keyGate,
      databaseLock: databaseLock,
      ticket: ticket,
      clock: clock,
      log: sink.log(.lock)
    )
  }

  /// Opens a fully authenticated session the way a returning user does: setup is completed, the
  /// PIN is entered, and the login's Navia initialise and notification permission request run to
  /// completion.
  func signIn(_ target: AuthenticationStateManager? = nil) async throws {
    let target = target ?? manager
    target.setSetupCompletedState(true)
    try await login(target)
    await settle(target)
    #expect(target.isFullyAuthenticated())
  }

  /// The PIN's unlock loads the data keys into the gate, and the login that follows opens it.
  func login(_ target: AuthenticationStateManager) async throws {
    keyGate.load(.testKeys())
    try await target.onLoginSuccess()
  }

  /// PIN setup loads the data keys into the gate, and the end of setup opens it.
  func completeSetup(_ target: AuthenticationStateManager) async throws {
    keyGate.load(.testKeys())
    try await target.onSetupCompleted()
  }

  /// Waits until every job the manager launched has finished: the PIN's Navia initialise and
  /// notification permission request, and the lock's teardown with its cleanups.
  func settle(_ target: AuthenticationStateManager? = nil) async {
    let target = target ?? manager
    #expect(await waitUntil { target.runningJobCount == 0 }, "the manager's jobs did not finish")
  }

  /// Lets the work queued on the main actor run, for the checks that something has not happened.
  func letQueuedWorkRun() async {
    for _ in 0..<50 { await Task.yield() }
  }

  /// The timeline's events among `names`, in order.
  func events(_ names: Set<String>) -> [String] {
    timeline.events.filter { names.contains($0) }
  }

  /// Makes Home's request show: with the permission still to be asked for and a level without
  /// push, a request with the Home trigger raises nothing, where any other trigger would raise the
  /// dialog.
  func makeTheHomeRequestVisible() {
    access.requestNeeded = true
    setting.allowed = false
  }

  /// Expects one request, with the Home trigger (`makeTheHomeRequestVisible()`).
  func expectOneHomeRequest(sourceLocation: SourceLocation = #_sourceLocation) {
    let asked = access.calls.filter { $0 == .wasPermissionRequested }.count
    #expect(asked == 1, sourceLocation: sourceLocation)
    #expect(prompter.requests == 0, sourceLocation: sourceLocation)
  }

  /// Records `isAuthenticated` at each disconnect.
  func recordAuthenticatedAtDisconnect() -> StateValue<[Bool]> {
    let seen = StateValue<[Bool]>([])
    let manager = manager
    webSocketRepository.stub { $0.disconnect = { seen.value += [manager.isAuthenticated] } }
    return seen
  }

  /// Records whether the database was opened each time `isAuthenticated` turns true, read inside
  /// the write that turned it.
  func recordDatabaseWhenAuthenticated() -> StateValue<[Bool]> {
    let seen = StateValue<[Bool]>([])
    let databaseLock = databaseLock
    manager.onAuthenticatedChange { authenticated in
      if authenticated { seen.value += [databaseLock.calls.contains(.openForSession)] }
    }
    return seen
  }

  /// Records `KeyGate.isOpen` each time `isAuthenticated` turns true, read inside the write that
  /// turned it.
  func recordGateWhenAuthenticated() -> StateValue<[Bool]> {
    let seen = StateValue<[Bool]>([])
    let keyGate = keyGate
    manager.onAuthenticatedChange { authenticated in
      if authenticated { seen.value += [keyGate.isOpen] }
    }
    return seen
  }

  /// Records whether the `KeyGate` is open at the socket disconnect and at the Navia cleanup of a
  /// close.
  func recordGateAtTeardown() -> Timeline {
    let seen = Timeline()
    let keyGate = keyGate
    let state: @Sendable () -> String = { keyGate.isOpen ? "open" : "closed" }
    webSocketRepository.stub { $0.disconnect = { seen.record("disconnect: \(state())") } }
    naviaRepository.stub { $0.close = { seen.record("navia cleanup: \(state())") } }
    return seen
  }

  func expectNoErrorLogs(sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(
      sink.messages(at: .error) == [], "Expected no error log", sourceLocation: sourceLocation)
  }
}
