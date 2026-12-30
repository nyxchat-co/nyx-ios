import Foundation
import NyxFoundation

/// Records that the user accepted the finding the security warning described: nyx-android's
/// `AcknowledgeDeviceIntegrityRiskUseCase`. Release builds then let a medium-level result through
/// once each of its findings has been accepted; high and critical results keep raising the warning.
///
/// Synchronous, so the acknowledgement is recorded before the caller hides the warning.
public struct AcknowledgeDeviceIntegrityRiskUseCase: Sendable {
  private let deviceIntegrityRepository: any DeviceIntegrityRepository

  public init(deviceIntegrityRepository: any DeviceIntegrityRepository) {
    self.deviceIntegrityRepository = deviceIntegrityRepository
  }

  /// - Throws: when the acknowledgement cannot be stored; the caller keeps the warning up then.
  public func callAsFunction(_ finding: DeviceIntegrity.Finding) throws {
    try deviceIntegrityRepository.acknowledgeRisk(finding)
  }
}

/// Replaces the stored PIN, verifying the current one again first: nyx-android's
/// `ChangePinUseCase`.
///
/// Apart from onboarding's PIN setup, which keeps the PIN in the onboarding store until setup
/// completes, this goes through `SecurityRepository.updatePin(currentPin:newPin:)`, which keys and
/// stores the new record. The repository checks the current PIN again even though the Settings
/// flow has already validated it: the two checks are separated by however long the user spends
/// typing a new PIN, and the write must not be reachable without the current secret.
public struct ChangePinUseCase: UseCase {
  public struct Params: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public var currentPin: String
    public var newPin: String

    public init(currentPin: String, newPin: String) {
      self.currentPin = currentPin
      self.newPin = newPin
    }

    /// The PINs' lengths only, so a log or a crash report never shows them.
    public var description: String {
      "Params(currentPin: <\(currentPin.utf16.count) characters>, "
        + "newPin: <\(newPin.utf16.count) characters>)"
    }

    public var debugDescription: String { description }
  }

  public enum Result: Sendable, Hashable {
    /// The PIN changed. `duressPinCleared` is true when a duress PIN was set and a PIN change
    /// turned it off.
    case success(duressPinCleared: Bool)
    /// The current PIN given no longer matches what is stored.
    case incorrectCurrentPin
    /// The new PIN is not one `PinPolicy` accepts.
    case invalidNewPin
    /// The new PIN is the one already in use, so changing it would achieve nothing.
    case sameAsCurrentPin
    case error(message: String)
  }

  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.error`.
  public func callAsFunction(_ params: Params) async throws -> Result {
    do {
      if !PinPolicy.isValid(params.newPin) { return .invalidNewPin }
      if params.newPin.utf16.elementsEqual(params.currentPin.utf16) { return .sameAsCurrentPin }
      switch try await securityRepository.updatePin(
        currentPin: params.currentPin, newPin: params.newPin)
      {
      case .changed: return .success(duressPinCleared: false)
      case .changedDuressPinCleared: return .success(duressPinCleared: true)
      case .incorrectCurrent: return .incorrectCurrentPin
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // Deliberately does not echo the error: anything thrown from the PIN path could carry key
      // material or the entered digits into a UI string.
      return .error(message: "Failed to change the PIN")
    }
  }
}

/// Sets the duress PIN: a second PIN that erases the app on this phone when it is typed where a PIN
/// is checked. Nyx-android's `SetDuressPinUseCase`. The current PIN is checked again by the
/// repository, and counts toward the same lockout as any PIN.
///
/// The checks here are the cheap ones, so a PIN that cannot be right never costs an attempt: the
/// duress PIN must be a PIN `PinPolicy` accepts and not equal to the current PIN. The vault makes
/// the check that holds: it compares what the two PINs derive.
public struct SetDuressPinUseCase: UseCase {
  public struct Params: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public var currentPin: String
    public var duressPin: String

    public init(currentPin: String, duressPin: String) {
      self.currentPin = currentPin
      self.duressPin = duressPin
    }

    /// The PINs' lengths only, so a log or a crash report never shows them.
    public var description: String {
      "Params(currentPin: <\(currentPin.utf16.count) characters>, "
        + "duressPin: <\(duressPin.utf16.count) characters>)"
    }

    public var debugDescription: String { description }
  }

  public enum Result: Sendable, Hashable {
    case success
    /// The supplied current PIN does not match, or the PIN is locked out.
    case incorrectCurrentPin
    /// The duress PIN is the PIN itself.
    case sameAsPin
    /// The duress PIN is not one `PinPolicy` accepts.
    case invalidPin
    case error(message: String)
  }

  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.error`.
  public func callAsFunction(_ params: Params) async throws -> Result {
    do {
      if !PinPolicy.isValid(params.duressPin) { return .invalidPin }
      if params.duressPin.utf16.elementsEqual(params.currentPin.utf16) { return .sameAsPin }
      switch try await securityRepository.setDuressPin(
        currentPin: params.currentPin, duressPin: params.duressPin)
      {
      case .done: return .success
      case .incorrectCurrent: return .incorrectCurrentPin
      case .sameAsPin: return .sameAsPin
      case .invalid: return .invalidPin
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // Deliberately does not echo the error, as `ChangePinUseCase` does.
      return .error(message: "Failed to set the duress PIN")
    }
  }
}

