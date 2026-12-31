import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import Observation
import Testing

@testable import FeatureLock

/// The tests of `LogInViewModelTests` on the biometric block.
extension LogInViewModelTests {
  // MARK: The biometric block

  @Test("should offer the biometric prompt only when the vault has a biometric block")
  func promptNeedsABlock() async {
    // Given - biometrics are on, but the vault has no block yet
    vault.stub { $0.hasBlock = { false } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the PIN pad, no prompt
    #expect(viewModel.state.showPinInput)
    #expect(!viewModel.state.isLoading)
    #expect(vault.calls == [.hasBlock])
    expectNoErrors(viewModel)
  }

  @Test("should hand the vault the prompt's reason and cancel title, and keep the PIN pad hidden")
  func promptTexts() async {
    // Given - the user cancels the prompt
    vault.stub { $0.prepareUnlock = { .cancelled } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then
    #expect(
      vault.calls == [
        .hasBlock,
        .prepareUnlock(
          reason: DeviceBiometry.currentText(
            named: .biometricsPromptReasonDevice, generic: .biometricsPromptSubtitle),
          cancelTitle: L10n.string(.biometricsPromptCancel)),
      ])
    #expect(!viewModel.state.showPinInput)
    #expect(!viewModel.state.loginSuccess)
    #expect(!session.manager.isAuthenticated)
    expectNoErrors(viewModel)
  }

  @Test("should log in with the keys the vault read, and open the session")
  func biometricLogin() async {
    // Given
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then
    #expect(viewModel.state.loginSuccess)
    #expect(session.manager.isAuthenticated)
    #expect(vault.calls.filter { $0 == .unlock }.count == 1)
    #expect(setBiometricsEnabled.calls.isEmpty)
    expectNoErrors(viewModel)
  }

  @Test(
    "should show the PIN pad, turn biometrics off and drop the block when the biometric key was invalidated"
  )
  func invalidatedAtThePrompt() async {
    // Given - a new fingerprint was enrolled on the device
    vault.stub { $0.prepareUnlock = { .invalidated } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - no login loop: biometrics are off, the block is gone and the PIN pad says why
    let state = viewModel.state
    #expect(state.showPinInput)
    #expect(!state.biometricsEnabled)
    #expect(state.showError)
    #expect(
      state.errorMessage
        == DeviceBiometry.currentText(
          named: .loginBiometricInvalidatedNoticeDevice, generic: .loginBiometricInvalidatedNotice))
    #expect(setBiometricsEnabled.calls == [.init(enabled: false)])
    #expect(vault.calls.filter { $0 == .removeBlock }.count == 1)
    #expect(!session.manager.isAuthenticated)
    expectNoErrors(viewModel)
  }

  @Test("should lock a session the PIN opened over a setup flag the start check restored")
  func locksAfterALostFlag() async throws {
    // Given - the start check found a committed vault and marked the setup complete, whatever
    // the lost flag said
    session.manager.setSetupCompletedState(true)
    naviaClosing.open()
    vault.stub { $0.hasBlock = { false } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: false)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)
    #expect(viewModel.state.loginSuccess)
    await session.settle()

    // When
    let locked = session.manager.onLocked()
    await session.settle()

    // Then - the lock ran: the keys and the database are closed
    #expect(locked)
    #expect(!session.keyGate.isOpen)
    #expect(session.databaseLock.calls.contains(.closeForLock))
  }

