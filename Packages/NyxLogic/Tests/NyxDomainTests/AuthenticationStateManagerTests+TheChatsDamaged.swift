import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The tests of `AuthenticationStateManagerTests` on a database that cannot be read.
extension AuthenticationStateManagerTests {
  @Test("should not complete the setup when its session does not start")
  func setupStaysOpenWhenItsSessionDoesNotStart() async throws {
    databaseLock.stub { $0.openForSession = { throw ChatsUnreadableError() } }
    keyGate.load(.testKeys())

    await #expect(throws: ChatsUnreadableError()) { try await manager.onSetupCompleted() }

    #expect(!manager.isSetupCompleted)
    #expect(!manager.isAuthenticated)
  }

  @Test("should leave neither the gate nor the session open at a damaged file")
  func damagedFileRefusesTheStart() async throws {
    manager.setSetupCompletedState(true)
    databaseLock.stub { $0.openForSession = { throw ChatsDamagedError() } }
    let keys = UnwrappedKeys.testKeys()
    keyGate.load(keys)

    await #expect(throws: ChatsDamagedError()) { try await manager.onLoginSuccess() }

    #expect(!manager.isAuthenticated)
    #expect(!keyGate.isOpen)
    #expect(keys.isZero)
  }

  @Test("should leave the setup state unset when the PIN's session does not start")
  func refusedPinLeavesTheSetupStateUnset() async throws {
    databaseLock.stub { $0.openForSession = { throw ChatsDamagedError() } }

    await #expect(throws: ChatsDamagedError()) {
      try await manager.unlockAndStartSession(
        unlock: { [keyGate] in keyGate.load(.testKeys()) }, opened: { true })
    }

    #expect(!manager.isSetupCompleted)
  }

  @Test("should end a session whose deferred close a refused start cancelled")
  func refusedStartUnderAHold() async throws {
    try await signIn()
    let hold = BackupWorkHold()
    hold.acquire()
    manager.onLocked(closeAfter: hold)
    await letQueuedWorkRun()
    databaseLock.stub { $0.openForSession = { throw ChatsDamagedError() } }
    keyGate.load(.testKeys())

    await #expect(throws: ChatsDamagedError()) { try await manager.onLoginSuccess() }
    hold.release()
    await settle()

    #expect(databaseLock.calls.contains(.closeForLock))
    #expect(!keyGate.isOpen)
    #expect(!manager.isAuthenticated)
    #expect(manager.isLocked)
  }

  @Test("should require the file at the PIN of a phone that was set up, and not at its setup")
  func fileRequiredOnlyAfterSetup() async throws {
    try await completeSetup(manager)
    await settle()
    manager.onLocked()
    await settle()
    try await login(manager)
    await settle()

    #expect(databaseLock.mustExist == [false, true])
  }

  @Test("should not require the file when a wiped phone joins an account in the same process")
  func linkAfterAWipe() async throws {
    try await signIn()
    try await manager.onLogout()
    await settle()

    try await completeSetup(manager)
    await settle()

    #expect(databaseLock.mustExist == [true, false])
    #expect(manager.isFullyAuthenticated())
  }

  @Test("should hand back the setup state of a setup whose session does not start")
  func failedSetupStartKeepsThePreviousState() async throws {
    manager.setSetupCompletedState(true)
    databaseLock.stub { $0.openForSession = { throw ChatsDamagedError() } }
    keyGate.load(.testKeys())

    await #expect(throws: ChatsDamagedError()) { try await manager.onSetupCompleted() }

    #expect(manager.isSetupCompleted)
    #expect(!manager.isAuthenticated)
  }
}
