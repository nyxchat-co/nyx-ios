import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// The tests of `AuthenticationStateManagerTests` on the lock and the close; the notification permission; the push registration; the message notifications; the attachment transfers.
extension AuthenticationStateManagerTests {
  // MARK: - The lock and the close

  @Test("should mark the session locked at once and close it right after")
  func locksAtOnceAndClosesRightAfter() async throws {
    try await signIn()

    let locked = manager.onLocked()

    // Then - locked before anything else ran; the close is the next thing the main actor runs
    #expect(locked)
    #expect(manager.isLocked)
    #expect(manager.isAuthenticated)
    #expect(!webSocketRepository.calls.contains(.disconnect))

    await settle()
    #expect(!manager.isAuthenticated)
    #expect(webSocketRepository.calls.contains(.disconnect))
    #expect(naviaRepository.calls.contains(.close))
  }

  @Test("should not lock when no session is open")
  func noLockWithoutASession() async {
    // Given - onboarding (setup not completed), and a returning user still on the login screen
    let onboarding = manager.onLocked()
    manager.setSetupCompletedState(true)
    let onLogin = manager.onLocked()
    await settle()

    // Then - nothing to lock, nothing to clean up, nothing closed
    #expect(!onboarding)
    #expect(!onLogin)
    #expect(!manager.isLocked)
    #expect(cleanup.calls.isEmpty)
    #expect(webSocketRepository.calls.isEmpty)
    #expect(naviaRepository.calls.isEmpty)
  }

  @Test("should lock a session a PIN opened before the start check answered")
  func locksASessionOpenedBeforeTheStartCheck() async throws {
    // Given - a process launched on a locked phone, whose start check has not set the setup state
    #expect(!manager.isSetupCompleted)

    // When - the PIN of the call screen opens the vault
    _ = try await manager.unlockAndStartSession(
      unlock: { [keyGate] in keyGate.load(.testKeys()) }, opened: { true })

    // Then
    #expect(manager.isFullyAuthenticated())
    #expect(manager.onLocked())
    await settle()
    #expect(!manager.isAuthenticated)
  }

  @Test("should end the session of an abandoned join, lockable for as long as it is open")
  func abandonedJoinEndsItsSession() async throws {
    try await completeSetup(manager)
    let wasLockable = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    manager.onAuthenticatedChange { [manager] isAuthenticated in
      if !isAuthenticated { wasLockable.withLock { $0 = manager.isSetupCompleted } }
    }

    await manager.onSetupAbandoned()

    #expect(wasLockable.withLock { $0 } == true)
    #expect(!manager.isAuthenticated)
    #expect(!manager.isSetupCompleted)
    #expect(!keyGate.holdsKeys)
  }

  @Test("should end the session of an abandoned join while the push removal still waits")
  func abandonedJoinDoesNotWaitForThePush() async throws {
    try await completeSetup(manager)
    let answer = TestGate()
    pushRepository.stub { $0.removeRegistration = { try? await answer.wait() } }

    let abandoned = Task { await manager.onSetupAbandoned() }

    #expect(await waitUntil { !manager.isSetupCompleted })
    #expect(!manager.isAuthenticated)
    #expect(!keyGate.holdsKeys)
    #expect(pushRepository.calls.contains(.removeRegistration))
    answer.open()
    await abandoned.value
  }

  @Test("should lock and close a session only once")
  func locksOnce() async throws {
    try await signIn()

    // When - the deadline is seen twice before the first close ran, and once after it
    let first = manager.onLocked()
    let second = manager.onLocked()
    await settle()
    let third = manager.onLocked()
    await settle()

    #expect([first, second, third] == [true, false, false])
    #expect(cleanup.calls.filter { $0 == .onLocked }.count == 1)
    #expect(webSocketRepository.calls.filter { $0 == .disconnect }.count == 1)
    #expect(naviaRepository.calls.filter { $0 == .close }.count == 1)
  }

