import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureOnboarding

/// The biometrics step: nyx-android's `BiometricsViewModelTest`.
@MainActor
struct BiometricsViewModelTests {
  private let enableBiometricsUseCase = StubUseCase<
    EnableBiometricsUseCase.Params, EnableBiometricsUseCase.Result
  >(.success)
  private let biometricVault = FakeBiometricVault()
  private let errorHandler = RecordingErrorHandler()
  private let biometricsViewModel: BiometricsViewModel

  init() {
    biometricsViewModel = BiometricsViewModel(
      enableBiometricsUseCase: enableBiometricsUseCase, biometricVault: biometricVault,
      globalErrorHandler: errorHandler)
  }

  private func advanceUntilIdle() async {
    #expect(await NyxTestSupport.advanceUntilIdle(biometricsViewModel))
  }

  private static func params(_ enabled: Bool) -> EnableBiometricsUseCase.Params {
    EnableBiometricsUseCase.Params(enableBiometrics: enabled)
  }

  @Test("enable biometrics success updates state correctly")
  func enableSucceeds() async {
    enableBiometricsUseCase.stub(.success)

    biometricsViewModel.enableBiometrics()
    await advanceUntilIdle()

    let state = biometricsViewModel.state
    #expect(!state.isLoading, "Should not be loading after completion")
    #expect(state.isBiometricsEnabled, "Biometrics should be enabled")
    #expect(state.setupComplete, "Setup should be complete")
    #expect(state.errorKey == nil, "Should have no error")
    #expect(biometricsViewModel.setupState.isSuccess, "Setup state should be success")
    #expect(enableBiometricsUseCase.calls == [Self.params(true)])
    #expect(biometricVault.calls == [.enrol], "the key block is made before the choice is stored")
  }

  @Test("a biometric key block that cannot be made stores no choice and says so")
  func enrolFailure() async {
    biometricVault.stub { $0.enrol = { throw TestFailure("keychain") } }

    biometricsViewModel.enableBiometrics()
    await advanceUntilIdle()

    let state = biometricsViewModel.state
    #expect(!state.isLoading)
    #expect(!state.isBiometricsEnabled)
    #expect(!state.setupComplete)
    #expect(state.errorKey == .biometricsSetupFailed)
    #expect(errorHandler.errors.first?.kind == .actionFailed)
    #expect(!biometricsViewModel.setupState.isSuccess)
    #expect(enableBiometricsUseCase.calls.isEmpty)
  }

  @Test("skipping makes no biometric key block")
  func skipMakesNoBlock() async {
    biometricsViewModel.skipBiometrics()
    await advanceUntilIdle()

    #expect(biometricVault.calls.isEmpty)
  }

  @Test("skip biometrics success updates state correctly")
  func skipSucceeds() async {
    enableBiometricsUseCase.stub(.success)

    biometricsViewModel.skipBiometrics()
    await advanceUntilIdle()

    let state = biometricsViewModel.state
    #expect(!state.isLoading, "Should not be loading after completion")
    #expect(!state.isBiometricsEnabled, "Biometrics should remain disabled")
    #expect(state.setupComplete, "Setup should be complete")
    #expect(state.errorKey == nil, "Should have no error")
    #expect(biometricsViewModel.setupState.isSuccess, "Setup state should be success")
    #expect(enableBiometricsUseCase.calls == [Self.params(false)])
  }

