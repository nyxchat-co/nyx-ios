import NyxFoundation

/// Completes onboarding: moves everything onboarding collected from its temporary store to the
/// permanent one.
public struct CompleteOnboardingUseCase: NoParamsUseCase {
  public enum Result: Sendable, Hashable {
    case success
    case error(message: String)
  }

  private let onboardingRepository: any OnboardingRepository
  private let userRepository: any UserRepository

  public init(onboardingRepository: any OnboardingRepository, userRepository: any UserRepository) {
    self.onboardingRepository = onboardingRepository
    self.userRepository = userRepository
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.error`, and the
  ///   temporary data stays in place for the next attempt.
  public func callAsFunction() async throws -> Result {
    do {
      let displayName = try await onboardingRepository.getDisplayName()
      let avatar = try await onboardingRepository.getAvatar()
      let pin = try await onboardingRepository.getPin()
      let biometricsEnabled = try await onboardingRepository.isBiometricsEnabled()

      guard let displayName, !displayName.isBlank else {
        return .error(message: "Display name is required")
      }
      guard let pin, !pin.isEmpty else {
        return .error(message: "PIN is required")
      }

      try await userRepository.saveOnboardingProfile(
        displayName: displayName, avatar: avatar, biometricsEnabled: biometricsEnabled)

      try await onboardingRepository.clearAll()

      return .success
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(message: throwableMessage(error) ?? "Failed to complete onboarding")
    }
  }
}

/// Decides where the app opens: `StartDestination.login` once onboarding has finished on this
/// device, `StartDestination.welcome` otherwise. nyx-android's `GetStartDestinationUseCase`
/// without its wipe of an old install, which `InstallReset` does before the container exists.
///
/// A committed key vault on the device means a finished setup whatever the preferences say: an
/// unreadable or lost setup flag opens `.login` with `Result.checkFailed` set, never `.welcome`,
/// since onboarding there would set up a new PIN over the keys of every message on the device. A
/// finished setup commits a vault that an interrupted setup left uncommitted, quietly.
///
/// Any other failure falls back to `.welcome` with `Result.checkFailed` set and the error's
/// message, if it had one, in `Result.error`; only cancellation is rethrown. The caller maps the
/// answer to a route.
public struct GetStartDestinationUseCase: NoParamsUseCase {
  public struct Result: Sendable, Hashable {
    /// Where to open; `.welcome` when `checkFailed`, unless a committed vault says the setup
    /// finished.
    public var destination: StartDestination
    /// The failure's message for the UI. Nil on success, and also on a failure whose error
    /// carried no message, so `checkFailed` is the failure signal to branch on.
    public var error: String?
    /// True when the setup read threw, or the setup flag is lost while the vault is committed.
    /// `destination` is then a fallback rather than an answer about this device's setup.
    public var checkFailed: Bool

    public init(destination: StartDestination, error: String? = nil, checkFailed: Bool = false) {
      self.destination = destination
      self.error = error
      self.checkFailed = checkFailed
    }
  }

  private let userRepository: any UserRepository
  private let pinProtector: any PinProtector

  public init(userRepository: any UserRepository, pinProtector: any PinProtector) {
    self.userRepository = userRepository
    self.pinProtector = pinProtector
  }

  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws -> Result {
    do {
      return try await decide()
    } catch let cancellation as CancellationError {
      // A cancelled caller stops here; only genuine failures take the fallback below.
      throw cancellation
    } catch {
      // Even when the check fails, a screen shows: the login when a committed vault says this
      // device has a finished setup, the welcome screen otherwise.
      let committed = try await hasCommittedVault()
      return Result(
        destination: committed ? .login : .welcome, error: throwableMessage(error),
        checkFailed: true)
    }
  }

  private func decide() async throws -> Result {
    if try await userRepository.isSetupComplete() {
      // A setup whose vault commit failed or was cut off by a process death catches up here
      try await commitQuietly()
      return Result(destination: .login)
    }
    if try await hasCommittedVault() {
      return Result(destination: .login, checkFailed: true)
    }
    return Result(destination: .welcome)
  }

  /// Whether a committed vault is there; a vault that cannot be read counts as none.
  private func hasCommittedVault() async throws -> Bool {
    do {
      return try await pinProtector.hasCommittedVault()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return false
    }
  }

  private func commitQuietly() async throws {
    do {
      try await pinProtector.commit()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The vault stays uncommitted; the next launch tries again
    }
  }
}

/// Brings back the setup flag of a device whose key vault is committed and whose flag was lost
/// (`GetStartDestinationUseCase`'s `.login` with `checkFailed`), once a PIN has opened that vault.
///
/// Without it the PIN unlocks and the next launch is in the same state: no profile can be read
/// (it is read only while the flag is set), so the app never shows the user's name or settings
/// again. Best effort: a failed write is logged and the login goes on, the next PIN repairs it.
public struct RepairSetupFlagUseCase: NoParamsUseCase {
  private let userRepository: any UserRepository
  private let log: NyxLog

  public init(userRepository: any UserRepository, log: NyxLog = NyxLog(.lock)) {
    self.userRepository = userRepository
    self.log = log
  }

  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws {
    do {
      if try await !userRepository.isSetupComplete() {
        try await userRepository.repairSetupFlag()
        log.info("Setup flag written again after a PIN opened the vault")
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("Could not write the setup flag again: \(errorTypeName(error))")
    }
  }
}

/// Saves the profile entered during onboarding to the temporary onboarding store: nyx-android's
/// `SaveUserProfileUseCase`.
public struct SaveUserProfileUseCase: UseCase {
  public struct Params: Sendable, Hashable {
    public var displayName: String
    public var avatar: String?

    public init(displayName: String, avatar: String?) {
      self.displayName = displayName
      self.avatar = avatar
    }
  }

  public enum Result: Sendable, Hashable {
    case success
    case error(message: String)
  }

  /// The longest display name, in UTF-16 code units as Kotlin's `length` counts them, before the
  /// name is trimmed.
  static let maxDisplayNameLength = 50

  private let onboardingRepository: any OnboardingRepository

  public init(onboardingRepository: any OnboardingRepository) {
    self.onboardingRepository = onboardingRepository
  }

  /// Every failure is `Result.error`, a cancellation included, as Android's catches every
  /// exception.
  public func callAsFunction(_ params: Params) async -> Result {
    do {
      if params.displayName.isBlank {
        return .error(message: "Display name cannot be empty")
      }

      if params.displayName.kotlinLength > Self.maxDisplayNameLength {
        return .error(message: "Display name is too long")
      }

      try await onboardingRepository.setDisplayName(params.displayName.kotlinTrimmed)
      if let avatar = params.avatar { try await onboardingRepository.setAvatar(avatar) }

      return .success
    } catch {
      return .error(message: throwableMessage(error) ?? "Failed to save user profile")
    }
  }
}