  @Test("should run the lock cleanups before the session closes")
  func cleanupsBeforeTheClose() async throws {
    try await signIn()

    manager.onLocked()
    await settle()

    #expect(
      events(["cleanup", "disconnect", "navia cleanup"]) == [
        "cleanup", "disconnect", "navia cleanup",
      ])
  }

  @Test("should still close the session when a lock cleanup fails")
  func closesWhenACleanupFails() async throws {
    // Given - the first cleanup throws, the second works
    let failing = RecordingAppLockCleanup()
    failing.stub { $0.onLocked = { throw TestFailure("did:peer:2.Ez6LS leaked") } }
    let second = RecordingAppLockCleanup()
    let twoCleanups = makeManager(cleanups: { [failing, second] })
    try await signIn(twoCleanups)

    // When
    twoCleanups.onLocked()
    await settle(twoCleanups)

    // Then - the other cleanup and the close ran, and the failure was logged by its type only
    #expect(second.calls == [.onLocked, .finishAfterLock])
    // The second half of a cleanup whose first half failed does not run
    #expect(failing.calls == [.onLocked])
    #expect(webSocketRepository.calls.contains(.disconnect))
    #expect(naviaRepository.calls.contains(.close))
    #expect(sink.messages(at: .warning) == ["App lock cleanup failed: TestFailure"])
  }

  @Test("should not build the lock cleanups until the app locks")
  func buildsTheCleanupsAtTheLock() async throws {
    // Given - a cleanup set counted each time it is resolved; a cleanup may hold the database
    let resolved = StateValue(0)
    let cleanup = cleanup
    let lazyManager = makeManager(cleanups: {
      resolved.value += 1
      return [cleanup]
    })

    // When the session starts and ends without a lock
    try await signIn(lazyManager)
    try await lazyManager.onLogout()

    // Then
    #expect(resolved.value == 0)

    // And a lock resolves it once
    try await signIn(lazyManager)
    lazyManager.onLocked()
    await settle(lazyManager)
    #expect(resolved.value == 1)
    #expect(cleanup.calls.contains(.onLocked))
  }

  @Test("should close the session without waiting for a lock cleanup that never returns")
  func closesWithoutAStuckCleanup() async throws {
    // Given - a cleanup stuck on work that never finishes
    let stuck = RecordingAppLockCleanup()
    stuck.stub { $0.finishAfterLock = { try await awaitCancellation() } }
    let stuckManager = makeManager(cleanups: { [stuck] })
    try await signIn(stuckManager)

    // When
    stuckManager.onLocked()

    // Then - the cleanup started, and the close ran all the same
    #expect(await waitUntil { naviaRepository.calls.contains(.close) })
    #expect(stuck.calls == [.onLocked, .finishAfterLock])
    #expect(webSocketRepository.calls.contains(.disconnect))
    #expect(!stuckManager.isAuthenticated)
  }

  @Test("should run the other cleanups and the close when a cleanup's own timeout fires")
  func cleanupsOwnTimeout() async throws {
    // Given - the first cleanup's work ends in a cancellation of its own, as a timeout inside it
    // would; the second works
    let timingOut = RecordingAppLockCleanup()
    timingOut.stub { $0.finishAfterLock = { throw CancellationError() } }
    let second = RecordingAppLockCleanup()
    let twoCleanups = makeManager(cleanups: { [timingOut, second] })
    try await signIn(twoCleanups)

    // When
    twoCleanups.onLocked()
    await settle(twoCleanups)

    // Then - its CancellationError counted as that cleanup's failure, not the lock's
    #expect(second.calls == [.onLocked, .finishAfterLock])
    #expect(webSocketRepository.calls.contains(.disconnect))
    #expect(naviaRepository.calls.contains(.close))
    #expect(sink.messages(at: .warning) == ["App lock cleanup failed: CancellationError"])
  }

  @Test("should still close the session when the lock cleanups cannot be built")
  func closesWhenTheCleanupsCannotBeBuilt() async throws {
    // Given - building the cleanup set throws
    let broken = makeManager(cleanups: { throw TestFailure("did:peer:2.Ez6LS leaked") })
    try await signIn(broken)

    // When
    broken.onLocked()
    await settle(broken)

    // Then - the close ran, and the failure was logged by its type only
    #expect(webSocketRepository.calls.contains(.disconnect))
    #expect(naviaRepository.calls.contains(.close))
    #expect(!broken.isAuthenticated)
    #expect(sink.messages(at: .warning) == ["App lock cleanups unavailable: TestFailure"])
  }

  /// Android's "should cancel a running cleanup and the deferred close when the PIN is entered":
  /// the close is never deferred here, so it has run by the PIN, and the cleanup is what is left.
  @Test("should cancel a running cleanup when the PIN is entered")
  func pinCancelsARunningCleanup() async throws {
    // Given - locked and closed, with a cleanup still running
    let cleanupCancelled = StateValue(false)
    let slow = RecordingAppLockCleanup()
    slow.stub {
      $0.finishAfterLock = {
        do {
          try await awaitCancellation()
        } catch {
          cleanupCancelled.value = true
          throw error
        }
      }
    }
    let slowManager = makeManager(cleanups: { [slow] })
    try await signIn(slowManager)
    slowManager.onLocked()
    #expect(await waitUntil { naviaRepository.calls.contains(.close) })
    #expect(await waitUntil { slow.calls.contains(.finishAfterLock) })

    // When the user unlocks
    try await login(slowManager)
    await settle(slowManager)

    // Then - the cleanup was cancelled quietly
    #expect(cleanupCancelled.value)
    #expect(sink.messages(at: .warning).isEmpty)
    #expect(slowManager.isAuthenticated)
  }

  /// Navia's state is the real initializer's here: closed and opened again directly, where
  /// Android stubs `isNaviaReady`.
  @Test(
    "should report the session open only while a PIN-opened session runs unlocked with Navia up")
  func sessionOpen() async throws {
    #expect(!manager.isSessionOpen(), "before any PIN")
    try await signIn()
    #expect(manager.isSessionOpen(), "after the PIN")

    await naviaInitializer.cleanupOnLogout()
    #expect(!manager.isSessionOpen(), "with Navia not open")
    #expect(try await naviaInitializer.initializeForAuthenticatedUser())

    manager.onLocked()
    #expect(!manager.isSessionOpen(), "from the lock on")
  }

  @Test("should lift the lock at the next PIN")
  func pinLiftsTheLock() async throws {
    // Given - a locked and closed session
    try await signIn()
    manager.onLocked()
    await settle()

    // When
    try await login(manager)
    await settle()

    // Then - unlocked, and the next deadline locks again
    #expect(!manager.isLocked)
    #expect(manager.isAuthenticated)
    #expect(manager.onLocked())
  }

  @Test(
    "should open the session for an accepted PIN whose caller is cancelled while the close holds the start up"
  )
  func cancelledPinCallerStillOpens() async throws {
    let manager = manager
    // Given - a lock whose close is still closing Navia
    try await signIn()
    let naviaClosing = TestGate()
    naviaRepository.stub { $0.close = { try? await naviaClosing.wait() } }
    manager.onLocked()
    #expect(await waitUntil { naviaRepository.calls.contains(.close) })

    // When - the PIN is accepted, and its caller's task ends while the start waits for the close,
    // as the login screen's does once the navigation to the chat list takes it away
    let pin = Task { try await login(manager) }
    await letQueuedWorkRun()
    pin.cancel()
    await letQueuedWorkRun()
    naviaClosing.open()
    try await pin.value
    await settle()

    // Then - the session is open, Navia initialises for it, and the next deadline locks again
    #expect(manager.isAuthenticated)
    #expect(!manager.isLocked)
    #expect(naviaRepository.calls.filter { $0 == .initialize }.count == 2)
    #expect(manager.onLocked())
  }

  /// Android's "should report the session closing from the lock until the next PIN, except while
  /// a call is engaged", without the engaged call.
  @Test("should report the session closing from the lock until the next PIN")
  func closingAfterLock() async throws {
    #expect(!manager.isClosingAfterLock(), "before any PIN")
    manager.setSetupCompletedState(true)
    try await login(manager)
    #expect(!manager.isClosingAfterLock(), "after the PIN, with Navia still opening")
    await settle()

    manager.onLocked()
    #expect(manager.isClosingAfterLock(), "locked")
    await settle()
    #expect(manager.isClosingAfterLock(), "after the close")

    try await login(manager)
    await settle()
    #expect(!manager.isClosingAfterLock(), "at the next PIN")

    manager.onLocked()
    try await manager.onLogout()
    #expect(!manager.isClosingAfterLock(), "after a logout")
  }

  // MARK: - The notification permission

  @Test("should request the notification permission when Home shows, not at the PIN")
  func requestsAtHome() async throws {
    makeTheHomeRequestVisible()

    try await completeSetup(manager)
    await settle()
    #expect(access.calls.isEmpty)

    await manager.onHomeShown()
    await settle()

    expectOneHomeRequest()
  }

  @Test("should not request the notification permission before a PIN")
  func noRequestBeforeAPin() async throws {
    // When - process start on a fresh install and on a returning one, then a lock and a logout
    // with no PIN in between
    manager.setSetupCompletedState(false)
    await settle()
    manager.setSetupCompletedState(true)
    await settle()
    manager.onLocked()
    await settle()
    try await manager.onLogout()
    await settle()

    #expect(access.calls.isEmpty)
    #expect(prompter.requests == 0)
  }

  @Test("should cancel a running notification permission request when the app locks")
  func lockCancelsTheRequest() async throws {
    // Given - the login's request has not finished
    let requestCancelled = StateValue(false)
    access.stub {
      $0.wasPermissionRequested = {
        do {
          try await awaitCancellation()
        } catch {
          requestCancelled.value = true
          throw error
        }
      }
    }
    manager.setSetupCompletedState(true)
    try await login(manager)
    await manager.onHomeShown()
    #expect(await waitUntil { access.calls.contains(.wasPermissionRequested) })

    // When
    manager.onLocked()
    await settle()

    // Then - cancelled, and not reported as a failure
    #expect(requestCancelled.value)
    expectNoErrorLogs()
  }

  @Test("should keep the session when the notification permission request throws")
  func requestFailureKeepsTheSession() async throws {
    access.stub { $0.wasPermissionRequested = { throw TestFailure("no space left") } }

    try await login(manager)
    await manager.onHomeShown()
    await settle()

    // Then - the session stands and the failure is logged by type only
    #expect(manager.isAuthenticated)
    #expect(
      sink.messages(at: .error) == ["Notification permission request failed: TestFailure"])
  }

  // MARK: - The push registration

  @Test("should remove the push registration at logout while the socket is still up")
  func removesThePushRegistrationBeforeTheDisconnect() async throws {
    try await signIn()

    try await manager.onLogout()

    // Then - the unregister needs the socket, so it comes before the disconnect and the close
    #expect(
      events(["push removal", "disconnect", "navia cleanup"]) == [
        "push removal", "disconnect", "navia cleanup",
      ])
  }

  @Test("should leave the push registration at the lock and its close")
  func lockKeepsThePushRegistration() async throws {
    try await signIn()

    manager.onLocked()
    await settle()

    // Then - a locked install keeps waking
    #expect(pushRepository.calls.isEmpty)
  }

  @Test("should not build the push removal until a logout")
  func buildsThePushRemovalAtLogout() async throws {
    // Given - the app builds this manager at process start; the removal reaches the socket
    let resolved = StateValue(0)
    let removePushRegistration = RemovePushRegistrationUseCase(repository: pushRepository)
    let lazyManager = makeManager(pushRemoval: {
      resolved.value += 1
      return removePushRegistration
    })

    // When - a session starts, locks and closes
    lazyManager.setSetupCompletedState(true)
    try await login(lazyManager)
    await settle(lazyManager)
    lazyManager.onLocked()
    await settle(lazyManager)

    #expect(resolved.value == 0)

    // And the logout is what builds it
    try await lazyManager.onLogout()
    #expect(resolved.value == 1)
  }

  // MARK: - The message notifications

  @Test("should take the message notifications out of the shade at logout")
  func logoutClearsTheNotifications() async throws {
    try await signIn()

    try await manager.onLogout()

    // Then - every kind, whichever list shows it
    #expect(clearer.cleared == [Set(NotificationKind.allCases)])
  }

  @Test(
    "should take the message notifications out of the shade once the logout has closed the socket and Navia"
  )
  func clearsAfterTheSessionEnds() async throws {
    try await signIn()

    try await manager.onLogout()

    // Then - after the session ended, so one posted while the socket was going down goes too
    #expect(
      events(["disconnect", "navia cleanup", "clear notifications"]) == [
        "disconnect", "navia cleanup", "clear notifications",
      ])
  }

  @Test(
    "should take the message notifications out of the shade when the logout's caller is cancelled while Navia closes"
  )
  func clearsWhenTheLogoutsCallerIsCancelled() async throws {
    // Given - a logout whose Navia close has not finished
    try await signIn()
    naviaRepository.stub {
      $0.close = {
        do { try await awaitCancellation() } catch {}
      }
    }
    let manager = manager
    let logout = Task { try await manager.onLogout() }
    #expect(await waitUntil { naviaRepository.calls.contains(.close) })
    #expect(clearer.cleared.isEmpty)

    // When
    logout.cancel()
    _ = await logout.result

    #expect(clearer.cleared == [Set(NotificationKind.allCases)])
  }

  /// Android's test locks during an engaged call, so the lock and its close run apart; here the
  /// close follows the lock at once.
  @Test("should leave the message notifications in the shade when the app locks")
  func lockLeavesTheNotifications() async throws {
    try await signIn()

    manager.onLocked()
    await settle()

    // Then - locked, cleaned up and closed, and they still wait for the PIN and the list that
    // shows them (docs/protocols/push.md, "What a woken app does")
    #expect(cleanup.calls.contains(.onLocked))
    #expect(naviaRepository.calls.contains(.close))
    #expect(clearer.cleared.isEmpty)
  }

  // MARK: - The attachment transfers

  @Test("should cancel the transfers' PIN work, its sweep included, when the app locks")
  func lockCancelsTheTransfersPinWork() async throws {
    // Given - the transfer layer's PIN has not finished
    let cancelled = StateValue(false)
    attachmentTransfers.stub {
      $0.rescheduleAfterPin = {
        do {
          try await awaitCancellation()
        } catch {
          cancelled.value = true
          throw error
        }
      }
    }
    manager.setSetupCompletedState(true)
    try await login(manager)
    #expect(await waitUntil { attachmentTransfers.calls.contains(.rescheduleAfterPin) })

    // When
    manager.onLocked()
    await settle()

    // Then - cancelled, and not reported as a failure
    #expect(cancelled.value)
    expectNoErrorLogs()
  }

  @Test("should not hand the transfer layer anything when Navia did not open")
  func noTransfersWithoutNavia() async throws {
    // Given - a job scheduled now would find no usable session
    naviaRepository.stub { $0.initialize = { throw TestFailure("no Navia") } }
    manager.setSetupCompletedState(true)

    try await login(manager)
    await settle()

    #expect(!attachmentTransfers.calls.contains(.rescheduleAfterPin))
  }

  @Test(
    "should hand the transfer layer what is left at each PIN once Navia is open, and not before")
  func transfersAtEachPin() async throws {
    // Given - a returning user at the login screen
    manager.setSetupCompletedState(true)
    await settle()
    #expect(!attachmentTransfers.calls.contains(.rescheduleAfterPin))

    // When - the PIN, then a lock and the next PIN
    try await login(manager)
    await settle()
    manager.onLocked()
    await settle()
    try await login(manager)
    await settle()

    #expect(attachmentTransfers.calls.filter { $0 == .rescheduleAfterPin }.count == 2)
  }

  @Test("should stop the attachment transfers at logout, first of all")
  func logoutStopsTheTransfersFirst() async throws {
    try await signIn()

    try await manager.onLogout()

    // Then - before the push removal waits on the socket, and before the socket and Navia go
    #expect(
      events(["stop transfers", "push removal", "disconnect", "navia cleanup"]) == [
        "stop transfers", "push removal", "disconnect", "navia cleanup",
      ])
  }

  @Test("should leave the transfers to the lock's own cleanup at the lock")
  func lockLeavesTheTransfers() async throws {
    try await signIn()

    manager.onLocked()
    await settle()

    #expect(!attachmentTransfers.calls.contains(.stopAtLogout))
  }

  @Test("should still end the session at logout when stopping the transfers throws")
  func logoutEndsWhenTheStopThrows() async throws {
    try await signIn()
    attachmentTransfers.stub { $0.stopAtLogout = { throw TestFailure("database closed") } }

    try await manager.onLogout()

    #expect(webSocketRepository.calls.contains(.disconnect))
    #expect(naviaRepository.calls.contains(.close))
    #expect(!manager.isAuthenticated)
    #expect(
      sink.messages(at: .error) == ["Attachment transfers not stopped at logout: TestFailure"])
  }

  @Test("should keep the session when the transfers' reschedule throws")
  func rescheduleFailureKeepsTheSession() async throws {
    attachmentTransfers.stub { $0.rescheduleAfterPin = { throw TestFailure("database closed") } }
    manager.setSetupCompletedState(true)

    try await login(manager)
    await settle()

    #expect(manager.isAuthenticated)
    #expect(sink.messages(at: .error) == ["Attachment transfers not rescheduled: TestFailure"])
  }
}