  @Test("biometric enablement error is handled gracefully")
  func enableErrorHandled() async {
    enableBiometricsUseCase.stub(.error(message: "No biometric hardware available"))

    biometricsViewModel.enableBiometrics()
    await advanceUntilIdle()

    let state = biometricsViewModel.state
    #expect(!state.isLoading, "Should not be loading")
    #expect(!state.isBiometricsEnabled, "Biometrics should remain disabled after error")
    #expect(!state.setupComplete, "Setup should not be complete on error")
    #expect(state.errorKey == .biometricsSetupFailed, "Should show error message")
    #expect(
      biometricsViewModel.setupState.errorMessage == "No biometric hardware available",
      "Should have correct error message")
  }

  @Test("biometric skip error is handled gracefully")
  func skipErrorHandled() async {
    enableBiometricsUseCase.stub(.error(message: "Failed to save biometric preference"))

    biometricsViewModel.skipBiometrics()
    await advanceUntilIdle()

    let state = biometricsViewModel.state
    #expect(!state.isLoading, "Should not be loading")
    #expect(!state.isBiometricsEnabled, "Biometrics should remain disabled")
    #expect(!state.setupComplete, "Setup should not be complete on error")
    #expect(state.errorKey == .biometricsSetupFailed, "Should show error message")
    #expect(biometricsViewModel.setupState.errorMessage != nil, "Setup state should be error")
  }

  @Test("setBiometricsEnabled with true enables biometrics")
  func setEnabledTrue() async {
    enableBiometricsUseCase.stub(.success)

    biometricsViewModel.setBiometricsEnabled(true)
    await advanceUntilIdle()

    #expect(biometricsViewModel.state.isBiometricsEnabled, "Should enable biometrics")
    #expect(biometricsViewModel.state.setupComplete, "Should complete setup")
    #expect(enableBiometricsUseCase.calls == [Self.params(true)])
  }

  @Test("setBiometricsEnabled with false disables biometrics")
  func setEnabledFalse() async {
    enableBiometricsUseCase.stub(.success)

    biometricsViewModel.setBiometricsEnabled(false)
    await advanceUntilIdle()

    #expect(!biometricsViewModel.state.isBiometricsEnabled, "Should disable biometrics")
    #expect(biometricsViewModel.state.setupComplete, "Should complete setup")
    #expect(enableBiometricsUseCase.calls == [Self.params(false)])
  }

  @Test("multiple rapid biometric operations are handled correctly")
  func rapidOperations() async {
    enableBiometricsUseCase.stub(.success)

    biometricsViewModel.enableBiometrics()
    biometricsViewModel.skipBiometrics()
    biometricsViewModel.enableBiometrics()
    await advanceUntilIdle()

    let state = biometricsViewModel.state
    #expect(!state.isLoading, "Should not be loading after all operations")
    #expect(state.setupComplete, "Should complete setup")
    #expect(enableBiometricsUseCase.calls.contains(Self.params(true)))
    #expect(enableBiometricsUseCase.calls.contains(Self.params(false)))
  }

  @Test(
    "a hardware or enrolment error provides helpful feedback",
    arguments: ["BIOMETRIC_ERROR_HW_NOT_PRESENT", "BIOMETRIC_ERROR_NONE_ENROLLED"])
  func biometricError(message: String) async {
    enableBiometricsUseCase.stub(.error(message: message))

    biometricsViewModel.enableBiometrics()
    await advanceUntilIdle()

    let state = biometricsViewModel.state
    #expect(state.errorKey == .biometricsSetupFailed, "Should show the setup error")
    #expect(!state.setupComplete, "Setup should not be complete")
    #expect(!state.isBiometricsEnabled, "Biometrics should remain disabled")
  }

  @Test("business logic validates biometric setup completion flow")
  func setupCompletionFlow() async {
    enableBiometricsUseCase.stub(.success)
    #expect(!biometricsViewModel.state.isBiometricsEnabled, "Should start disabled")
    #expect(!biometricsViewModel.state.setupComplete, "Should start incomplete")

    biometricsViewModel.enableBiometrics()
    await advanceUntilIdle()

    let finalState = biometricsViewModel.state
    #expect(finalState.isBiometricsEnabled, "Biometrics should be enabled")
    #expect(finalState.setupComplete, "Setup should be complete")
    #expect(!finalState.isLoading, "Should not be loading")
    #expect(finalState.errorKey == nil, "Should have no error")
    #expect(biometricsViewModel.setupState.isSuccess, "Setup operation should succeed")
    #expect(enableBiometricsUseCase.calls == [Self.params(true)])
  }

  @Test("business logic validates biometric skip completion flow")
  func skipCompletionFlow() async {
    enableBiometricsUseCase.stub(.success)

    biometricsViewModel.skipBiometrics()
    await advanceUntilIdle()

    let state = biometricsViewModel.state
    #expect(!state.isBiometricsEnabled, "Biometrics should remain disabled")
    #expect(state.setupComplete, "Setup should be complete")
    #expect(!state.isLoading, "Should not be loading")
    #expect(state.errorKey == nil, "Should have no error")
    #expect(biometricsViewModel.setupState.isSuccess, "Setup should succeed")
    #expect(enableBiometricsUseCase.calls == [Self.params(false)])
  }
}

/// The state nyx-android's `BiometricsScreen` keeps itself: the prompt's outcome, the settings
/// modal and the error line. Android has no test of it, as it lives in the composable.
@MainActor
struct BiometricsScreenModelTests {
  /// A model over `device` whose screen has appeared, so it has read the device.
  private func appeared(_ device: FakeBiometricsDevice) -> BiometricsScreenModel {
    let model = BiometricsScreenModel(device: device)
    model.onAppear()
    return model
  }

