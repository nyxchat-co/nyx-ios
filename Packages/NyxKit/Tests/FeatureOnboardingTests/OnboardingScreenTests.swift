import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureOnboarding

// What `OnboardingUITests` and `NavigationUITests` read on the simulator, read from the screens'
// view trees: the texts shown, the buttons enabled or disabled, the state after a tap, and the
// destination or callback a screen emits. Each screen is driven through its view model over the
// fakes of `OnboardingFakes` and NyxTestSupport; no test boots the app. What a screen hands on from
// an `onChange` is called through the modifier with the value the view model holds, as ViewInspector
// does not run the SwiftUI runtime that would call it.

/// The welcome screen over its view models: the title, "Set up", and the restore choice.
@MainActor
struct WelcomeScreenTests {
  private let fixture = WelcomeFixture()
  private let startDestination = StubNoParamsUseCase<GetStartDestinationUseCase.Result>(
    GetStartDestinationUseCase.Result(destination: .welcome))
  private let flow = RestoreFlowStore()
  private let restore: WelcomeRestoreViewModel
  private let navigated = Recorder<WelcomeDestination>()

  init() {
    restore = WelcomeRestoreViewModel(
      getStartDestinationUseCase: startDestination, flow: flow, erasedNotice: MemoryNotice())
  }

  private func screen() -> WelcomeScreen {
    WelcomeScreen(
      viewModel: fixture.viewModel, restoreViewModel: restore,
      onNavigate: { navigated.append($0) })
  }

  private func settle() async {
    #expect(await NyxTestSupport.advanceUntilIdle(fixture.viewModel))
    #expect(await NyxTestSupport.advanceUntilIdle(restore, parkedJobs: 1))
  }

  @Test("should open on the pitch, with Set up and the restore prompt, and no way back")
  func firstScreenOfANewInstall() throws {
    let tree = try screen().inspect()

    _ = try tree.find(text: L10n.string(.welcomeChatBetter))
    _ = try tree.find(button: L10n.string(.welcomeSetUp))
    _ = try tree.find(button: L10n.string(.welcomeRestore))
    #expect(try !tree.find(button: L10n.string(.welcomeSetUp)).isDisabled())
    let content = try tree.find(WelcomeContent.self)
    #expect(try content.navigationBarBackButtonHidden())
    #expect(try content.navigationBarHidden())
  }

  @Test("should hand a new install's PIN setup to the shell once Set up has asked")
  func setUpLeadsToPinSetup() async throws {
    let view = screen()
    try view.inspect().find(button: L10n.string(.welcomeSetUp)).tap()
    await settle()

    // The view model holds the destination until the screen has gone there
    let destination = try #require(fixture.viewModel.state.navigationDestination)
    #expect(destination == .pinCodeSetUp)
    #expect(fixture.viewModel.state.shouldNavigateToSetup)
    try view.inspect().find(WelcomeContent.self).callOnChange(
      oldValue: nil, newValue: Optional(destination))

    #expect(navigated.values == [.pinCodeSetUp])
    #expect(!fixture.viewModel.state.shouldNavigateToSetup)
  }

  @Test("should hand a finished install's login to the shell once Set up has asked")
  func setUpOnAFinishedInstallLeadsToLogin() async throws {
    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    let view = screen()
    try view.inspect().find(button: L10n.string(.welcomeSetUp)).tap()
    await settle()

    try view.inspect().find(WelcomeContent.self).callOnChange(
      oldValue: nil, newValue: Optional(WelcomeDestination.login))

    #expect(navigated.values == [.login])
  }

  @Test("should turn Set up off from the tap until the destination is known")
  func setUpWaitsForTheDestination() throws {
    let view = screen()

    try view.inspect().find(button: L10n.string(.welcomeSetUp)).tap()

    #expect(try view.inspect().find(button: L10n.string(.welcomeSetUp)).isDisabled())
  }

  @Test("should offer the transfer and the backup file after Restore or transfer, not before")
  func restoreChoiceOpens() throws {
    let view = screen()
    #expect(throws: (any Error).self) {
      try view.inspect().find(text: L10n.string(.welcomeRestoreChoiceTitle))
    }

