/// Ends a PIN lockout that is down to its last second.
/// The login screen calls it when its countdown gets there, without depending on the data layer;
/// the repository decides what ends.
public struct ClearExpiredLockoutUseCase: NoParamsUseCase {
  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// `SecurityRepository.clearExpiredLockout()`.
  ///
  /// - Throws: what the repository throws.
  public func callAsFunction() async throws {
    try await securityRepository.clearExpiredLockout()
  }
}

/// Records the biometrics choice of onboarding.
public struct EnableBiometricsUseCase: UseCase {
  public struct Params: Sendable, Hashable {
    public var enableBiometrics: Bool

    public init(enableBiometrics: Bool) {
      self.enableBiometrics = enableBiometrics
    }
  }

  public enum Result: Sendable, Hashable {
    case success
    case error(message: String)
  }

  private let onboardingRepository: any OnboardingRepository

  public init(onboardingRepository: any OnboardingRepository) {
    self.onboardingRepository = onboardingRepository
  }

  /// Every failure is `Result.error`, a cancellation included, as Android's catches every
  /// exception.
  public func callAsFunction(_ params: Params) async -> Result {
    do {
      try await onboardingRepository.setBiometricsEnabled(params.enableBiometrics)
      return .success
    } catch {
      return .error(message: throwableMessage(error) ?? "Failed to update biometrics preference")
    }
  }
}

/// The PIN attempt information and lockout status, for the UI to show a lockout without depending
/// on the data layer.
public struct GetPinAttemptInfoUseCase: Sendable {
  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// The repository's stream: the current information, then every change.
  public func callAsFunction() -> AsyncThrowingStream<PinAttemptInfo, any Error> {
    securityRepository.getPinAttemptInfo()
  }
}

/// Sets the PIN up during onboarding.
///
/// The PIN is turned into the key vault by `PinProtector`, the same vault the unlock and change-PIN
/// paths of `SecurityRepositoryImpl` check against, so setup and verification always agree on how
/// a PIN is checked; the keys the vault holds are loaded into the key gate. Only the marker record
/// the vault gives reaches the onboarding store; nothing here keeps the PIN.
public struct SetupPinUseCase: UseCase {
  public struct Params: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public var pin: String

    public init(pin: String) {
      self.pin = pin
    }

    /// The PIN's length only, so a log or a crash report never shows it.
    public var description: String { "Params(pin: <\(pin.utf16.count) characters>)" }

    public var debugDescription: String { description }
  }

  public enum Result: Sendable, Hashable {
    case success
    case error(message: String)
  }

  private let onboardingRepository: any OnboardingRepository
  private let pinProtector: any PinProtector

  public init(onboardingRepository: any OnboardingRepository, pinProtector: any PinProtector) {
    self.onboardingRepository = onboardingRepository
    self.pinProtector = pinProtector
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.error`.
  public func callAsFunction(_ params: Params) async throws -> Result {
    do {
      if !PinPolicy.isValid(params.pin) {
        return .error(message: "PIN must be \(PinPolicy.length) digits")
      }

      // Protect the PIN before saving. A Keychain error's own message is not echoed: nothing
      // thrown from the PIN path belongs in a UI string.
      let pinRecord: String
      do {
        pinRecord = try await pinProtector.protect(pin: params.pin)
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        return .error(message: "Failed to setup PIN")
      }

      try await onboardingRepository.setPin(pinRecord)

      return .success
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(message: throwableMessage(error) ?? "Failed to setup PIN")
    }
  }
}

/// Checks the PIN the user entered to authenticate: nyx-android's `ValidatePinUseCase`. It hands
/// the PIN to `SecurityRepository`, which counts the attempts and keeps the lockout, and answers
/// with what the login screen shows.
public struct ValidatePinUseCase: UseCase {
  public struct Params: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The PIN the user entered.
    public var enteredPin: String

    public init(enteredPin: String) {
      self.enteredPin = enteredPin
    }

    /// The PIN's length only, so a log or a crash report never shows it.
    public var description: String { "Params(enteredPin: <\(enteredPin.utf16.count) characters>)" }

    public var debugDescription: String { description }
  }

  public enum Result: Sendable, Hashable {
    /// The PIN is right.
    case success

    /// The PIN is wrong.
    case invalidPin

    /// The app is locked out after too many wrong PINs.
    case lockedOut(remainingSeconds: Int64)

    /// The PIN could not be checked.
    case error(ErrorType)

    /// Why the PIN could not be checked. The raw value is the Kotlin name.
    public enum ErrorType: String, Sendable, Hashable, CaseIterable {
      /// The repository answered with a failure other than a wrong PIN.
      case authenticationFailed = "AUTHENTICATION_FAILED"

      /// The check threw.
      case validationError = "VALIDATION_ERROR"
    }
  }

  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// Every failure is `Result.error(.validationError)`, a cancellation included, as Android's
  /// catches every exception.
  public func callAsFunction(_ params: Params) async -> Result {
    do {
      switch try await securityRepository.verifyPin(params.enteredPin) {
      case .success:
        return .success
      case .failure(let reason):
        return reason == .invalidCredentials ? .invalidPin : .error(.authenticationFailed)
      case .lockedOut(let remainingSeconds):
        return .lockedOut(remainingSeconds: remainingSeconds)
      }
    } catch {
      return .error(.validationError)
    }
  }
}
