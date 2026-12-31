import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureLock

extension LogInViewModelTests {
  @Test(
    "a check that ends after its PIN pad has gone opens no session and leaves no keys",
    arguments: [false, true])
  func theCheckOfAGonePad(biometric: Bool) async {
    let check = TestGate()
    let keys = UnwrappedKeys.testKeys()
    let keyGate = session.keyGate
    validatePinUseCase.stub(answer: { _ in
      try await check.wait()
      keyGate.load(keys)
      return .success
    })
    vault.stub {
      $0.unlock = {
        try? await check.wait()
        keyGate.load(keys)
        return .success
      }
    }
    let viewModel = makeViewModel()
    if biometric {
      viewModel.requestBiometricAuthentication()
    } else {
      viewModel.onPinChange(Self.pin)
    }
    let vault = vault
    let validate = validatePinUseCase
    #expect(
      await waitUntil { biometric ? vault.calls.contains(.unlock) : !validate.calls.isEmpty })

    viewModel.forgetTypedPin()
    check.open()
    await advanceUntilIdle(viewModel)

    #expect(!viewModel.state.loginSuccess)
    #expect(viewModel.state.pinLength == 0)
    #expect(!session.manager.isAuthenticated)
    #expect(!keyGate.isOpen)
    #expect(keys.isZero)
    // The check itself ran, so the attempt it counted stands
    #expect(validatePinUseCase.calls.count == (biometric ? 0 : 1))
    expectNoErrors(viewModel)
  }

  @Test("a second request while a prompt is under way raises no second one")
  func secondPrompt() async {
    let prompt = TestGate()
    vault.stub {
      $0.prepareUnlock = {
        try? await prompt.wait()
        return .cancelled
      }
    }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.requestBiometricAuthentication()
    viewModel.requestBiometricAuthentication()
    viewModel.loadUserData()
    let vault = vault
    #expect(await waitUntil { vault.calls.contains(.hasBlock) })
    #expect(await waitUntil { prepareCount == 1 })
    await letQueuedWorkRun()

    #expect(prepareCount == 1)

    prompt.open()
    await advanceUntilIdle(viewModel)
    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
  }

  @Test("the prompt of a pad that goes is taken down, and the next pad raises its own")
  func promptOfAGonePad() async {
    let prompt = TestGate()
    let takenDown = StateValue(false)
    vault.stub {
      $0.prepareUnlock = {
        // The first prompt stays up until it is taken down
        await withTaskCancellationHandler {
          try? await prompt.wait()
        } onCancel: {
          takenDown.value = true
        }
        return .ready(FakeBiometricVault.Grant())
      }
    }
    let viewModel = makeViewModel()
    viewModel.requestBiometricAuthentication()
    #expect(await waitUntil { prepareCount == 1 })

    viewModel.forgetTypedPin()

    #expect(await waitUntil { takenDown.value })
    // The next pad does not wait for the old prompt to have come down
    viewModel.requestBiometricAuthentication()
    #expect(await waitUntil { prepareCount == 2 })
    prompt.open()
    await advanceUntilIdle(viewModel)
  }

  @Test("a prompt that answers after its pad has gone reads no keys")
  func answerOfAGonePad() async {
    let prompt = TestGate()
    vault.stub {
      $0.prepareUnlock = {
        try? await prompt.wait()
        return .ready(FakeBiometricVault.Grant())
      }
    }
    let viewModel = makeViewModel()
    viewModel.requestBiometricAuthentication()
    #expect(await waitUntil { prepareCount == 1 })

    viewModel.forgetTypedPin()
    prompt.open()
    await advanceUntilIdle(viewModel)

    #expect(!vault.calls.contains(.unlock))
    #expect(!viewModel.state.loginSuccess)
  }

  @Test(
    "a wrong PIN of a gone pad leaves no message for the next one, and a lockout still shows",
    arguments: [false, true])
  func wrongPinOfAGonePad(lockedOut: Bool) async {
    let check = TestGate()
    validatePinUseCase.stub(answer: { _ in
      try await check.wait()
      return lockedOut ? .lockedOut(remainingSeconds: 30) : .invalidPin
    })
    let viewModel = makeViewModel()
    viewModel.onPinChange(Self.pin)
    let validate = validatePinUseCase
    #expect(await waitUntil { !validate.calls.isEmpty })
    if lockedOut {
      // The countdown reads the stored lockout
      securityRepository.stubPinAttemptInfo {
        TestStreams.of(
          PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 30))
      }
    }

    viewModel.forgetTypedPin()
    check.open()
    if lockedOut {
      // Its countdown runs until the lockout ends
      #expect(await waitUntil { viewModel.state.showWrongPinModal })
    } else {
      await advanceUntilIdle(viewModel)
    }

    #expect(!viewModel.state.showError)
    #expect(viewModel.state.errorMessage.isEmpty)
    #expect(viewModel.state.isLockedOut == lockedOut)
    #expect(viewModel.state.showWrongPinModal == lockedOut)
    viewModel.clear()
  }

  @Test("the message of a pad does not show on the next one")
  func messageLeftByAPad() async {
    validatePinUseCase.stub(answer: { _ in .invalidPin })
    let viewModel = makeViewModel()
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)
    #expect(viewModel.state.showError)

    viewModel.forgetTypedPin()

    #expect(!viewModel.state.showError)
    #expect(viewModel.state.errorMessage.isEmpty)
  }

  @Test("a PIN typed while another check runs leaves the pad empty")
  func droppedCheck() async {
    let check = TestGate()
    validatePinUseCase.stub(answer: { _ in
      try await check.wait()
      return .invalidPin
    })
    let viewModel = makeViewModel()
    viewModel.onPinChange(Self.pin)
    viewModel.forgetTypedPin()

    viewModel.onPinChange(Self.pin)

    #expect(viewModel.state.pinLength == 0)
    #expect(viewModel.state.shouldResetPin)
    check.open()
    await advanceUntilIdle(viewModel)
    #expect(validatePinUseCase.calls.count == 1)
  }

  @Test(
    "a session the app lock closes as it starts is no login",
    arguments: [false, true])
  func closedAsItStarts(biometric: Bool) async {
    let manager = session.manager
    manager.onSessionStarted { manager.onLocked() }
    // The lock's close is not the test's to hold
    naviaClosing.open()
    let gate = session.keyGate
    validatePinUseCase.stub(answer: { _ in
      gate.load(.testKeys())
      return .success
    })
    vault.stub {
      $0.unlock = {
        gate.load(.testKeys())
        return .success
      }
    }
    let viewModel = makeViewModel()

    if biometric {
      viewModel.requestBiometricAuthentication()
    } else {
      viewModel.onPinChange(Self.pin)
    }
    await advanceUntilIdle(viewModel)

    #expect(!viewModel.state.loginSuccess)
    #expect(viewModel.state.pinLength == 0)
    expectNoErrors(viewModel)
  }
}