    try view.inspect().find(button: L10n.string(.welcomeRestore)).tap()

    let tree = try view.inspect()
    _ = try tree.find(text: L10n.string(.welcomeRestoreChoiceTitle))
    _ = try tree.find(button: L10n.string(.welcomeRestoreChoiceTransfer))
    _ = try tree.find(button: L10n.string(.welcomeRestoreChoiceFile))
  }

  @Test("should remember a chosen backup file and send the user through the PIN setup")
  func fileChoiceGoesThroughThePinSetup() async throws {
    var destinations = restore.destinations.stream.makeAsyncIterator()
    let view = screen()
    try view.inspect().find(button: L10n.string(.welcomeRestore)).tap()

    try view.inspect().find(button: L10n.string(.welcomeRestoreChoiceFile)).tap()
    await settle()

    #expect(await destinations.next() == .pinCodeSetUp)
    #expect(flow.mode == .fromFile)
    #expect(throws: (any Error).self) {
      try view.inspect().find(text: L10n.string(.welcomeRestoreChoiceTitle))
    }
  }

  @Test("should remember a chosen transfer and send the user through the PIN setup")
  func transferChoiceGoesThroughThePinSetup() async throws {
    var destinations = restore.destinations.stream.makeAsyncIterator()
    let view = screen()
    try view.inspect().find(button: L10n.string(.welcomeRestore)).tap()

    try view.inspect().find(button: L10n.string(.welcomeRestoreChoiceTransfer)).tap()
    await settle()

    #expect(await destinations.next() == .pinCodeSetUp)
    #expect(flow.mode == .fromTransfer)
  }
}

/// The PIN setup screen: its texts, its keys, the steps and the way out, which it has none of.
@MainActor
struct PinSetupScreenTests {
  private let setupPin = StubUseCase<SetupPinUseCase.Params, SetupPinUseCase.Result>(.success)
  private let clock = TestClock()
  private let model: PinSetupViewModel
  private let saved = Recorder<Void>()

  init() {
    model = PinSetupViewModel(
      setupPinUseCase: setupPin,
      recoverInterruptedRestore: RecoverInterruptedRestoreUseCase(recovery: FakeRestoreRecovery()),
      globalErrorHandler: nil, clock: clock)
  }

  private func screen() -> PinSetupScreen {
    PinSetupScreen(viewModel: model, onPinSaved: { saved.append(()) }, onBack: {})
  }

  /// Presses the keys of `pin` through the screen, one inspection per press as a finger would.
  private func press(_ pin: String, on view: PinSetupScreen) throws {
    for digit in pin {
      try view.inspect()
        .find(viewWithAccessibilityIdentifier: NyxTestTags.pinKey(String(digit))).button().tap()
    }
  }

