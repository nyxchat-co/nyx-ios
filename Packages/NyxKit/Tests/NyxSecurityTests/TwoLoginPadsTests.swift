import Foundation
import LocalAuthentication
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureLock
@testable import NyxDomain
@testable import NyxSecurity

/// The login's PIN pad and the call's, mounted at once: a `LogInViewModel` for each, sharing one
/// `LoginPads` and one real `BiometricVaultImpl`, which holds one prompt at a time.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TwoLoginPadsTests {
  private static let pin = String(repeating: "1", count: ValidationRules.pinLength)

  private let fixture = KeyVaultFixture()
  private let calls = RecordingItemCalls()
  private let prompt = StubPrompt()
  private let clock = TestClock()
  private let pads = LoginPads()
  private let security = FakeSecurityRepository()
  private let validatePin =
    StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(.success)
  private let biometrics: BiometricVaultImpl
  private let manager: AuthenticationStateManager

  init() {
    security.stubPinAttemptInfo { TestStreams.of(PinAttemptInfo()) }
    let keyGate = fixture.keyGate
    validatePin.stub(answer: { _ in
      keyGate.load(.testKeys())
      return .success
    })
    let log = RecordingLogSink().log(.keys)
    biometrics = BiometricVaultImpl(
      keyVault: fixture.vault, keyGate: keyGate,
      store: KeychainBiometricKeyStore(
        accessGroup: "ABCDE12345.com.nyx.nyxchat", backend: .accessControl, items: calls,
        log: log),
      prompting: prompt, log: log)
    manager = Self.sessionManager(keyGate: keyGate)
  }

  @Test("the pad behind raises no prompt, and the one in front keeps its own up")
  func onlyThePadInFront() async throws {
    try await enrol()
    prompt.stayUp()
    let call = pad(isOverCall: true)
    let login = pad(isOverCall: false)
    await appear(call, prompts: 1)

    login.onScreenAppeared()
    #expect(await runCurrent(login, clock: clock))

    #expect(prompt.calls.count == 1)
    #expect(prompt.up == 1)
    call.forgetTypedPin()
    #expect(await waitUntil(timeout: .seconds(5)) { prompt.takenDown == 1 })
  }

  @Test("a pad that comes in front takes down the prompt the one behind raised by itself")
  func thePromptBehindComesDown() async throws {
    try await enrol()
    prompt.stayUp()
    let login = pad(isOverCall: false)
    let call = pad(isOverCall: true, biometricsEnabled: false)
    await appear(login, prompts: 1)
    #expect(prompt.up == 1)

    call.onScreenAppeared()

    #expect(await waitUntil(timeout: .seconds(5)) { prompt.takenDown == 1 })
    #expect(prompt.calls.count == 1)
  }

  @Test("digits typed on the pad behind keep the call's pad from raising a prompt")
  func digitsOnThePadBehind() async throws {
    try await enrol()
    let login = pad(isOverCall: false, biometricsEnabled: false)
    let call = pad(isOverCall: true)
    login.onScreenAppeared()
    #expect(await runCurrent(login, clock: clock))
    login.onPinChange("12")

    call.onScreenAppeared()
    #expect(await runCurrent(call, clock: clock))

    #expect(prompt.calls.isEmpty)
  }

  @Test(
    "the login's second try stays down while the call's pad has a PIN, checks one or has opened the session",
    arguments: [CallPadPin.typed, .beingChecked, .checkedByAPadThatWent, .openedTheSession])
  func secondTryOverTheCallsPin(state: CallPadPin) async throws {
    try await enrol()
    let check = TestGate()
    let keyGate = fixture.keyGate
    if state != .openedTheSession {
      validatePin.stub(answer: { _ in
        try await check.wait()
        keyGate.load(.testKeys())
        return .success
      })
    }
    let login = pad(isOverCall: false)
    let call = pad(isOverCall: true)
    await loginUpToItsSecondTry(login)
    prompt.answer(.cancelled)
    await appearAnswered(call, prompts: 2)

    switch state {
    case .typed: call.onPinChange("12")
    case .beingChecked: call.onPinChange(Self.pin)
    case .checkedByAPadThatWent:
      call.onPinChange(Self.pin)
      call.forgetTypedPin()
    case .openedTheSession:
      call.onPinChange(Self.pin)
      let manager = manager
      #expect(await waitUntil { manager.isAuthenticated })
      call.forgetTypedPin()
    }
    clock.advance(by: FeatureConstants.biometricSecondTryDelay)
    #expect(await runCurrent(login, clock: clock))

    #expect(prompt.calls.count == 2)
    check.open()
  }

  @Test(
    "a pad whose view went with no onDisappear leaves the front once the app is left",
    arguments: [false, true])
  func aPadThatWentUnsaid(isStillMounted: Bool) async throws {
    try await enrol()
    let login = pad(isOverCall: false)
    let call = pad(isOverCall: true)
    await loginUpToItsSecondTry(login)
    prompt.answer(.cancelled)
    await appearAnswered(call, prompts: 2)

    login.onAppLeft()
    login.onAppReturned()
    if isStillMounted {
      call.onAppLeft()
      call.onAppReturned()
    }
    #expect(await runCurrent(login, clock: clock))
    clock.advance(by: FeatureConstants.biometricSecondTryDelay)
    #expect(await runCurrent(login, clock: clock))

    #expect(prompt.calls.count == (isStillMounted ? 2 : 3))
  }

  // MARK: - Support

  enum CallPadPin: Sendable {
    case typed, beingChecked, checkedByAPadThatWent, openedTheSession
  }

  private func enrol() async throws {
    try await fixture.vault.create(pin: KeyVaultFixture.pin)
    try await biometrics.enrol()
  }

  private func pad(isOverCall: Bool, biometricsEnabled: Bool = true) -> LogInViewModel {
    LogInViewModel(
      getLockScreenProfileUseCase: StubNoParamsUseCase<GetLockScreenProfileUseCase.Result>(
        .success(LockScreenProfile(biometricsEnabled: biometricsEnabled))),
      validatePinUseCase: validatePin,
      getPinAttemptInfoUseCase: GetPinAttemptInfoUseCase(securityRepository: security),
      clearExpiredLockoutUseCase: StubNoParamsUseCase<Void>(()),
      setBiometricsEnabledUseCase: StubUseCase<
        SetBiometricsEnabledUseCase.Params, SetBiometricsEnabledUseCase.Result
      >(.success),
      biometricVault: biometrics, authStateManager: manager,
      recoverInterruptedRestore: RecoverInterruptedRestoreUseCase(recovery: FakeRestoreRecovery()),
      repairSetupFlag: StubNoParamsUseCase<Void>(()), isJoinPending: { false }, pads: pads,
      isOverCall: isOverCall,
      globalErrorHandler: nil, clock: clock, untilAppIsActive: {}, isAppActive: { true })
  }

  /// The pad's screen appears, and its own prompt is the `prompts`th.
  private func appear(_ pad: LogInViewModel, prompts: Int) async {
    pad.onScreenAppeared()
    let prompt = prompt
    #expect(await waitUntil { prompt.calls.count == prompts })
  }

  /// The same for a prompt that is answered at once, up to where the pad has taken the answer in.
  private func appearAnswered(_ pad: LogInViewModel, prompts: Int) async {
    await appear(pad, prompts: prompts)
    #expect(await runCurrent(pad, clock: clock))
  }

  /// The login's screen with a first prompt refused for now, waiting for its second try.
  private func loginUpToItsSecondTry(_ login: LogInViewModel) async {
    await appear(login, prompts: 1)
    let clock = clock
    #expect(await waitUntil { clock.sleeperCount == 1 })
  }

  private static func sessionManager(keyGate: KeyGate) -> AuthenticationStateManager {
    let disconnect = DisconnectWebSocketUseCase(
      webSocketRepository: FakeWebSocketRepository(), receipts: RecordingDeliveredReceiptQueue(),
      log: RecordingLogSink().log(.websocket))
    let removePushRegistration = RemovePushRegistrationUseCase(
      repository: FakePushRegistrationRepository())
    let access = FakeNotificationAccessRepository()
    access.requestNeeded = false
    let cleanup = RecordingAppLockCleanup()
    let attachmentTransfers = FakeAttachmentTransferRepository()
    return AuthenticationStateManager(
      naviaInitializer: NaviaInitializer(
        naviaRepository: FakeNaviaRepository(), log: RecordingLogSink().log(.navia)),
      disconnectWebSocketUseCase: { disconnect },
      removePushRegistration: { removePushRegistration },
      requestNotificationPermission: RequestNotificationPermissionUseCase(
        accessRepository: access, pushAllowed: { true },
        prompter: RecordingNotificationPermissionPrompter()),
      clearIncomingNotifications: ClearIncomingNotificationsUseCase(
        clearer: RecordingIncomingNotificationsClearer()),
      appLockCleanups: { [cleanup] },
      attachmentTransfers: { attachmentTransfers },
      keyGate: keyGate,
      databaseLock: RecordingDatabaseLock(),
      ticket: FakeSessionTicket(),
      clock: TestClock(),
      log: RecordingLogSink().log(.lock))
  }
}