/// Turns the duress PIN off, checking the current PIN again first, as `SetDuressPinUseCase` does.
public struct ClearDuressPinUseCase: UseCase {
  public struct Params: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public var currentPin: String

    public init(currentPin: String) {
      self.currentPin = currentPin
    }

    /// The PIN's length only, so a log or a crash report never shows it.
    public var description: String { "Params(currentPin: <\(currentPin.utf16.count) characters>)" }

    public var debugDescription: String { description }
  }

  public enum Result: Sendable, Hashable {
    case success
    /// The supplied current PIN does not match, or the PIN is locked out.
    case incorrectCurrentPin
    case error(message: String)
  }

  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.error`.
  public func callAsFunction(_ params: Params) async throws -> Result {
    do {
      switch try await securityRepository.clearDuressPin(currentPin: params.currentPin) {
      case .done: return .success
      case .incorrectCurrent: return .incorrectCurrentPin
      case .sameAsPin, .invalid:
        // Not answers to a clear; a failure all the same
        return .error(message: "Failed to turn off the duress PIN")
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return .error(message: "Failed to turn off the duress PIN")
    }
  }
}

/// Whether a duress PIN is set. The vault answers only while the session holds the data keys, so
/// ask it after a PIN step-up; with no keys the answer is false, whatever is set. Nyx-android's
/// `GetDuressPinStatusUseCase`.
public struct GetDuressPinStatusUseCase: NoParamsUseCase {
  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  public func callAsFunction() async throws -> Bool {
    try await securityRepository.isDuressPinSet()
  }
}

/// Runs jailbreak detection and the app integrity checks, unless they found nothing within the
/// check interval: nyx-android's `CheckDeviceIntegrityUseCase`. The checks run off the caller's actor, so
/// this is safe to call from the main actor; the outcome arrives through
/// `ObserveDeviceIntegrityUseCase`.
public struct CheckDeviceIntegrityUseCase: Sendable {
  private let deviceIntegrityRepository: any DeviceIntegrityRepository

  public init(deviceIntegrityRepository: any DeviceIntegrityRepository) {
    self.deviceIntegrityRepository = deviceIntegrityRepository
  }

  public func callAsFunction() async throws {
    try await deviceIntegrityRepository.checkDeviceIntegrity()
  }
}

/// Reads the user's chosen app lock timeout.
///
/// Synchronous on purpose: the app lock runs it inside a lifecycle callback and has to decide
/// whether to lock before the frame that would otherwise show authenticated content. Waiting here
/// would leave a window in which decrypted conversations are on screen while the timeout is still
/// being read.
public struct GetAppLockTimeoutUseCase: NoParamsSyncUseCase {
  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// The stored rung, or `AppLockTimeout.oneMinute` for a stored value that is none.
  ///
  /// - Throws: when the stored timeout cannot be read; the caller locks then.
  public func callAsFunction() throws -> AppLockTimeout {
    AppLockTimeout.fromMillisOrDefault(try securityRepository.getAppLockTimeoutMs())
  }
}

/// Whether biometric unlock can be offered on this device, and if not, why: nyx-android's
/// `GetBiometricAvailabilityUseCase`.
///
/// Settings needs all three answers, not a boolean: an enrollable device gets the "set it up in
/// your device settings" modal, a device with no sensor gets the row hidden entirely, and only an
/// enrolled device gets a live toggle.
public struct GetBiometricAvailabilityUseCase: NoParamsUseCase {
  public enum Result: String, Sendable, Hashable, CaseIterable {
    /// A sensor and at least one enrolled biometric: the toggle is usable.
    case available = "AVAILABLE"
    /// A sensor and nothing enrolled: offer to open the system's settings.
    case notEnrolled = "NOT_ENROLLED"
    /// No usable sensor, or the status could not be read: hide the row.
    case unsupported = "UNSUPPORTED"
  }

  private let biometricsRepository: any BiometricsRepository

  public init(biometricsRepository: any BiometricsRepository) {
    self.biometricsRepository = biometricsRepository
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.unsupported`.
  public func callAsFunction() async throws -> Result {
    do {
      if try await biometricsRepository.isBiometricAvailable() { return .available }
      if try await biometricsRepository.canEnrollBiometric() { return .notEnrolled }
      return .unsupported
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return .unsupported
    }
  }
}

