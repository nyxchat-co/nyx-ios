import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetStartDestinationUseCase`: a finished setup opens the login and anything else the welcome
/// screen, a committed key vault on the device opens the login whatever the preferences say, a
/// finished setup commits an uncommitted vault, and a failure falls back to the welcome screen with
/// `checkFailed` set. Ported from nyx-android's `GetStartDestinationUseCaseTest`.
///
/// Not ported, with the old-install wipe they exercise (`InstallReset` does it before the container
/// exists, `InstallResetTests`): `no vault but old data wipes the device, marks it, restarts and
/// opens welcome`, `no vault but a finished setup wipes the device as a fresh install`, `a device
/// with a vault is never wiped, whatever old data is also there`, `old data that is still there
/// after the wipe and restart asks for the app data to be cleared`, `a finished setup still there
/// after the wipe and restart asks for the app data to be cleared`, `a clean device after the wipe
/// and restart clears the mark and opens welcome`, `a failing wipe opens welcome with the check
/// failed, without a mark or a restart` and `a fresh install with no vault and nothing stored wipes
/// nothing`. The two cases of the old test that ordered the app initialisation before the setup
/// read (`app initialization is always attempted first`, `business logic validation occurs in
/// correct order`) have no initialisation to order, and `app initialization failure falls back to
/// welcome with error` and `error recovery provides consistent safe destination` take their
/// failure from the setup read, as the Android test's does.
@Suite(.timeLimit(.minutes(1)))
struct GetStartDestinationUseCaseTests {
  private let pinProtector = FakePinProtector()
  private let userRepository = FakeUserRepository()
  private let joinMarker = MemoryJoinMarker()

  private func getStartDestination() async throws -> GetStartDestinationUseCase.Result {
    try await GetStartDestinationUseCase(
      userRepository: userRepository, pinProtector: pinProtector, joinMarker: joinMarker)()
  }

  private func stubSetupComplete(_ complete: Bool) {
    userRepository.stub { $0.isSetupComplete = { complete } }
  }

  @Test("first time user is directed to welcome screen for setup")
  func firstTimeUser() async throws {
    stubSetupComplete(false)

    let result = try await getStartDestination()

    #expect(result.destination == .welcome, "First-time users need setup flow")
    #expect(result.error == nil, "No errors expected for first-time flow")
    #expect(!result.checkFailed, "The check itself succeeded")
  }

  @Test("returning user is directed to login screen")
  func returningUser() async throws {
    stubSetupComplete(true)

    let result = try await getStartDestination()

    #expect(result.destination == .login, "Returning users bypass setup")
    #expect(result.error == nil, "No errors expected for returning users")
    #expect(!result.checkFailed, "The check itself succeeded")
    #expect(userRepository.calls == [.isSetupComplete])
  }

  @Test("setup check failure falls back to welcome with error")
  func setupCheckFails() async throws {
    userRepository.stub { $0.isSetupComplete = { throw TestFailure("Preferences corrupted") } }

    let result = try await getStartDestination()

    #expect(result.destination == .welcome, "Safe fallback on setup check failure")
    #expect(result.error == "Preferences corrupted", "Should report setup check error")
    #expect(result.checkFailed, "A setup-read failure marks the check as failed")
  }

  @Test("should rethrow cancellation from isSetupComplete")
  func rethrowsCancellation() async {
    // Given - the caller's task is cancelled while the setup flag is read
    userRepository.stub { $0.isSetupComplete = { throw CancellationError() } }

    // When / Then - the cancellation propagates instead of routing to WELCOME with an error
    await #expect(throws: CancellationError.self) { try await getStartDestination() }
  }

  @Test("initialization success with setup complete goes to login")
  func setupCompleteGoesToLogin() async throws {
    stubSetupComplete(true)

    let result = try await getStartDestination()

    #expect(result.destination == .login, "Perfect scenario leads to login")
    #expect(result.error == nil, "No errors in perfect scenario")
  }

  @Test("initialization success with setup incomplete goes to welcome")
  func setupIncompleteGoesToWelcome() async throws {
    stubSetupComplete(false)

    let result = try await getStartDestination()

    #expect(result.destination == .welcome, "Incomplete setup continues at welcome")
    #expect(result.error == nil, "No errors with incomplete setup")
  }

  @Test("null error message gets default fallback behavior")
  func messagelessFailure() async throws {
    userRepository.stub { $0.isSetupComplete = { throw MessagelessFailure() } }

    let result = try await getStartDestination()

    #expect(result.destination == .welcome, "Null error still gets safe fallback")
    #expect(result.error == nil, "Null exception message handled gracefully")
    // error is nil here too, so checkFailed is the only thing that tells this apart from success
    #expect(result.checkFailed, "A message-less failure still marks the check as failed")
  }

