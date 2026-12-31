import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureLock

/// The PIN pad's biometric key, the one more prompt after a passing refusal, and what keeps a
/// prompt off a PIN that is under way.
extension LogInViewModelTests {
  // MARK: - The key on the pad

  @Test("the pad has the sensor's key after Use PIN instead", arguments: [false, true])
  func keyAfterUsePinInstead(usesFaceID: Bool) async {
    vault.stub { $0.prepareUnlock = { .cancelled } }
    let viewModel = makeViewModel(usesFaceID: usesFaceID)
    await load(viewModel)

    viewModel.switchToPin()

    #expect(viewModel.state.showPinInput)
    #expect(viewModel.state.offeredBiometry == (usesFaceID ? .faceID : .touchID))
  }

  @Test("the pad has no key with biometrics off or with no block", arguments: [false, true])
  func noKey(biometricsEnabled: Bool) async {
    vault.stub { $0.hasBlock = { false } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: biometricsEnabled)))
    let viewModel = makeViewModel()

    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.offeredBiometry == nil)
  }

  @Test(
    "turning off an invalidated key finishes whole, without its key on the pad meanwhile",
    arguments: [Interruption.aDigit, .theAppLeft, .theViewModelCleared])
  func invalidationFinishesWhole(interruption: Interruption) async {
    let flag = TestGate()
    setBiometricsEnabled.stub(answer: { _ in
      try await flag.wait()
      return .success
    })
    vault.stub { $0.prepareUnlock = { .invalidated } }
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    let viewModel = makeViewModel()
    viewModel.loadUserData()
    let flags = setBiometricsEnabled
    #expect(await waitUntil { !flags.calls.isEmpty })
    #expect(viewModel.state.offeredBiometry == nil)

    switch interruption {
    case .aDigit: viewModel.onPinChange("1")
    case .theAppLeft: viewModel.onAppLeft()
    case .theViewModelCleared: viewModel.clear()
    default: Issue.record("not an interruption of the turning off")
    }
    flag.open()
    let vault = vault
    #expect(await waitUntil { vault.calls.contains(.removeBlock) })
    #expect(await waitUntil { !viewModel.state.errorMessage.isEmpty })

    #expect(
      viewModel.state.errorMessage
        == DeviceBiometry.currentText(
          named: .loginBiometricInvalidatedNoticeDevice, generic: .loginBiometricInvalidatedNotice))
    #expect(viewModel.state.showPinInput)
    #expect(!viewModel.state.biometricsEnabled)
  }

  // MARK: - A refused tap

  @Test(
    "a refused tap says on the pad that the sensor did not work",
    arguments: [(false, L10nKey.biometricFailedUsePin), (true, L10nKey.faceIdFailedUsePin)])
  func refusedTap(usesFaceID: Bool, key: L10nKey) async {
    vault.stub { $0.prepareUnlock = { .cancelled } }
    let viewModel = makeViewModel(usesFaceID: usesFaceID)
    await load(viewModel)
    vault.stub { $0.prepareUnlock = { .unavailable(mayPass: true) } }

    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.showPinInput)
    #expect(viewModel.state.showError)
    #expect(viewModel.state.errorMessage == L10n.string(key))
    // The person asked: no quiet try follows the answer
    #expect(prepareCount == 2)
  }

  // MARK: - The second try

  @Test("a passing refusal is tried once more, a moment later, and the login goes on")
  func secondTry() async {
    refuse(mayPass: true)
    let viewModel = makeViewModel()
    await loadUpToTheWait(viewModel)
    #expect(prepareCount == 1)
    vault.stub { $0.prepareUnlock = { .ready(FakeBiometricVault.Grant()) } }

    clock.advance(by: FeatureConstants.biometricSecondTryDelay - .milliseconds(1))
    await letQueuedWorkRun()
    #expect(prepareCount == 1)
    clock.advance(by: .milliseconds(1))
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
    #expect(viewModel.state.loginSuccess)
  }

  @Test(
    "the second try happens once, quietly, and a refusal the person has to lift gets none",
    arguments: [(true, 2), (false, 1)])
  func secondTryOnce(mayPass: Bool, prompts: Int) async {
    refuse(mayPass: mayPass)
    let viewModel = makeViewModel()

    await load(viewModel)

    #expect(prepareCount == prompts)
    #expect(viewModel.state.showPinInput)
    #expect(viewModel.state.offeredBiometry != nil)
    #expect(!viewModel.state.showError)
  }

  @Test("the second try waits until the app is active")
  func secondTryWaitsForTheApp() async {
    refuse(mayPass: true)
    let active = TestGate()
    let viewModel = makeViewModel(untilAppIsActive: { try? await active.wait() })
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    viewModel.loadUserData()
    #expect(await waitUntil { prepareCount == 1 })
    await letQueuedWorkRun()
    #expect(clock.sleeperCount == 0)

    active.open()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
  }

  @Test(
    "a waiting second try is dropped",
    arguments: [
      Interruption.aDigit, .aDigitErased, .thePadGone, .aLockout, .anotherPrompt,
    ])
  func secondTryDropped(interruption: Interruption) async {
    refuse(mayPass: true)
    let viewModel = makeViewModel()
    await loadUpToTheWait(viewModel)

    switch interruption {
    case .aDigit: viewModel.onPinChange("1")
    case .aDigitErased:
      viewModel.onPinChange("1")
      viewModel.onPinChange("")
    case .thePadGone: viewModel.forgetTypedPin()
    case .aLockout:
      securityRepository.stubPinAttemptInfo {
        TestStreams.of(
          PinAttemptInfo(remainingAttempts: 0, isLockedOut: true, remainingLockoutSeconds: 30))
      }
    case .anotherPrompt: vault.stub { $0.isPrompting = { true } }
    default: Issue.record("not an interruption of the wait")
    }
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 1)
  }

  @Test("a tap takes the waiting second try's place, and says why when refused")
  func tapInPlaceOfTheSecondTry() async {
    refuse(mayPass: true)
    let viewModel = makeViewModel()
    await loadUpToTheWait(viewModel)

    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
    #expect(viewModel.state.showError)
  }

  @Test("a tap while the second try's prompt is on its way is answered by it")
  func tapDuringTheSecondTry() async {
    refuse(mayPass: true)
    let viewModel = makeViewModel()
    await loadUpToTheWait(viewModel)
    let answer = TestGate()
    vault.stub {
      $0.prepareUnlock = {
        try? await answer.wait()
        return .unavailable(mayPass: true)
      }
    }
    clock.advance(by: FeatureConstants.biometricSecondTryDelay)
    #expect(await waitUntil { prepareCount == 2 })

    viewModel.requestBiometricAuthentication()
    answer.open()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
    #expect(viewModel.state.showError)
  }

  @Test("a dismissed prompt of the second try does not come back by itself")
  func dismissedSecondTry() async {
    refuse(mayPass: true)
    let viewModel = makeViewModel()
    await loadUpToTheWait(viewModel)
    vault.stub { $0.prepareUnlock = { .cancelled } }
    await advanceUntilIdle(viewModel)
    #expect(prepareCount == 2)

    viewModel.loadUserData()
    viewModel.onAppLeft()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
  }

  @Test("leaving the app drops the waiting try, and nothing comes while it is away")
  func leavingDropsTheWait() async {
    refuse(mayPass: true)
    let back = TestGate()
    let isAway = StateValue(false)
    let viewModel = makeViewModel(untilAppIsActive: {
      if isAway.value { try? await back.wait() }
    })
    await loadUpToTheWait(viewModel)

    isAway.value = true
    viewModel.onAppLeft()
    let clock = clock
    #expect(await waitUntil { clock.sleeperCount == 0 })
    clock.advance(by: FeatureConstants.biometricSecondTryDelay)
    await letQueuedWorkRun()
    #expect(prepareCount == 1)
    viewModel.onAppReturned()
    back.open()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
  }

  @Test("a pad that was left, as by locking the phone, has its one second try again")
  func leftPadHasItsTryAgain() async {
    refuse(mayPass: true)
    let back = TestGate()
    let isAway = StateValue(false)
    let viewModel = makeViewModel(untilAppIsActive: {
      if isAway.value { try? await back.wait() }
    })
    await load(viewModel)
    #expect(prepareCount == 2)

    isAway.value = true
    viewModel.onAppLeft()
    await letQueuedWorkRun()
    #expect(prepareCount == 2)
    #expect(clock.sleeperCount == 0)
    viewModel.onAppReturned()
    back.open()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 3)
  }

  @Test("a try that finds the app away as its delay ends waits for it, and is not spent")
  func awayAtTheEndOfTheDelay() async {
    refuse(mayPass: true)
    let back = TestGate()
    let isActive = StateValue(true)
    let viewModel = makeViewModel(
      untilAppIsActive: { if !isActive.value { try? await back.wait() } },
      isAppActive: { isActive.value })
    await loadUpToTheWait(viewModel)

    isActive.value = false
    clock.advance(by: FeatureConstants.biometricSecondTryDelay)
    await letQueuedWorkRun()
    #expect(prepareCount == 1)
    isActive.value = true
    back.open()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
  }

  // MARK: - Over a modal, or a session that is open

  @Test(
    "no prompt nobody tapped for comes over a modal",
    arguments: [Modal.wrongPin, .chatsUnreadable, .chatsDamaged])
  func noPromptOverAModal(modal: Modal) async {
    refuse(mayPass: true)
    switch modal {
    case .wrongPin:
      validatePinUseCase.stub(.invalidPin)
      securityRepository.stubPinAttemptInfo {
        TestStreams.of(PinAttemptInfo(remainingAttempts: 1))
      }
    case .chatsUnreadable: validatePinUseCase.stub(throwing: ChatsUnreadableError())
    case .chatsDamaged: validatePinUseCase.stub(throwing: ChatsDamagedError())
    }
    let viewModel = makeViewModel()
    await load(viewModel)
    #expect(prepareCount == 2)
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)
    #expect(
      viewModel.state.showWrongPinModal || viewModel.state.chatsUnreadable
        || viewModel.state.chatsDamaged)

    // A refusal is owed its try again as the app comes back, and a reload has an offer to make
    viewModel.onAppLeft()
    viewModel.onAppReturned()
    await advanceUntilIdle(viewModel)
    viewModel.onScreenAppeared()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 2)
  }

  @Test("no prompt nobody tapped for comes while the session is open")
  func noPromptOverAnOpenSession() async throws {
    try await session.signIn()
    let viewModel = makeViewModel()

    await load(viewModel)

    #expect(prepareCount == 0)
  }

  // MARK: - A PIN under way

  @Test(
    "the last digit typed while a tapped prompt is being prepared leaves no prompt over the check")
  func lastDigitAfterATap() async {
    let check = TestGate()
    let gate = session.keyGate
    validatePinUseCase.stub(answer: { _ in
      try await check.wait()
      gate.load(.testKeys())
      return .success
    })
    let viewModel = makeViewModel()

    viewModel.requestBiometricAuthentication()
    viewModel.onPinChange(Self.pin)
    await letQueuedWorkRun()
    #expect(prepareCount == 0)
    check.open()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.loginSuccess)
    #expect(prepareCount == 0)
  }

  @Test("a digit takes down a prompt that is not up yet")
  func digitTakesThePromptDown() async {
    let prompt = TestGate()
    let takenDown = StateValue(false)
    vault.stub {
      $0.prepareUnlock = {
        await withTaskCancellationHandler {
          try? await prompt.wait()
        } onCancel: {
          takenDown.value = true
        }
        return .cancelled
      }
    }
    let viewModel = makeViewModel()
    viewModel.requestBiometricAuthentication()
    #expect(await waitUntil { prepareCount == 1 })

    viewModel.onPinChange("1")

    #expect(await waitUntil { takenDown.value })
    prompt.open()
    await advanceUntilIdle(viewModel)
  }

  @Test("no prompt comes over Home: neither a tap nor a reload after the right PIN")
  func noPromptAfterALogin() async {
    vault.stub { $0.prepareUnlock = { .cancelled } }
    let viewModel = makeViewModel()
    await load(viewModel)
    viewModel.switchToPin()
    viewModel.onPinChange(Self.pin)
    await advanceUntilIdle(viewModel)
    // The screen consumes the event as it navigates
    viewModel.onLoginSuccessHandled()

    viewModel.requestBiometricAuthentication()
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 1)
  }

  @Test("a reload raises no prompt over typed digits, and leaves their pad")
  func reloadOverDigits() async {
    let viewModel = makeViewModel()
    viewModel.onPinChange("12")
    await load(viewModel)

    #expect(prepareCount == 0)
    #expect(viewModel.state.showPinInput)
    #expect(viewModel.state.pinLength == 2)
  }

  @Test("a tap on the pad's key over typed digits lets them go before the prompt")
  func tapOverDigits() async {
    vault.stub { $0.prepareUnlock = { .cancelled } }
    let viewModel = makeViewModel()
    viewModel.onPinChange("12")

    viewModel.requestBiometricAuthentication()
    await advanceUntilIdle(viewModel)

    #expect(prepareCount == 1)
    #expect(viewModel.state.pinLength == 0)
    #expect(viewModel.state.shouldResetPin)
  }

  @Test("a PIN typed while a biometric unlock runs is not checked")
  func pinDuringABiometricUnlock() async {
    let unlock = TestGate()
    let gate = session.keyGate
    vault.stub {
      $0.unlock = {
        try? await unlock.wait()
        gate.load(.testKeys())
        return .success
      }
    }
    let viewModel = makeViewModel()
    viewModel.requestBiometricAuthentication()
    let vault = vault
    #expect(await waitUntil { vault.calls.contains(.unlock) })

    viewModel.onPinChange(Self.pin)

    #expect(viewModel.state.pinLength == 0)
    unlock.open()
    await advanceUntilIdle(viewModel)
    #expect(validatePinUseCase.calls.isEmpty)
    #expect(viewModel.state.loginSuccess)
  }

  // MARK: - Support

  enum Modal: Sendable {
    case wrongPin, chatsUnreadable, chatsDamaged
  }

  enum Interruption: Sendable {
    case aDigit, aDigitErased, thePadGone, theAppLeft, aLockout, anotherPrompt
    case theViewModelCleared
  }

  private func refuse(mayPass: Bool) {
    vault.stub { $0.prepareUnlock = { .unavailable(mayPass: mayPass) } }
  }

  /// The screen of a person with biometrics on, loaded until nothing is left to do.
  private func load(_ viewModel: LogInViewModel) async {
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    viewModel.loadUserData()
    await advanceUntilIdle(viewModel)
  }

  /// The same, up to the wait before the second try.
  private func loadUpToTheWait(_ viewModel: LogInViewModel) async {
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    viewModel.loadUserData()
    #expect(await runCurrent(viewModel, clock: clock))
    #expect(clock.sleeperCount == 1)
  }
}