  @Test("should not enrol a new block at the PIN login that follows an invalidation")
  func noEnrolAfterAnInvalidation() async {
    // Given - the flag is set and the item is gone (hasBlock is the flag, prepareUnlock the
    // item), so the screen reaches the invalidation and not the enrolment
    session.manager.setSetupCompletedState(true)
    vault.stub { $0.prepareUnlock = { .invalidated } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // When - the PIN
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then - in, with biometrics off and no block made
    #expect(viewModel.state.loginSuccess)
    #expect(!viewModel.state.biometricsEnabled)
    #expect(!vault.calls.contains(.enrol))
    #expect(setBiometricsEnabled.calls == [.init(enabled: false)])
  }

  @Test("should do the same when the key is invalidated between the prompt and the unlock")
  func invalidatedAtTheUnlock() async {
    // Given
    vault.stub { $0.unlock = { .invalidated } }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - no session, the PIN pad, biometrics off
    #expect(!viewModel.state.loginSuccess)
    #expect(viewModel.state.showPinInput)
    #expect(!viewModel.state.biometricsEnabled)
    #expect(setBiometricsEnabled.calls == [.init(enabled: false)])
    #expect(vault.calls.filter { $0 == .removeBlock }.count == 1)
    #expect(!session.manager.isAuthenticated)
  }

  @Test("should fall back to the PIN pad and keep biometrics on when the vault cannot be unlocked")
  func unlockError() async {
    // Given
    vault.stub { $0.unlock = { .error } }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then
    #expect(!viewModel.state.loginSuccess)
    #expect(viewModel.state.showPinInput)
    #expect(viewModel.state.biometricsEnabled)
    #expect(setBiometricsEnabled.calls.isEmpty)
    #expect(!vault.calls.contains(.removeBlock))
    #expect(!session.manager.isAuthenticated)
  }

  @Test(
    "should say that the biometric unlock failed, by sensor, and show no message after a cancel",
    arguments: [(false, L10nKey.biometricFailedUsePin), (true, L10nKey.faceIdFailedUsePin)])
  func unlockErrorMessage(usesFaceID: Bool, key: L10nKey) async {
    // Given - the Keychain read fails after the prompt passed
    vault.stub { $0.unlock = { .error } }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel(usesFaceID: usesFaceID)

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the PIN pad with the message
    #expect(viewModel.state.showPinInput)
    #expect(viewModel.state.showError)
    #expect(viewModel.state.errorMessage == L10n.string(key))
  }

  @Test("should not log in, and show the PIN pad, when the prompt could not be prepared")
  func promptUnavailable() async {
    // Given - the Keychain or the prompt failed, or the block is gone
    vault.stub { $0.prepareUnlock = { .unavailable(mayPass: false) } }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then
    #expect(!viewModel.state.loginSuccess)
    #expect(viewModel.state.showPinInput)
    #expect(viewModel.state.biometricsEnabled)
    #expect(!vault.calls.contains(.unlock))
    #expect(!session.manager.isAuthenticated)
    #expect(setBiometricsEnabled.calls.isEmpty)
  }

  @Test("should leave the screen as it is when the prompt is cancelled")
  func promptCancelled() async {
    // Given
    vault.stub { $0.prepareUnlock = { .cancelled } }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the fingerprint screen, with its button
    #expect(viewModel.state.biometricsEnabled)
    #expect(!viewModel.state.showPinInput)
    #expect(!viewModel.state.showError)
    #expect(viewModel.state.errorMessage.isEmpty)
    #expect(!viewModel.state.loginSuccess)
    #expect(!vault.calls.contains(.unlock))
    expectNoErrors(viewModel)
  }

  @Test(
    "should raise one enrolment after a PIN login when biometrics are on and the block is missing")
  func enrolAfterPin() async {
    // Given - biometrics on, no block yet
    vault.stub { $0.hasBlock = { false } }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // When - the PIN
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then - the keys are wrapped once, biometrics stay on, and the login goes on
    #expect(vault.calls.filter { $0 == .enrol }.count == 1)
    #expect(viewModel.state.loginSuccess)
    #expect(viewModel.state.biometricsEnabled)
    #expect(session.manager.isAuthenticated)
    #expect(setBiometricsEnabled.calls.isEmpty)
    expectNoErrors(viewModel)
  }

  @Test("should enrol after the session is open, with the keys the PIN loaded")
  func enrolAfterTheSessionStart() async {
    // Given - whether the session was open when the enrolment ran
    let authenticatedAtEnrol = StateValue<[Bool]>([])
    let manager = session.manager
    vault.stub { $0.hasBlock = { false } }
    vault.stub {
      $0.enrol = { authenticatedAtEnrol.value += [manager.isAuthenticated] }
    }
    manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // When
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then
    #expect(authenticatedAtEnrol.value == [true])
    #expect(viewModel.state.loginSuccess)
  }

  @Test("should turn biometrics off and go on, as Android does, when the enrolment fails")
  func failedEnrolTurnsBiometricsOffAndGoesOn() async {
    // Given - biometrics on, no block, and a block that cannot be made
    vault.stub { $0.hasBlock = { false } }
    vault.stub { $0.enrol = { throw TestFailure("keychain") } }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // When - the PIN
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then - Android's `declineBiometricEnrol`: the preference off, the block removed, the login
    // on, and nothing said
    #expect(viewModel.state.loginSuccess)
    #expect(!viewModel.state.biometricsEnabled)
    #expect(setBiometricsEnabled.calls == [.init(enabled: false)])
    #expect(vault.calls.contains(.removeBlock))
    #expect(!viewModel.state.showError)
    expectNoErrors(viewModel)
  }

  @Test("should raise the enrolment once, not at every PIN")
  func enrolOnlyWhenTheBlockIsMissing() async {
    // Given - biometrics on and a block, and the user who ignores the fingerprint
    vault.stub { $0.prepareUnlock = { .cancelled } }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // When - the PIN
    viewModel.switchToPin()
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then - the block exists, so there is nothing to enrol
    #expect(viewModel.state.loginSuccess)
    #expect(!vault.calls.contains(.enrol))
  }

  @Test("should enrol once even when the PIN is typed twice")
  func enrolIsDueOnce() async {
    // Given - a missing block, and a first PIN that was wrong
    vault.stub { $0.hasBlock = { false } }
    session.manager.setSetupCompletedState(true)
    validatePinUseCase.stub(.invalidPin)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)
    #expect(!vault.calls.contains(.enrol), "a wrong PIN enrols nothing")

    // When - the right one, then the screen appears again and the PIN is typed once more
    let keyGate = session.keyGate
    validatePinUseCase.stub(answer: { _ in
      keyGate.load(.testKeys())
      return .success
    })
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then
    #expect(vault.calls.filter { $0 == .enrol }.count == 1)
    #expect(viewModel.state.loginSuccess)
  }