  @Test("should read nothing from the device until the screen appears")
  func readsNothingWhenMade() {
    // Given
    let device = FakeBiometricsDevice(status: .noHardware)

    // When the model is only built, as for an evaluation SwiftUI drops
    let model = BiometricsScreenModel(device: device)

    // Then
    #expect(device.statusReads == 0)
    #expect(model.biometricStatus == .unknown)
    #expect(!model.hasNoHardware)
  }

  @Test("should read the state each time the screen appears")
  func readsOnAppear() {
    // Given
    let device = FakeBiometricsDevice(status: .success)
    let model = BiometricsScreenModel(device: device)

    // When the screen appears
    model.onAppear()

    // Then
    #expect(model.isEnrolled)

    // When the state changes and the screen appears again
    device.setStatus(.noneEnrolled)
    model.onAppear()

    // Then the state is read again
    #expect(model.biometricStatus == .noneEnrolled)
  }

  @Test("should show the prompt with the subtitle as its reason and report a success")
  func promptSucceeds() async {
    // Given
    let device = FakeBiometricsDevice(outcome: .succeeded)
    let model = appeared(device)
    let authenticated = Recorder<Bool>()

    // When
    await model.handleBiometricsDialog { authenticated.append(true) }

    // Then
    #expect(authenticated.values == [true])
    #expect(model.errorMessage == nil)
    #expect(!model.loading)
    #expect(
      device.prompts == [
        DeviceBiometry.currentText(
          named: .biometricsPromptReasonDevice, generic: .biometricsPromptSubtitle)
      ])
  }

  @Test("should explain the settings first when nothing is enrolled")
  func notEnrolledShowsModal() async {
    // Given
    let device = FakeBiometricsDevice(status: .noneEnrolled)
    let model = appeared(device)

    // When
    await model.handleBiometricsDialog {}

    // Then
    #expect(!model.isEnrolled)
    #expect(model.showSettingsModal)
    #expect(device.prompts.isEmpty)

    // When the modal's "Go to Settings" is pressed
    await model.onSettingsModalConfirmed()

    // Then
    #expect(!model.showSettingsModal)
    #expect(device.settingsOpened == 1)
  }

  @Test("should say a biometric was not recognised")
  func promptFails() async {
    let model = appeared(FakeBiometricsDevice(outcome: .failed))

    await model.handleBiometricsDialog {}

    #expect(model.errorMessage == L10n.string(.biometricErrorAuthenticationFailed))
  }

  @Test("should say nothing when the prompt is cancelled, and the app's own error otherwise")
  func promptErrors() async {
    let cancelled = appeared(
      FakeBiometricsDevice(outcome: .error(message: "Cancel", isCancellation: true)))
    let lockedOut = appeared(
      FakeBiometricsDevice(outcome: .error(message: "Too many tries", isCancellation: false)))

    await cancelled.handleBiometricsDialog {}
    await lockedOut.handleBiometricsDialog {}

    #expect(cancelled.errorMessage == nil)
    #expect(lockedOut.errorMessage == L10n.string(.biometricErrorAuthenticationFailed))
  }

  @Test("should say the prompt could not start")
  func promptCannotStart() async {
    let model = appeared(FakeBiometricsDevice(outcome: .startFailed))

    await model.handleBiometricsDialog {}

    #expect(model.errorMessage == "Failed to start biometric authentication")
  }

  @Test("should say the settings could not open, and close the modal on cancel")
  func settingsFailures() async {
    let model = appeared(FakeBiometricsDevice(status: .noneEnrolled, opensSettings: false))
    await model.handleBiometricsDialog {}

    model.onSettingsModalDismissed()
    #expect(!model.showSettingsModal)

    await model.openDeviceSettings()
    #expect(model.errorMessage == L10n.string(.errorUnableToOpenSettings))
  }

  @Test("should read the device's state again when the screen comes back")
  func refreshesStatus() {
    // Given a device with nothing enrolled
    let device = FakeBiometricsDevice(status: .noneEnrolled)
    let model = appeared(device)
    #expect(!model.isEnrolled)

    // When a biometric is enrolled in the settings and the screen resumes
    device.setStatus(.success)
    model.refreshStatus()

    // Then
    #expect(model.isEnrolled)
  }

  @Test("should tell a device without a sensor, which skips the screen")
  func noHardware() {
    #expect(appeared(FakeBiometricsDevice(status: .noHardware)).hasNoHardware)
    #expect(!appeared(FakeBiometricsDevice()).hasNoHardware)
  }
}
