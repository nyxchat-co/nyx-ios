import NyxDesignSystem
import NyxDomain
import NyxFoundation
import os

/// A device whose biometric state and prompt a test sets: the stand-in for the
/// `BiometricManager` and `BiometricPrompt` the biometrics and login screens of Android read.
public final class FakeBiometricsDevice: BiometricsDevice {
  private struct State {
    var status: BiometricAuthenticationStatus
    var outcome: BiometricPromptOutcome
    var opensSettings: Bool
    var prompts: [String] = []
    var cancelTitles: [String] = []
    var settingsOpened = 0
    var statusReads = 0
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(
    status: BiometricAuthenticationStatus = .success,
    outcome: BiometricPromptOutcome = .succeeded,
    opensSettings: Bool = true
  ) {
    state = OSAllocatedUnfairLock(
      initialState: State(status: status, outcome: outcome, opensSettings: opensSettings))
  }

  /// The reasons of the prompts shown so far.
  public var prompts: [String] { state.withLock { $0.prompts } }
  /// The cancel buttons' titles of the prompts shown so far.
  public var cancelTitles: [String] { state.withLock { $0.cancelTitles } }
  /// How many times the settings were opened.
  public var settingsOpened: Int { state.withLock { $0.settingsOpened } }
  /// How many times the biometric state was read.
  public var statusReads: Int { state.withLock { $0.statusReads } }

  public func setStatus(_ status: BiometricAuthenticationStatus) {
    state.withLock { $0.status = status }
  }

  public func canAuthenticate() -> BiometricAuthenticationStatus {
    state.withLock { state in
      state.statusReads += 1
      return state.status
    }
  }

  @MainActor
  public func authenticate(reason: String, cancelTitle: String) async -> BiometricPromptOutcome {
    state.withLock { state in
      state.prompts.append(reason)
      state.cancelTitles.append(cancelTitle)
      return state.outcome
    }
  }

  @MainActor
  public func openBiometricSettings() async -> Bool {
    state.withLock { state in
      state.settingsOpened += 1
      return state.opensSettings
    }
  }
}