  @Test("should turn biometrics off and go on to the chat list when the keys cannot be wrapped")
  func enrolFailureTurnsBiometricsOff() async {
    // Given
    vault.stub {
      $0.hasBlock = { false }
      $0.enrol = { throw TestFailure("keychain: secret-detail") }
    }
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // When
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then - the login is not held up, biometrics are off, and a block that may be half made goes
    #expect(viewModel.state.loginSuccess)
    #expect(!viewModel.state.biometricsEnabled)
    #expect(setBiometricsEnabled.calls == [.init(enabled: false)])
    #expect(vault.calls.contains(.removeBlock))
    expectNoErrors(viewModel)
  }

  @Test("should go on to the chat list when biometrics cannot even be switched off")
  func enrolFailureWithFailingFlag() async {
    // Given
    vault.stub {
      $0.hasBlock = { false }
      $0.enrol = { throw TestFailure("keychain") }
    }
    setBiometricsEnabled.stub(throwing: TestFailure("preferences"))
    session.manager.setSetupCompletedState(true)
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // When
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)

    // Then - the failure is kept on the view model and shown in the banner, and the session is
    // open all the same
    #expect(session.manager.isAuthenticated)
    #expect(viewModel.error != nil)
    #expect(errorHandler.errors.count == 1)
  }

  @Test("should open the biometric prompt by itself when biometrics are on")
  func promptOpensByItself() async {
    // Given - a user who unlocks with biometrics
    vault.stub { $0.prepareUnlock = { .cancelled } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    // When - the screen loads the profile
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the prompt opened without a tap on the fingerprint button
    #expect(prepareCount == 1)
  }

  @Test("should not open the biometric prompt by itself during a lockout the stream has not told")
  func promptStaysShutDuringALockout() async {
    securityRepository.stubPinAttemptInfo {
      TestStreams.of(
        PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 125))
    }
    vault.stub { $0.prepareUnlock = { .cancelled } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()

    viewModel.loadUserData()
    // The lockout's countdown never ends on its own: run what is due and stop at its sleep
    #expect(await runCurrent(viewModel, clock: clock))

    #expect(prepareCount == 0)
  }

  @Test("should not reopen the biometric prompt by itself once it was dismissed")
  func promptNotReopened() async {
    // Given - the prompt opened by itself and the user dismissed it
    vault.stub { $0.prepareUnlock = { .cancelled } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // When - the profile loads again
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the prompt stays closed; the fingerprint button still opens it
    #expect(prepareCount == 1)
    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)
    #expect(prepareCount == 2)

    // And the next visit to the screen offers it again by itself
    viewModel.onScreenAppeared()
    await advanceUntilIdle(viewModel)
    #expect(prepareCount == 3)
  }

  @Test("should not open the biometric prompt when biometrics are off")
  func noPromptWithBiometricsOff() async {
    // Given - a user who unlocks with the PIN only
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: false)))
    let viewModel = makeViewModel()

    // When - the screen loads the profile
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    // Then - the PIN pad shows and the vault is not asked
    #expect(viewModel.state.showPinInput)
    #expect(vault.calls.isEmpty)
  }

  @Test("should not open the biometric prompt by itself during a lockout")
  func noPromptDuringALockout() async {
    // Given - a screen that opens on a lockout, for a user who unlocks with biometrics
    securityRepository.stubPinAttemptInfo {
      TestStreams.of(
        PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 125))
    }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    #expect(await runCurrent(viewModel, clock: clock))
    #expect(viewModel.state.isLockedOut)

    // When
    viewModel.loadUserData()
    await letQueuedWorkRun()

    // Then - the fingerprint screen without a prompt
    #expect(!vault.calls.contains { if case .prepareUnlock = $0 { true } else { false } })
    #expect(!viewModel.state.showPinInput)
    viewModel.clear()
  }

  @Test("should end quietly when the screen goes while the prompt is up")
  func screenGoesWithThePrompt() async {
    // Given - a prompt that never answers
    vault.stub {
      $0.prepareUnlock = {
        do { try await awaitCancellation() } catch { return .cancelled }
      }
    }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    let vault = vault
    #expect(await waitUntil { vault.calls.count == 2 })

    // When
    viewModel.clear()
    await letQueuedWorkRun()

    // Then - nothing was reported, and no session started
    #expect(errorHandler.errors.isEmpty)
    #expect(!viewModel.state.loginSuccess)
    #expect(!session.manager.isAuthenticated)
  }
}
