import NyxDomain
import os

/// `OnboardingRepository` in memory: the port of nyx-android's
/// `data/repository/OnboardingRepositoryImpl.kt`, which holds the onboarding flow's data while it
/// is set up so nothing sensitive passes through navigation arguments.
///
/// Nothing is stored: the values live as long as this instance, and an app that stops part-way
/// through onboarding starts it again. Each method reads or changes them under one lock.
public final class OnboardingRepositoryImpl: OnboardingRepository {
  private struct State: Sendable {
    var temporaryPin: String?
    var temporaryBiometricsEnabled = false
    var temporaryDisplayName = ""
    var temporaryAvatar = ""
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Holds `pin`, the stored PIN record `PinProtector` made, never the PIN itself.
  public func setPin(_ pin: String) async throws {
    state.withLock { $0.temporaryPin = pin }
  }

  public func getPin() async throws -> String? {
    state.withLock { $0.temporaryPin }
  }

  public func setBiometricsEnabled(_ enabled: Bool) async throws {
    state.withLock { $0.temporaryBiometricsEnabled = enabled }
  }

  /// The biometrics choice held; false until one is set.
  public func isBiometricsEnabled() async throws -> Bool {
    state.withLock { $0.temporaryBiometricsEnabled }
  }

  public func setUserInfo(displayName: String, avatar: String) async throws {
    state.withLock { state in
      state.temporaryDisplayName = displayName
      state.temporaryAvatar = avatar
    }
  }

  /// The display name held, or nil when it is empty.
  public func getDisplayName() async throws -> String? {
    state.withLock { $0.temporaryDisplayName.isEmpty ? nil : $0.temporaryDisplayName }
  }

  /// The avatar held, or nil when it is empty.
  public func getAvatar() async throws -> String? {
    state.withLock { $0.temporaryAvatar.isEmpty ? nil : $0.temporaryAvatar }
  }

  public func setDisplayName(_ displayName: String) async throws {
    state.withLock { $0.temporaryDisplayName = displayName }
  }

  public func setAvatar(_ avatar: String) async throws {
    state.withLock { $0.temporaryAvatar = avatar }
  }

  /// Clears every value held, once onboarding is complete.
  public func clearData() async throws {
    state.withLock { $0 = State() }
  }

  /// `clearData()`.
  public func clearAll() async throws {
    try await clearData()
  }
}
