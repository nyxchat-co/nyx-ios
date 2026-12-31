import NyxDomain
import NyxL10n
import NyxTestSupport
import Observation
import Testing

@testable import FeatureLock

/// The tests of `LogInViewModelTests` on not on Android; fixtures.
extension LogInViewModelTests {
  // MARK: - Not on Android

  @Test("should pick the layout by biometric unlock, and keep the name and the avatar out")
  func loadUserData() async {
    // Given
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the fingerprint layout, for a user whose name the state never holds
    #expect(!viewModel.state.isLoading)
    #expect(!String(reflecting: viewModel.state).contains("Alex"))
    #expect(viewModel.state.biometricsEnabled)
    #expect(!viewModel.state.showPinInput)

    // When biometric unlock is off
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: false)))
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the PIN layout
    #expect(viewModel.state.showPinInput)
    expectNoErrors(viewModel)
  }

  @Test("should ask for the PIN with no user, and raise no banner when the user cannot be read")
  func loadUserDataWithoutAUser() async {
    // Given - no user
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the PIN layout with no name
    #expect(!viewModel.state.isLoading)
    #expect(viewModel.state.showPinInput)
    expectNoErrors(viewModel)

    // When the user cannot be read
    getLockScreenProfileUseCase.stub(throwing: KotlinException("user store unavailable"))
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the same, and the failure is only kept on the view model
    #expect(viewModel.state.showPinInput)
    #expect(errorHandler.errors.isEmpty)
    #expect(viewModel.error != nil)
  }

  @Test("should ask for an update, with no session, when this build cannot read the chats")
  func chatsUnreadable() async {
    session.databaseLock.stub { $0.openForSession = { throw ChatsUnreadableError() } }
    let viewModel = makeViewModel()

    viewModel.onPinChange("123456")
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.chatsUnreadable)
    #expect(viewModel.state.shouldResetPin)
    #expect(!viewModel.state.loginSuccess)
    #expect(!session.manager.isAuthenticated)
    expectNoErrors(viewModel)

    viewModel.onChatsUnreadableDismissed()
    #expect(!viewModel.state.chatsUnreadable)
    await session.settle()
  }

  @Test("should say the chats could not be read, with no session, when the file is damaged")
  func chatsDamaged() async {
    session.databaseLock.stub { $0.openForSession = { throw ChatsDamagedError() } }
    let viewModel = makeViewModel()

    viewModel.onPinChange("123456")
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.chatsDamaged)
    #expect(!viewModel.state.chatsUnreadable)
    #expect(viewModel.state.shouldResetPin)
    #expect(!viewModel.state.loginSuccess)
    #expect(!session.manager.isAuthenticated)
    expectNoErrors(viewModel)

    viewModel.onChatsDamagedDismissed()
    #expect(!viewModel.state.chatsDamaged)
    await session.settle()
  }

  @Test("should keep only the count of the digits, and check the PIN at the sixth")
  func pinLength() async {
    // Given
    let viewModel = makeViewModel()

    // When
    viewModel.onPinChange("123")
    await advanceUntilIdle(viewModel)

    // Then
    #expect(viewModel.state.pinLength == 3)
    #expect(validatePinUseCase.calls.isEmpty)
    #expect(!viewModel.state.description.contains("123"))

    // When the sixth digit is typed
    viewModel.onPinChange("123456")
    await advanceUntilIdle(viewModel)

    // Then
    #expect(validatePinUseCase.calls == [ValidatePinUseCase.Params(enteredPin: "123456")])
    #expect(viewModel.state.loginSuccess)
    await session.settle()
  }

  @Test(
    "should say how many attempts are left after a wrong PIN, and warn in the modal before the last",
    arguments: [
      (3, L10n.plural(.loginPinAttemptsRemaining, count: 3), false),
      (1, "", true),
      (0, L10n.string(.errorPinIncorrectRetry), false),
    ])
  func wrongPin(remainingAttempts: Int, message: String, showsModal: Bool) async {
    // Given
    validatePinUseCase.stub(.invalidPin)
    securityRepository.stubPinAttemptInfo {
      TestStreams.of(PinAttemptInfo(remainingAttempts: remainingAttempts))
    }
    let viewModel = makeViewModel()

    // When
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then - the digits are cleared, and the message or the modal says what is left
    #expect(viewModel.state.errorMessage == message)
    #expect(viewModel.state.showError == !message.isEmpty)
    #expect(viewModel.state.showWrongPinModal == showsModal)
    #expect(viewModel.state.pinLength == 0)
    #expect(viewModel.state.shouldResetPin)
    #expect(!viewModel.state.loginSuccess)

    // When the screen has cleared its digits
    viewModel.onPinResetHandled()

    // Then
    #expect(!viewModel.state.shouldResetPin)
  }

  @Test(
    "should say a PIN could not be checked, and clear the pad",
    arguments: [
      (
        ValidatePinUseCase.Result.ErrorType.authenticationFailed,
        L10nKey.errorAuthenticationFailedRetry
      ),
      (.validationError, .loginPinCheckFailed),
    ])
  func pinCheckFailed(errorType: ValidatePinUseCase.Result.ErrorType, key: L10nKey) async {
    // Given
    validatePinUseCase.stub(.error(errorType))
    let viewModel = makeViewModel()

    // When
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then - the text is on the pad, and the field starts clean
    #expect(viewModel.state.showError)
    #expect(viewModel.state.errorMessage == L10n.string(key))
    #expect(viewModel.state.pinLength == 0)
    #expect(viewModel.state.shouldResetPin)
  }

  @Test("should clear the pad and show the banner when the PIN check throws")
  func pinCheckThrows() async {
    validatePinUseCase.stub(throwing: KotlinException("keystore unavailable"))
    let viewModel = makeViewModel()

    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.pinLength == 0)
    #expect(viewModel.state.shouldResetPin)
    #expect(!viewModel.state.loginSuccess)
    #expect(errorHandler.errors.count == 1)
  }

  @Test(
    "should write the setup flag again once a PIN opens a vault whose profile cannot be read",
    arguments: [(false, 1), (true, 0)])
  func repairsTheSetupFlag(profileReadable: Bool, repairs: Int) async {
    if profileReadable {
      getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: false)))
    }
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.state.showPinInput)

    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.loginSuccess)
    #expect(repairSetupFlag.callCount == repairs)
    await session.settle()
  }

  @Test("while a join is pending a PIN opens without recovering or repairing setup")
  func pendingJoinIsLeftAlone() async {
    let viewModel = makeViewModel(isJoinPending: { true })
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.loginSuccess)
    #expect(recovery.recoveryCount == 0, "what the join filed is the join's to undo")
    #expect(repairSetupFlag.callCount == 0, "a half-joined install is not set up")
    await session.settle()
  }

  @Test("should count a lockout down once a second, then end it and clear the screen")
  func lockoutCountdown() async {
    // Given - fresh attempts at the start, then a lockout of 3 seconds, read on each tick
    let replies = Replies(
      PinAttemptInfo(),
      PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 3),
      PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 2),
      PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 1))
    securityRepository.stubPinAttemptInfo { TestStreams.of(replies.next()) }
    validatePinUseCase.stub(.lockedOut(remainingSeconds: 3))
    let viewModel = makeViewModel()
    await advanceUntilIdle(viewModel)

    // When - the PIN that starts the lockout
    viewModel.onPinChange(Self.pin)
    #expect(await runCurrent(viewModel, clock: clock))

    // Then - the lockout modal, and the time left
    #expect(viewModel.state.isLockedOut)
    #expect(viewModel.state.showWrongPinModal)
    #expect(!viewModel.state.showError)
    #expect(viewModel.state.lockoutTimeOnly == L10n.plural(.lockoutSeconds, count: 3))
    #expect(
      viewModel.state.lockoutMessage
        == L10n.string(.loginLockoutMessage, L10n.plural(.lockoutSeconds, count: 3)))

    // When a second passes
    clock.advance(by: FeatureConstants.countdownInterval)
    #expect(await runCurrent(viewModel, clock: clock))

    // Then
    #expect(viewModel.state.lockoutTimeOnly == L10n.plural(.lockoutSeconds, count: 2))
    #expect(clearExpiredLockoutUseCase.callCount == 0)

    // When the lockout reaches its last second
    clock.advance(by: FeatureConstants.countdownInterval)
    await advanceUntilIdle(viewModel)

    // Then - it is ended, once, and the screen is ready for the next PIN
    #expect(clearExpiredLockoutUseCase.callCount == 1)
    #expect(!viewModel.state.isLockedOut)
    #expect(!viewModel.state.showWrongPinModal)
    #expect(viewModel.state.lockoutMessage == "")
    #expect(viewModel.state.lockoutTimeOnly == "")
    #expect(viewModel.state.shouldResetPin)
    #expect(viewModel.state.remainingAttempts == FeatureConstants.maxPinAttempts)
    expectNoErrors(viewModel)
  }

  @Test("should retry the end of a lockout on the next tick when it cannot be stored")
  func lockoutThatCannotEndAtFirst() async {
    // Given - a lockout in its last second whose first end cannot be stored
    securityRepository.stubPinAttemptInfo {
      TestStreams.of(
        PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 1))
    }
    let failuresLeft = StateValue(1)
    clearExpiredLockoutUseCase.stub(answer: {
      if failuresLeft.value > 0 {
        failuresLeft.value -= 1
        throw KotlinException("store unavailable")
      }
    })
    let viewModel = makeViewModel()

    // When
    #expect(await runCurrent(viewModel, clock: clock))

    // Then - still locked out, the failure kept without a banner, and the countdown asleep until
    // its next tick rather than ended
    #expect(clearExpiredLockoutUseCase.callCount == 1)
    #expect(viewModel.state.isLockedOut)
    #expect(!viewModel.state.showWrongPinModal)
    #expect(viewModel.error != nil)
    #expect(errorHandler.errors.isEmpty)
    #expect(clock.sleeperCount == 1)

    // When a second passes
    clock.advance(by: FeatureConstants.countdownInterval)
    await advanceUntilIdle(viewModel)

    // Then - the retry ends the lockout and clears the screen for the next PIN
    #expect(clearExpiredLockoutUseCase.callCount == 2)
    #expect(!viewModel.state.isLockedOut)
    #expect(!viewModel.state.showWrongPinModal)
    #expect(viewModel.state.shouldResetPin)
    #expect(viewModel.state.remainingAttempts == FeatureConstants.maxPinAttempts)
  }

  @Test("should keep counting down while the attempts cannot be read, and end once they can")
  func lockoutWhoseAttemptsCannotBeRead() async {
    // Given - a lockout read at the start, then a store that fails on the first tick
    let replies = Replies<Result<PinAttemptInfo, KotlinException>>(
      .success(PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 5)),
      .failure(KotlinException("store unavailable")),
      .success(PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 1)))
    securityRepository.stubPinAttemptInfo {
      switch replies.next() {
      case .success(let info): TestStreams.of(info)
      case .failure(let error): TestStreams.failing(error)
      }
    }
    let viewModel = makeViewModel()

    // When
    #expect(await runCurrent(viewModel, clock: clock))

    // Then - the failed tick leaves the countdown asleep, not ended
    #expect(viewModel.state.isLockedOut)
    #expect(viewModel.error != nil)
    #expect(clock.sleeperCount == 1)
    #expect(clearExpiredLockoutUseCase.callCount == 0)

    // When a second passes
    clock.advance(by: FeatureConstants.countdownInterval)
    await advanceUntilIdle(viewModel)

    // Then
    #expect(clearExpiredLockoutUseCase.callCount == 1)
    #expect(!viewModel.state.isLockedOut)
    #expect(!viewModel.state.showWrongPinModal)
  }

  @Test("should follow the attempts again at the next start once they could not be read")
  func attemptsFollowedAgainAfterAFailure() async {
    // Given - a screen made on a locked phone, whose Keychain answers after the unlock
    securityRepository.stubPinAttemptInfo {
      TestStreams.failing(KotlinException("store unavailable"))
    }
    let viewModel = makeViewModel()
    #expect(await runCurrent(viewModel, clock: clock))
    #expect(!viewModel.state.isLockedOut)

    // When
    securityRepository.stubPinAttemptInfo {
      TestStreams.of(
        PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 125))
    }
    viewModel.start()
    #expect(await runCurrent(viewModel, clock: clock))

    // Then
    #expect(viewModel.state.isLockedOut)
  }

  @Test("should refuse the biometric prompt while locked out")
  func biometricsWhileLockedOut() async {
    // Given - a screen that opens on a lockout
    securityRepository.stubPinAttemptInfo {
      TestStreams.of(
        PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 125))
    }
    session.manager.setSetupCompletedState(true)
    let viewModel = makeViewModel()
    #expect(await runCurrent(viewModel, clock: clock))
    #expect(viewModel.state.isLockedOut)

    // When - the fingerprint button
    viewModel.requestBiometricAuthentication()
    await letQueuedWorkRun()

    // Then - no prompt, no session
    #expect(vault.calls.isEmpty)
    #expect(!viewModel.state.loginSuccess)
    #expect(!session.manager.isAuthenticated)
    viewModel.clear()
  }

  @Test("should hand on each unlock itself, by PIN or by biometrics", arguments: [true, false])
  func handsOnTheUnlock(isPin: Bool) async {
    session.manager.setSetupCompletedState(true)
    var unlocks = 0
    let viewModel = makeViewModel(onUnlocked: { unlocks += 1 })

    if isPin { viewModel.onPinChange("123456") } else { viewModel.requestBiometricAuthentication() }
    await advanceUntilIdle(viewModel)

    #expect(unlocks == 1)
    await session.settle()
  }

  @Test("should act on a login success once, and drop one left from an earlier login on appearing")
  func loginSuccessIsOneShot() async {
    // Given - a biometric login that went through
    session.manager.setSetupCompletedState(true)
    let viewModel = makeViewModel()
    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.state.loginSuccess)

    // When - the screen navigates on it, and is told again
    var navigations = 0
    LoginSuccessHandoff.handle(loginSuccess: true, viewModel: viewModel) { navigations += 1 }
    LoginSuccessHandoff.handle(loginSuccess: viewModel.state.loginSuccess, viewModel: viewModel) {
      navigations += 1
    }

    // Then - one navigation, and the event is consumed
    #expect(navigations == 1)
    #expect(!viewModel.state.loginSuccess)
    // The pad goes as the screen navigates
    viewModel.forgetTypedPin()

    // Given - the same view model with a success the screen never consumed
    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.state.loginSuccess)

    // When - a later lock shows the screen with it again
    viewModel.onScreenAppeared()

    // Then - the stale success is dropped, so the screen asks for the PIN or a biometric again
    #expect(!viewModel.state.loginSuccess)
    await advanceUntilIdle(viewModel)
    #expect(!viewModel.state.loginSuccess)
    await session.settle()
  }

  @Test("should show the lockout state, with no modal, when the screen opens on a lockout")
  func startOnALockout() async {
    // Given
    securityRepository.stubPinAttemptInfo {
      TestStreams.of(
        PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 125))
    }
    let viewModel = makeViewModel()

    // When
    #expect(await runCurrent(viewModel, clock: clock))

    // Then - no modal, the time left in whole minutes, and one countdown asleep
    #expect(viewModel.state.isLockedOut)
    #expect(!viewModel.state.showWrongPinModal)
    #expect(viewModel.state.lockoutTimeOnly == L10n.plural(.lockoutMinutes, count: 2))
    #expect(viewModel.state.remainingAttempts == 0)
    #expect(clock.sleeperCount == 1)

    // When the screen starts it again
    viewModel.start()
    #expect(await runCurrent(viewModel, clock: clock))

    // Then - nothing new runs
    #expect(clock.sleeperCount == 1)
    #expect(securityRepository.calls.filter { $0 == .other("getPinAttemptInfo") }.count == 2)

    // When the modal, raised by a PIN, is closed during the lockout
    viewModel.onWrongPinModalDismissed()

    // Then - the digits stay as they are
    #expect(!viewModel.state.showWrongPinModal)
    #expect(!viewModel.state.shouldResetPin)
    viewModel.clear()
  }

  @Test(
    "should say the lockout's time left in seconds, minutes or hours",
    arguments: [
      (Int64(0), ""), (1, ""), (2, L10n.plural(.lockoutSeconds, count: 2)),
      (59, L10n.plural(.lockoutSeconds, count: 59)), (60, L10n.plural(.lockoutMinutes, count: 1)),
      (3_599, L10n.plural(.lockoutMinutes, count: 59)),
      (3_600, L10n.plural(.lockoutHours, count: 1)),
      (7_300, L10n.plural(.lockoutHours, count: 2)),
    ] as [(Int64, String)])
  func formatLockoutTime(seconds: Int64, expected: String) {
    #expect(LogInViewModel.formatLockoutTime(seconds) == expected)
  }

  @Test(
    "should read each rung of the lockout ladder as its time left in the first second, as the modal shows it",
    arguments: [
      // The rungs of `PinAttemptManager.lockoutDurations`, a second in: 1 minute, 5 minutes,
      // 30 minutes, an hour and a day
      (Int64(59), L10n.plural(.lockoutSeconds, count: 59)),
      (299, L10n.plural(.lockoutMinutes, count: 4)),
      (1_799, L10n.plural(.lockoutMinutes, count: 29)),
      (3_599, L10n.plural(.lockoutMinutes, count: 59)),
      (86_399, L10n.plural(.lockoutHours, count: 23)),
    ] as [(Int64, String)])
  func lockoutLadderReadings(secondsLeft: Int64, expected: String) {
    #expect(LogInViewModel.formatLockoutTime(secondsLeft) == expected)
  }

  @Test("should describe the state by its counts and flags")
  func description() {
    let state = LogInUiState(isLoading: false, pinLength: 4)

    #expect(state.description.contains("pinLength: 4"))
    #expect(state.debugDescription == state.description)
  }

  @Test("should switch to the PIN layout with nothing typed")
  func switchToPin() async {
    // Given - a prompt the user cancelled
    vault.stub { $0.prepareUnlock = { .cancelled } }
    let viewModel = makeViewModel()
    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)

    // When
    viewModel.switchToPin()

    // Then
    #expect(viewModel.state.showPinInput)
    #expect(viewModel.state.pinLength == 0)
    #expect(!viewModel.state.showError)
  }

  // MARK: - Fixtures

  /// `isAuthenticated` and whether the key gate is open, at one moment.
  struct AuthenticatedAndGate: Equatable, Sendable {
    let authenticated: Bool
    let gateOpen: Bool

    init(_ authenticated: Bool, _ gateOpen: Bool) {
      self.authenticated = authenticated
      self.gateOpen = gateOpen
    }
  }

  /// The view model as Android's test builds it, started as Android's `init` starts it.
  func makeViewModel(
    usesFaceID: Bool = false,
    untilAppIsActive: @escaping @MainActor () async -> Void = {},
    isAppActive: @escaping @MainActor () -> Bool = { true },
    onUnlocked: @escaping @MainActor () -> Void = {},
    isJoinPending: @escaping @Sendable () async -> Bool = { false }
  ) -> LogInViewModel {
    let viewModel = LogInViewModel(
      getLockScreenProfileUseCase: getLockScreenProfileUseCase,
      validatePinUseCase: validatePinUseCase,
      getPinAttemptInfoUseCase: GetPinAttemptInfoUseCase(securityRepository: securityRepository),
      clearExpiredLockoutUseCase: clearExpiredLockoutUseCase,
      setBiometricsEnabledUseCase: setBiometricsEnabled,
      biometricVault: vault,
      authStateManager: session.manager,
      recoverInterruptedRestore: RecoverInterruptedRestoreUseCase(recovery: recovery),
      repairSetupFlag: repairSetupFlag,
      isJoinPending: isJoinPending,
      pads: pads,
      isOverCall: false,
      globalErrorHandler: errorHandler,
      clock: clock,
      usesFaceID: { usesFaceID },
      untilAppIsActive: untilAppIsActive,
      isAppActive: isAppActive,
      onUnlocked: onUnlocked
    )
    viewModel.start()
    return viewModel
  }

  /// Signs in the way a returning user does, then locks at the deadline. The close starts at once
  /// and stops in Navia's close, holding the session's moves until `naviaClosing` opens.
  func lockWithTheCloseRunning() async throws {
    try await session.signIn()
    #expect(session.manager.onLocked())
    let naviaRepository = session.naviaRepository
    #expect(await waitUntil { naviaRepository.calls.contains(.close) })
    #expect(!session.manager.isAuthenticated)
  }

  /// Records `isAuthenticated` and whether the key gate is open at the moment `loginSuccess` first
  /// turns true, as the chat list sees it: its screens read the database, whose key the gate lets
  /// through. Each change of the state is caught as it is made, before the next line of the job
  /// runs.
  func recordAuthenticatedAtLoginSuccess(_ viewModel: LogInViewModel)
    -> StateValue<[AuthenticatedAndGate]>
  {
    let seen = StateValue<[AuthenticatedAndGate]>([])
    track(viewModel, into: seen)
    return seen
  }

  func track(_ viewModel: LogInViewModel, into seen: StateValue<[AuthenticatedAndGate]>) {
    let manager = session.manager
    let keyGate = session.keyGate
    withObservationTracking {
      _ = viewModel.state
    } onChange: {
      // Called as the state is about to change, inside the job's step that changes it.
      let snapshot = AuthenticatedAndGate(manager.isAuthenticated, keyGate.isOpen)
      Task { @MainActor [self] in
        if viewModel.state.loginSuccess {
          if seen.value.isEmpty { seen.value = [snapshot] }
        } else {
          track(viewModel, into: seen)
        }
      }
    }
  }

  /// Android's `advanceUntilIdle()`: the view model's jobs, then the manager's.
  func advanceUntilIdle(_ viewModel: LogInViewModel) async {
    #expect(await NyxTestSupport.advanceUntilIdle(viewModel, clock: clock))
    await session.settle()
  }

  /// How many times the vault was asked to show the prompt.
  var prepareCount: Int {
    vault.calls.filter { if case .prepareUnlock = $0 { true } else { false } }.count
  }

  /// Lets the work queued on the main actor run, for the checks that something has not happened.
}
