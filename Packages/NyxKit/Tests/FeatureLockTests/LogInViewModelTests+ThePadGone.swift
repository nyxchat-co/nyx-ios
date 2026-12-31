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
    await letQueuedWorkRun()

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
    await letQueuedWorkRun()

    #expect(prepareCount == 1)

    prompt.open()
    await advanceUntilIdle(viewModel)
    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
  }
}