/// Follows the device integrity checks and decides, for each one, whether the security warning
/// has to be raised: the device is insecure and the security policy withholds use of the app.
///
/// The policy is read as each check arrives, so an acknowledgement given in between is honoured.
/// A secure device never consults the policy.
public struct ObserveDeviceIntegrityUseCase: Sendable {
  private let deviceIntegrityRepository: any DeviceIntegrityRepository

  public init(deviceIntegrityRepository: any DeviceIntegrityRepository) {
    self.deviceIntegrityRepository = deviceIntegrityRepository
  }

  /// Hot, as `DeviceIntegrityRepository.observeDeviceIntegrity()`: one status per check, until the
  /// caller stops iterating.
  public func callAsFunction() -> AsyncStream<DeviceIntegrityStatus> {
    let repository = deviceIntegrityRepository
    let integrities = repository.observeDeviceIntegrity()
    return AsyncStream { continuation in
      let task = Task {
        for await integrity in integrities {
          continuation.yield(
            DeviceIntegrityStatus(
              integrity: integrity,
              requiresWarning: !integrity.isSecure && !repository.isAppUsageAllowed(),
              pendingFindings: Self.pendingFindings(of: integrity, in: repository)
            )
          )
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private static func pendingFindings(
    of integrity: DeviceIntegrity, in repository: any DeviceIntegrityRepository
  ) -> [DeviceIntegrity.Finding] {
    if integrity.findings.isEmpty { return [] }
    // An acknowledgement counts for nothing at high and critical
    let acknowledged =
      integrity.threatLevel >= .high ? [] : repository.acknowledgedFindings()
    return integrity.findings.subtracting(acknowledged).sorted()
  }
}

/// Stores the user's app lock timeout.
///
/// Takes an `AppLockTimeout` rung rather than a millisecond count, so an arbitrary value can never
/// reach storage: the enum is the whitelist.
public struct SetAppLockTimeoutUseCase: UseCase {
  public struct Params: Sendable, Hashable {
    public var timeout: AppLockTimeout

    public init(timeout: AppLockTimeout) {
      self.timeout = timeout
    }
  }

  public enum Result: Sendable, Hashable {
    case success
    case error(message: String)
  }

  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.error`.
  public func callAsFunction(_ params: Params) async throws -> Result {
    do {
      try await securityRepository.setAppLockTimeoutMs(params.timeout.millis)
      return .success
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return .error(message: message(of: error) ?? "Failed to save the app lock timeout")
    }
  }
}

/// Turns biometric unlock on or off for an account that is already set up: nyx-android's
/// `SetBiometricsEnabledUseCase`.
///
/// Apart from onboarding, which keeps the choice in its own store until setup finishes, this
/// writes through `SecurityRepository` to the encrypted preferences. Enabling also marks
/// biometrics as configured, because the caller only reaches this point after the user has passed
/// a live biometric prompt. Disabling leaves the configured flag alone: the enrollment on the
/// device is still there, the user has only opted out of using it here.
public struct SetBiometricsEnabledUseCase: UseCase {
  public struct Params: Sendable, Hashable {
    public var enabled: Bool

    public init(enabled: Bool) {
      self.enabled = enabled
    }
  }

  public enum Result: Sendable, Hashable {
    case success
    case error(message: String)
  }

  private let securityRepository: any SecurityRepository

  public init(securityRepository: any SecurityRepository) {
    self.securityRepository = securityRepository
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.error`.
  public func callAsFunction(_ params: Params) async throws -> Result {
    do {
      try await securityRepository.setBiometricsEnabled(params.enabled)
      return .success
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return .error(
        message: message(of: error) ?? "Failed to update the biometric unlock preference")
    }
  }
}

/// The text an error carries for the user, as Kotlin's `Throwable.message`: an `AppError`'s
/// message or a `LocalizedError`'s description; nil for any other error, such as a
/// `KeychainError`, whose status code is no text for the user.
private func message(of error: any Error) -> String? {
  if let appError = error as? AppError { return appError.message }
  return (error as? any LocalizedError)?.errorDescription
}

/// Whether the phone has a passcode; onboarding, the restore screens and Settings warn when it has
/// none.
public struct HasSecureLockScreenUseCase: NoParamsSyncUseCase {
  private let deviceLockState: any DeviceLockState

  public init(deviceLockState: any DeviceLockState) {
    self.deviceLockState = deviceLockState
  }

  public func callAsFunction() throws -> Bool { deviceLockState.hasSecureLockScreen() }
}