  @Test("should ask for the PIN with the keypad and the dots, as the screen of a new install")
  func firstStep() throws {
    let tree = try screen().inspect()

    _ = try tree.find(text: L10n.string(.pinSetupMainTitle))
    _ = try tree.find(text: L10n.string(.pinSetupMainDescription))
    for digit in "0123456789" {
      _ = try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.pinKey(String(digit)))
    }
    _ = try tree.find(viewWithAccessibilityIdentifier: NyxTestTags.pinKeyBackspace)
    #expect(throws: (any Error).self) {
      try tree.find(text: L10n.string(.pinSetupConfirmInstruction))
    }
  }

  @Test("should have no way back: no back button, and no bar for the edge swipe to belong to")
  func noWayBack() throws {
    let content = try screen().inspect().find(PinSetupStateView.self)

    #expect(try content.navigationBarBackButtonHidden())
    #expect(try content.navigationBarHidden())
  }

  @Test("should type into the PIN through the keys and move to the confirmation after six")
  func sixDigitsMoveToTheConfirmation() async throws {
    let view = screen()

    try press("12345", on: view)
    #expect(model.state.currentPin == "12345")
    #expect(!model.state.isConfirmationStep)

    try press("6", on: view)
    // The screen moves on once the sixth mark has filled
    #expect(!model.state.isConfirmationStep)
    #expect(await NyxTestSupport.advanceUntilIdle(model, clock: clock))
    #expect(model.state.isConfirmationStep)
    _ = try view.inspect().find(text: L10n.string(.pinSetupConfirmInstruction))
  }

  @Test("should take a digit off with the backspace key")
  func backspaceTakesADigitOff() throws {
    let view = screen()
    try press("123", on: view)

    try view.inspect().find(viewWithAccessibilityIdentifier: NyxTestTags.pinKeyBackspace)
      .button().tap()

    #expect(model.state.currentPin == "12")
  }

  @Test("should save a confirmed PIN and hand the shell the move on to biometrics")
  func confirmedPinMovesOn() async throws {
    let view = screen()
    try press("123456", on: view)
    #expect(await NyxTestSupport.advanceUntilIdle(model, clock: clock))
    try press("123456", on: view)
    #expect(await NyxTestSupport.advanceUntilIdle(model, clock: clock))

    #expect(model.state.pinSaved)
    #expect(setupPin.calls == [SetupPinUseCase.Params(pin: "123456")])
    try view.inspect().find(PinSetupStateView.self).callOnChange(oldValue: false, newValue: true)

    #expect(saved.values.count == 1)
    #expect(!model.state.pinSaved)
  }

  @Test("should save nothing and start over when the confirmation differs")
  func mismatchStartsOver() async throws {
    let view = screen()
    try press("123456", on: view)
    #expect(await NyxTestSupport.advanceUntilIdle(model, clock: clock))
    try press("123450", on: view)
    #expect(await NyxTestSupport.runCurrent(model, clock: clock))

    // The mismatch shows until the entry starts over
    #expect(model.state.isError)
    _ = try view.inspect().find(text: L10n.string(.pinSetupMismatchError))
    #expect(await NyxTestSupport.advanceUntilIdle(model, clock: clock))

    #expect(!model.state.isConfirmationStep)
    #expect(model.state.currentPin.isEmpty)
    #expect(setupPin.calls.isEmpty)
    #expect(saved.values.isEmpty)
  }
}

/// The display-name screen: "Next" waits for a name.
@MainActor
struct AboutYouScreenTests {
  private let saveProfile = StubUseCase<
    SaveUserProfileUseCase.Params, SaveUserProfileUseCase.Result
  >(.success)
  private let model: AboutYouViewModel
  private let saved = Recorder<Void>()

  init() {
    model = AboutYouViewModel(
      saveUserProfileUseCase: saveProfile,
      completeOnboardingUseCase: StubNoParamsUseCase<CompleteOnboardingUseCase.Result>(.success),
      authStateManager: RecordingSetupCompletion(),
      hasSecureLockScreenUseCase: StubNoParamsSyncUseCase(true), globalErrorHandler: nil)
  }

  private func screen() -> AboutYouScreen {
    AboutYouScreen(
      viewModel: model, onSetupComplete: { saved.append(()) }, onSessionStartFailed: {})
  }

  /// The name a content view holds, which the field writes through its binding.
  @MainActor
  private final class Name {
    var text = ""
  }

  private func content(_ name: Name, onNext: @escaping () -> Void = {}) -> AboutYouContent {
    AboutYouContent(
      displayName: Binding(get: { name.text }, set: { name.text = $0 }), onNextClicked: onNext)
  }