  @Test("error recovery provides consistent safe destination")
  func securityFailure() async throws {
    userRepository.stub { $0.isSetupComplete = { throw TestFailure("Security violation") } }

    let result = try await getStartDestination()

    #expect(result.destination == .welcome, "Security errors fall back to welcome")
    #expect(result.error == "Security violation", "Error message preserved")
    #expect(result.checkFailed, "Security errors mark the check as failed")
  }

  // MARK: The key vault

  @Test("an unreadable setup flag with a committed vault opens login, never welcome")
  func unreadableFlagCommittedVault() async throws {
    userRepository.stub { $0.isSetupComplete = { throw TestFailure("prefs unreadable") } }
    pinProtector.stub { $0.hasCommittedVault = { true } }

    let result = try await getStartDestination()

    #expect(result.destination == .login)
    #expect(result.checkFailed)
    #expect(result.error == "prefs unreadable")
  }

  @Test("a lost setup flag with a committed vault opens login and leaves the setup state unclaimed")
  func lostFlagCommittedVault() async throws {
    stubSetupComplete(false)
    pinProtector.stub { $0.hasCommittedVault = { true } }

    let result = try await getStartDestination()

    #expect(result.destination == .login)
    #expect(result.checkFailed)
    #expect(!pinProtector.calls.contains(.commit))
  }

  @Test("an unreadable setup flag with no committed vault still falls back to welcome")
  func unreadableFlagNoVault() async throws {
    userRepository.stub { $0.isSetupComplete = { throw TestFailure("prefs unreadable") } }
    pinProtector.stub { $0.hasCommittedVault = { false } }

    let result = try await getStartDestination()

    #expect(result.destination == .welcome)
    #expect(result.checkFailed)
  }

  @Test(
    "a failed check with a vault file on the device is undecided, and welcome with none",
    arguments: [
      (flagReads: false, vaultReads: false, hasVault: true, expected: StartDestination.undecided),
      (flagReads: true, vaultReads: false, hasVault: true, expected: .undecided),
      (flagReads: false, vaultReads: true, hasVault: true, expected: .undecided),
      (flagReads: false, vaultReads: true, hasVault: false, expected: .welcome),
    ])
  func failedCheckAsksForTheVaultFile(
    flagReads: Bool, vaultReads: Bool, hasVault: Bool, expected: StartDestination
  ) async throws {
    userRepository.stub {
      $0.isSetupComplete = { if flagReads { false } else { throw TestFailure("locked") } }
    }
    pinProtector.stub {
      $0.hasCommittedVault = { if vaultReads { false } else { throw TestFailure("locked") } }
      $0.hasVault = { hasVault }
    }

    let result = try await getStartDestination()

    #expect(result.destination == expected)
    #expect(result.checkFailed)
  }

  @Test("a finished setup commits a vault that an interrupted setup left uncommitted")
  func finishedSetupCommits() async throws {
    stubSetupComplete(true)

    let result = try await getStartDestination()

    #expect(result.destination == .login)
    #expect(!result.checkFailed)
    #expect(pinProtector.calls.filter { $0 == .commit }.count == 1)
  }

  @Test("a commit that fails does not change the answer")
  func failingCommit() async throws {
    stubSetupComplete(true)
    pinProtector.stub { $0.commit = { throw TestFailure("disk") } }

    let result = try await getStartDestination()

    #expect(result.destination == .login)
    #expect(!result.checkFailed)
    #expect(result.error == nil)
  }

  @Test("a cancelled commit propagates instead of opening login")
  func cancelledCommit() async {
    stubSetupComplete(true)
    pinProtector.stub { $0.commit = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) { try await getStartDestination() }
  }

  @Test("a cancelled vault check propagates instead of opening welcome")
  func cancelledVaultCheck() async {
    userRepository.stub { $0.isSetupComplete = { throw TestFailure("prefs unreadable") } }
    pinProtector.stub { $0.hasCommittedVault = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) { try await getStartDestination() }
  }

  @Test(
    "a join a main device paired with opens the login, set up or not",
    arguments: [JoinStage.paired, .filed], [false, true])
  func pendingJoin(stage: JoinStage, setupComplete: Bool) async throws {
    try joinMarker.mark(stage)
    stubSetupComplete(setupComplete)
    pinProtector.stub { $0.hasVault = { true } }

    let result = try await getStartDestination()

    #expect(result.destination == .login)
    #expect(joinMarker.current == stage, "the login decides what becomes of it")
  }

  @Test("a code nobody scanned leaves no mark, and setup starts over")
  func unscannedCode() async throws {
    try joinMarker.mark(.code)
    stubSetupComplete(false)
    pinProtector.stub { $0.hasVault = { false } }

    let result = try await getStartDestination()

    #expect(result.destination == .welcome)
    #expect(joinMarker.current == nil)
  }

  @Test("a mark that cannot be read opens welcome as a failed check, and stays")
  func unreadableMark() async throws {
    try joinMarker.mark(.paired)
    joinMarker.failsToRead(true)

    let result = try await getStartDestination()

    #expect(result.checkFailed)
    joinMarker.failsToRead(false)
    #expect(joinMarker.current == .paired)
  }
}
