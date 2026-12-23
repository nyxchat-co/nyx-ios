import CoreGraphics
import NyxFoundation

/// The current user's profile.
public struct GetUserProfileUseCase: NoParamsUseCase {
  public enum Result: Sendable, Hashable {
    case success(User)
    case noUser
  }

  private let userRepository: any UserRepository

  public init(userRepository: any UserRepository) {
    self.userRepository = userRepository
  }

  /// - Throws: what the repository throws, as Android's use case lets it through.
  public func callAsFunction() async throws -> Result {
    if let user = try await userRepository.getCurrentUser() {
      return .success(user)
    }
    return .noUser
  }
}

/// What the lock screen needs of the user before the PIN: `UserRepository.getLockScreenProfile()`
/// as a use case, for the login.
public struct GetLockScreenProfileUseCase: NoParamsUseCase {
  public enum Result: Sendable, Hashable {
    case success(LockScreenProfile)
    case noUser
  }

  private let userRepository: any UserRepository

  public init(userRepository: any UserRepository) {
    self.userRepository = userRepository
  }

  /// - Throws: what the repository throws.
  public func callAsFunction() async throws -> Result {
    if let profile = try await userRepository.getLockScreenProfile() {
      return .success(profile)
    }
    return .noUser
  }
}

/// Renames an existing account.
///
/// The onboarding counterpart, `SaveUserProfileUseCase`, writes into the temporary setup store and
/// would do nothing from Settings. This one goes to `ControlOutboxRepository`, which persists the
/// name and owes it to every contact and group; the flush runs on a task of its own, so leaving
/// Settings right after does not cancel the send.
///
/// The rule is onboarding's exactly: not blank once trimmed, at most `maxLength` characters, so a
/// name accepted at setup can always be saved again. A stricter, ASCII-only rule would lock
/// accented and non-Latin names created during onboarding out of ever being edited.
public struct UpdateDisplayNameUseCase: UseCase {
  /// The cap the onboarding screen and use case enforce, in UTF-16 code units as Kotlin's `length`
  /// counts them.
  public static let maxLength = AppConstants.Validation.maxDisplayNameLength

  public struct Params: Sendable, Hashable {
    public var displayName: String

    public init(displayName: String) {
      self.displayName = displayName
    }
  }

  public enum Result: Sendable, Hashable {
    case success

    /// The name failed the rule. Carries a `Reason` rather than a message, so the presentation
    /// layer picks the localized string.
    case invalid(Reason)

    case error(message: String)

    /// Why a name failed the rule. The raw value is the Kotlin name.
    public enum Reason: String, Sendable, Hashable, CaseIterable {
      case empty = "EMPTY"
      case tooLong = "TOO_LONG"
    }
  }

  private let controlOutbox: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(controlOutbox: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.controlOutbox = controlOutbox
    self.flush = flush
  }

  /// - Throws: `CancellationError` only; every other failure is `Result.error`.
  public func callAsFunction(_ params: Params) async throws -> Result {
    do {
      let trimmed = params.displayName.kotlinTrimmed
      if trimmed.isEmpty { return .invalid(.empty) }
      if trimmed.kotlinLength > Self.maxLength { return .invalid(.tooLong) }
      guard try await controlOutbox.setDisplayName(trimmed) else {
        return .error(message: "The name can no longer be revised")
      }
      Task { [flush] in _ = try? await flush() }
      return .success
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(message: throwableMessage(error) ?? "Failed to update the display name")
    }
  }
}

/// A deterministic avatar for a seed: nyx-android's `GenerateAvatarUseCase`, over
/// `AvatarRepository`.
///
/// Android's `catch (e: Exception)` also catches a `CancellationException`; this one lets a
/// cancellation through instead of turning it into an error result.
public struct GenerateAvatarUseCase: Sendable {
  /// The avatar's side in pixels when the caller names none, as on Android.
  public static let defaultSize = 128

  public enum Result: Sendable, Equatable {
    case success(CGImage)
    case error(message: String)
  }

  private let avatarRepository: any AvatarRepository

  public init(avatarRepository: any AvatarRepository) {
    self.avatarRepository = avatarRepository
  }

  /// The avatar of `seed`, `size` pixels square.
  ///
  /// - Throws: `CancellationError` only; every other failure is `Result.error`, with Kotlin's
  ///   message: "Failed to generate avatar" for no image, and "Avatar generation failed: " and the
  ///   error's message (`null` when it has none) for a throw.
  public func callAsFunction(seed: String, size: Int = defaultSize) async throws -> Result {
    do {
      if let image = try await avatarRepository.generateAvatar(seed: seed, size: size) {
        return .success(image)
      }
      return .error(message: "Failed to generate avatar")
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(message: "Avatar generation failed: \(throwableMessage(error) ?? "null")")
    }
  }
}
