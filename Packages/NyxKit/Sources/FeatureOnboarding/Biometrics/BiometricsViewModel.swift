import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// What the biometrics screen shows.
public struct BiometricsUiState: Sendable, Hashable {
  public var isLoading: Bool
  public var isBiometricsEnabled: Bool
  /// True once the choice is stored: the screen moves on to "About you".
  public var setupComplete: Bool
  /// The text of what went wrong; the banner shows it, this keeps it for the screen.
  public var errorKey: L10nKey?

  public init(
    isLoading: Bool = false,
    isBiometricsEnabled: Bool = false,
    setupComplete: Bool = false,
    errorKey: L10nKey? = nil
  ) {
    self.isLoading = isLoading
    self.isBiometricsEnabled = isBiometricsEnabled
    self.setupComplete = setupComplete
    self.errorKey = errorKey
  }
}

/// The biometrics screen's logic: nyx-android's `ui/biometrics/BiometricsViewModel.kt`. It stores
/// whether biometric unlock is wanted; the screen asks the device (`BiometricsScreenModel`).
/// Turning it on first wraps the data keys, which PIN setup loaded into the key gate, in the
/// biometric Keychain item (`BiometricVault.enrol()`), and stores the choice only when that
/// worked.
@MainActor
@Observable
public final class BiometricsViewModel: BaseViewModel {
  public private(set) var state = BiometricsUiState()
  /// The progress of storing the choice.
  public private(set) var setupState: OperationState<Void> = .idle

  private let enableBiometricsUseCase:
    any UseCase<EnableBiometricsUseCase.Params, EnableBiometricsUseCase.Result>
  private let biometricVault: any BiometricVault

  public init(
    enableBiometricsUseCase:
      any UseCase<EnableBiometricsUseCase.Params, EnableBiometricsUseCase.Result>,
    biometricVault: any BiometricVault,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.enableBiometricsUseCase = enableBiometricsUseCase
    self.biometricVault = biometricVault
    super.init(logCategory: .onboarding, globalErrorHandler: globalErrorHandler)
  }

  /// Stores `enabled` as the biometrics choice.
  ///
  /// A failure, of the wrap or of the store, is shown in the banner; one that throws also lets the
  /// screen go on.
  public func setBiometricsEnabled(_ enabled: Bool) {
    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      // A failure that throws must not leave the screen loading
      defer { state.isLoading = false }
      state.isLoading = true
      state.errorKey = nil

      if enabled {
        do {
          try await biometricVault.enrol()
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          // The wrap failed: the choice is not stored, and the screen says so
          fail(message: "Biometric unlock could not be set up")
          return
        }
      }

      switch try await enableBiometricsUseCase(
        EnableBiometricsUseCase.Params(enableBiometrics: enabled))
      {
      case .success:
        state.isLoading = false
        state.isBiometricsEnabled = enabled
        state.setupComplete = true
        setupState = .success(())
      case .error(let message):
        fail(message: message)
      }
    }
  }

  /// Stops the loading, keeps the text for the screen and tells the person in the banner.
  private func fail(message: String) {
    state.isLoading = false
    state.errorKey = .biometricsSetupFailed
    showBanner(
      .actionFailed(
        message: "Biometrics step failed", messageKey: L10nKey.biometricsSetupFailed.rawValue))
    setupState = .error(message: message)
  }

  public func enableBiometrics() {
    setBiometricsEnabled(true)
  }

  public func skipBiometrics() {
    setBiometricsEnabled(false)
  }
}