  @Test("should ask for the display name and keep Next off until there is one")
  func nextWaitsForAName() throws {
    let tree = try screen().inspect()

    _ = try tree.find(text: L10n.string(.aboutYouTitle))
    #expect(try tree.find(button: L10n.string(.aboutYouNext)).isDisabled())
    #expect(throws: (any Error).self) {
      try tree.find(button: L10n.string(.aboutYouNext)).tap()
    }
    #expect(model.state.displayName.isEmpty)
  }

  @Test(
    "should show the silhouette tile, with no separate add-picture button, until a picture is chosen"
  )
  func silhouetteUntilPicked() throws {
    let tree = try content(Name()).inspect()

    _ = try tree.find(SilhouetteAvatar.self)
    #expect(throws: (any Error).self) { try tree.find(text: L10n.string(.aboutYouAddPicture)) }
  }

  @Test("should keep Next off for a name of spaces and turn it on for a typed name")
  func typedNameTurnsNextOn() throws {
    let name = Name()
    var nexts = 0

    try content(name).inspect().find(ViewType.TextField.self).setInput("   ")
    #expect(try content(name).inspect().find(button: L10n.string(.aboutYouNext)).isDisabled())

    try content(name).inspect().find(ViewType.TextField.self).setInput("Ana")
    let next = content(name, onNext: { nexts += 1 })
    #expect(name.text == "Ana")
    #expect(try !next.inspect().find(button: L10n.string(.aboutYouNext)).isDisabled())

    try next.inspect().find(button: L10n.string(.aboutYouNext)).tap()
    #expect(nexts == 1)
  }

  @Test("should hand the shell the move to the app once onboarding is complete")
  func storedProfileMovesOn() async throws {
    let view = screen()
    model.updateDisplayName("Ana")
    model.saveUserInfo()
    #expect(await NyxTestSupport.advanceUntilIdle(model))

    try view.inspect().find(AboutYouContent.self).callOnChange(
      oldValue: false, newValue: model.state.setupComplete)

    #expect(saveProfile.calls == [SaveUserProfileUseCase.Params(displayName: "Ana", avatar: nil)])
    #expect(saved.values.count == 1)
  }

  @Test("should have no way back")
  func noWayBack() throws {
    let content = try screen().inspect().find(AboutYouContent.self)

    #expect(try content.navigationBarBackButtonHidden())
    #expect(try content.navigationBarHidden())
  }
}

/// The biometrics screen: "Maybe later" goes on with biometrics off.
@MainActor
struct BiometricsScreenTests {
  private let enable = StubUseCase<EnableBiometricsUseCase.Params, EnableBiometricsUseCase.Result>(
    .success)
  private let device = FakeBiometricsDevice()
  private let model: BiometricsViewModel
  private let done = Recorder<Void>()

  init() {
    model = BiometricsViewModel(
      enableBiometricsUseCase: enable, biometricVault: FakeBiometricVault(),
      globalErrorHandler: nil)
  }

  private func screen() -> BiometricsScreen {
    BiometricsScreen(viewModel: model, device: device, onSetupComplete: { done.append(()) })
  }

  @Test("should offer Allow when a biometric is enrolled, and Maybe later beside it")
  func offersAllowAndMaybeLater() throws {
    let view = screen()
    try view.inspect().find(BiometricsContent.self).callOnAppear()

    let tree = try view.inspect()
    _ = try tree.find(button: L10n.string(.biometricsButtonAllow))
    _ = try tree.find(button: L10n.string(.biometricsMaybeLater))
  }

  @Test("should lead to the settings when no biometric is enrolled")
  func leadsToSettingsWhenNothingIsEnrolled() throws {
    device.setStatus(.noneEnrolled)
    let view = screen()
    try view.inspect().find(BiometricsContent.self).callOnAppear()

    _ = try view.inspect().find(button: L10n.string(.biometricsButtonGoToSettings))
  }

  @Test("should go on with biometrics off after Maybe later, and not before")
  func maybeLaterGoesOnWithoutBiometrics() async throws {
    let view = screen()
    try view.inspect().find(BiometricsContent.self).callOnAppear()
    #expect(done.values.isEmpty)

    try view.inspect().find(button: L10n.string(.biometricsMaybeLater)).tap()
    #expect(await NyxTestSupport.advanceUntilIdle(model))

    #expect(enable.calls == [EnableBiometricsUseCase.Params(enableBiometrics: false)])
    #expect(model.state.setupComplete)
    #expect(!model.state.isBiometricsEnabled)
    try view.inspect().find(BiometricsContent.self).callOnChange(
      oldValue: false, newValue: model.state.setupComplete)
    #expect(done.values.count == 1)
  }

  @Test("should have no way back")
  func noWayBack() throws {
    let content = try screen().inspect().find(BiometricsContent.self)

    #expect(try content.navigationBarBackButtonHidden())
    #expect(try content.navigationBarHidden())
  }
}
