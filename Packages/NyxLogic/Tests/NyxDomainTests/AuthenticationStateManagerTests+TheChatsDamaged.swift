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

  @Test("should lock the session at damage the open database meets, until the next PIN")
  func damageInTheSessionLocks() async throws {
    try await signIn()
    #expect(!manager.isChatsDamaged)

    databaseLock.damage()
    await settle()

    #expect(manager.isChatsDamaged)
    #expect(manager.isLocked)
    #expect(!keyGate.isOpen)
    #expect(databaseLock.calls.contains(.closeForLock))

    try await login(manager)
    await settle()
    #expect(!manager.isChatsDamaged)
    #expect(manager.isFullyAuthenticated())
  }

  @Test("should lock a session that damage met before its start was done")
  func damageDuringTheStartLocks() async throws {
    manager.setSetupCompletedState(true)
    let databaseLock = databaseLock
    databaseLock.stub { $0.openForSession = { databaseLock.damage() } }

    try await login(manager)
    await settle()

    #expect(manager.isChatsDamaged)
    #expect(manager.isLocked)
    #expect(!manager.isAuthenticated)
  }

  @Test("should open new connections at the PIN after damage")
  func pinAfterDamageClosesFirst() async throws {
    try await signIn()
    databaseLock.damage()
    await settle()

    try await login(manager)
    await settle()

    #expect(databaseLock.calls.filter { $0 == .closeForLock }.count == 2)
    #expect(databaseLock.calls.last == .openForSession)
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
}
