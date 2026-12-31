import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The park of a session before iOS suspends the app, and the return that resumes it with no PIN
/// (`docs/parity.md`, IA2). The ticket is `FakeSessionTicket`; `KeychainSessionTicketTests` pins
/// the Keychain one.
extension AuthenticationStateManagerTests {
  // MARK: - The park

  @Test("should close the session at the park as at a lock, and hold a ticket")
  func parkClosesAndHoldsATicket() async throws {
    try await signIn()

    let parked = manager.park(closeAfter: nil)
    await settle()

    #expect(parked)
    #expect(manager.isParked)
    #expect(manager.isLocked)
    #expect(!manager.isAuthenticated)
    #expect(keyGate.isCleared)
    #expect(databaseLock.calls.last == .closeForLock)
    #expect(naviaRepository.calls.last == .close)
    #expect(ticket.isHeld)
  }

  @Test("should not park when no session is open, and issue nothing")
  func noParkWithoutASession() async {
    manager.setSetupCompletedState(true)

    let parked = manager.park(closeAfter: nil)

    #expect(!parked)
    #expect(!manager.isParked)
    #expect(ticket.issues == 0)
  }

  @Test("should still lock and close when the ticket cannot be issued")
  func failedIssueStillLocks() async throws {
    try await signIn()
    ticket.refuseIssue()

    let parked = manager.park(closeAfter: nil)
    await settle()

    #expect(parked)
    #expect(!manager.isParked)
    #expect(manager.isLocked)
    #expect(keyGate.isCleared)
    #expect(databaseLock.calls.last == .closeForLock)
  }

  @Test("should tell a park from the lock that follows it at the deadline")
  func parkIsNoLock() async throws {
    try await signIn()
    var locks = manager.observeSessionLock().makeAsyncIterator()
    #expect(await locks.next() == .open)

    manager.park(closeAfter: nil)
    while let lock = await locks.next(), lock != .parked { #expect(lock == .open) }
    #expect(manager.lockState == .parked)
    manager.onLocked(closeAfter: nil)
    #expect(manager.lockState == .locked)
    while let lock = await locks.next(), lock != .locked { #expect(lock == .parked) }

    #expect(manager.isLocked && !manager.isParked)
  }

  @Test("should call the session locked before the PIN, parked until the resume opened it")
  func sessionForWhatOnlyASessionCounts() async throws {
    var sessions = manager.observeSession().makeAsyncIterator()
    #expect(await sessions.next() == .locked)

    try await signIn()
    #expect(await sessions.next() == .open)

    // Never `.locked` on the way through a park and back
    manager.park(closeAfter: nil)
    #expect(await sessions.next() == .parked)
    await settle()
    _ = try await manager.resumeParked()
    #expect(await sessions.next() == .open)

    manager.onLocked()
    #expect(await sessions.next() == .locked)
  }

  // MARK: - The resume

  @Test("should reopen the session from the ticket and spend it")
  func resumeReopensAndSpends() async throws {
    try await signIn()
    manager.park(closeAfter: nil)
    await settle()

    let resumed = try await manager.resumeParked()
    await settle()

    #expect(resumed)
    #expect(!manager.isParked)
    #expect(!manager.isLocked)
    #expect(manager.isAuthenticated)
    #expect(keyGate.isOpen)
    #expect(databaseLock.calls.last == .openForSession)
    #expect(naviaRepository.calls.last == .initialize)
    #expect(!ticket.isHeld)
    #expect(ticket.redeems == 1)
  }

  @Test("should resume once: a second resume finds no ticket")
  func resumesOnce() async throws {
    try await signIn()
    manager.park(closeAfter: nil)
    await settle()
    _ = try await manager.resumeParked()
    manager.park(closeAfter: nil)
    await settle()
    ticket.discard()

    let resumed = try await manager.resumeParked()

    #expect(!resumed)
    #expect(manager.isLocked)
    #expect(!keyGate.isOpen)
  }

  @Test("should leave the session locked for the PIN when the ticket cannot be read")
  func refusedRedeemLeavesTheLock() async throws {
    try await signIn()
    manager.park(closeAfter: nil)
    await settle()
    ticket.failRedeem(TestFailure("Keychain refused the read"))

    await #expect(throws: TestFailure.self) { try await manager.resumeParked() }

    #expect(!manager.isParked)
    #expect(manager.isLocked)
    #expect(!manager.isAuthenticated)
    #expect(keyGate.isCleared)
  }

  @Test("should wait for the work under a park, and a resume drops the close it waited for")
  func parkUnderAHold() async throws {
    try await signIn()
    let hold = BackupWorkHold()
    hold.acquire()

    manager.park(closeAfter: hold)
    await letQueuedWorkRun()

    // The close waits for the work, the keys and the database with it
    #expect(manager.isParked)
    #expect(!databaseLock.calls.contains(.closeForLock))

    let resumed = try await manager.resumeParked()
    hold.release()
    await settle()

    #expect(resumed)
    #expect(manager.isAuthenticated)
    #expect(!manager.isLocked)
    #expect(keyGate.isOpen)
    #expect(!databaseLock.calls.contains(.closeForLock))
    #expect(!naviaRepository.calls.contains(.close))
  }

  @Test("should not read as unlocked under a lock whose close still waits for work")
  func lockedUnderAHold() async throws {
    try await signIn()
    let hold = BackupWorkHold()
    hold.acquire()
    var unlocked = manager.observeIsUnlocked().makeAsyncIterator()
    #expect(await unlocked.next() == true)

    manager.onLocked(closeAfter: hold)
    await letQueuedWorkRun()

    #expect(manager.isAuthenticated)
    #expect(await unlocked.next() == false)
    hold.release()
    await settle()
  }

  // MARK: - What gives the ticket up

  @Test(
    "should give the ticket up at a lock, which the deadline, a duress PIN and the presence erase run, and at a logout",
    arguments: [ParkEnd.lock, .logout])
  func endsDiscardTheTicket(_ end: ParkEnd) async throws {
    try await signIn()
    manager.park(closeAfter: nil)
    await settle()

    switch end {
    case .lock: manager.onLocked()
    case .logout: try await manager.onLogout()
    }
    await settle()

    #expect(!ticket.isHeld)
    #expect(!manager.isParked)
    #expect(try await !manager.resumeParked())
    #expect(!manager.isAuthenticated)
  }

  @Test("should remove a ticket a dead process left at the next PIN")
  func pinDiscardsAStaleTicket() async throws {
    try await signIn()

    #expect(ticket.discards == 1)
  }

  enum ParkEnd: CaseIterable, Sendable {
    /// `onLocked()`: the deadline, and also what a duress PIN and the presence erase run.
    case lock
    case logout
  }
}
