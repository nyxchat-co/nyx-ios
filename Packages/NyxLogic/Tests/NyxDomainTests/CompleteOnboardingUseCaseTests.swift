import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `CompleteOnboardingUseCase`: the setup data moves from the temporary store to the permanent one
/// in order, a missing name or PIN stops it before anything is stored, and a failure keeps the
/// temporary data for the next attempt. Ported from nyx-android's `CompleteOnboardingUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct CompleteOnboardingUseCaseTests {
  private let onboardingRepository = FakeOnboardingRepository()
  private let userRepository = FakeUserRepository()

  private func completeOnboarding() async throws -> CompleteOnboardingUseCase.Result {
    try await CompleteOnboardingUseCase(
      onboardingRepository: onboardingRepository, userRepository: userRepository)()
  }

  /// What the onboarding store holds.
  private func stubOnboarding(
    displayName: String?, avatar: String? = nil, pin: String?, biometricsEnabled: Bool
  ) {
    onboardingRepository.stub {
      $0.getDisplayName = { displayName }
      $0.getAvatar = { avatar }
      $0.getPin = { pin }
      $0.isBiometricsEnabled = { biometricsEnabled }
    }
  }

  private var saves: [FakeUserRepository.Call] {
    userRepository.calls.filter {
      if case .saveOnboardingProfile = $0 { return true }
      return false
    }
  }

  @Test("successful onboarding completion transfers all data correctly")
  func transfersEverything() async throws {
    // Given - the user has completed every setup step
    stubOnboarding(
      displayName: "John Doe", avatar: "avatar_url_123", pin: "123456", biometricsEnabled: true)
    let timeline = Timeline()
    userRepository.stub { $0.saveOnboardingProfile = { _, _, _ in timeline.record("save") } }
    onboardingRepository.stub { $0.clearAll = { timeline.record("clearAll") } }

    // When
    let result = try await completeOnboarding()

    // Then - stored for good, then the temporary data cleared
    #expect(result == .success)
    #expect(
      saves == [
        .saveOnboardingProfile(
          displayName: "John Doe", avatar: "avatar_url_123", biometricsEnabled: true)
      ])
    #expect(timeline.events == ["save", "clearAll"])
  }

  @Test("successful onboarding completion without avatar works correctly")
  func withoutAvatar() async throws {
    stubOnboarding(displayName: "Jane Smith", avatar: nil, pin: "654321", biometricsEnabled: false)

    let result = try await completeOnboarding()

    // The absent avatar is passed through as nil; the repository skips that write
    #expect(result == .success)
    #expect(
      saves == [
        .saveOnboardingProfile(
          displayName: "Jane Smith", avatar: nil, biometricsEnabled: false)
      ])
    #expect(onboardingRepository.calls.contains(.clearAll))
  }

  @Test("missing display name prevents onboarding completion")
  func missingDisplayName() async throws {
    stubOnboarding(displayName: nil, avatar: "avatar_url", pin: "123456", biometricsEnabled: true)

    let result = try await completeOnboarding()

    #expect(result == .error(message: "Display name is required"))
    #expect(saves.isEmpty)
    #expect(!onboardingRepository.calls.contains(.clearAll))
  }

  @Test("empty display name prevents onboarding completion")
  func blankDisplayName() async throws {
    stubOnboarding(displayName: "   ", pin: "123456", biometricsEnabled: false)

    let result = try await completeOnboarding()

    #expect(result == .error(message: "Display name is required"))
  }

  @Test("missing PIN prevents onboarding completion")
  func missingPin() async throws {
    stubOnboarding(displayName: "John Doe", pin: nil, biometricsEnabled: false)

    let result = try await completeOnboarding()

    #expect(result == .error(message: "PIN is required"))
    #expect(saves.isEmpty)
    #expect(!onboardingRepository.calls.contains(.clearAll))
  }

  @Test("empty PIN prevents onboarding completion")
  func emptyPin() async throws {
    stubOnboarding(displayName: "John Doe", pin: "", biometricsEnabled: true)

    let result = try await completeOnboarding()

    #expect(result == .error(message: "PIN is required"))
  }

  @Test("storage error during data transfer is handled gracefully")
  func storageError() async throws {
    stubOnboarding(displayName: "John Doe", pin: "123456", biometricsEnabled: false)
    userRepository.stub {
      $0.saveOnboardingProfile = { _, _, _ in throw TestFailure("Storage system unavailable") }
    }

    let result = try await completeOnboarding()

    #expect(result == .error(message: "Storage system unavailable"))
    // The temporary data stays in place so the user can retry
    #expect(!onboardingRepository.calls.contains(.clearAll))
  }

  @Test("cleanup error during completion is handled gracefully")
  func cleanupError() async throws {
    stubOnboarding(displayName: "John Doe", pin: "123456", biometricsEnabled: false)
    onboardingRepository.stub { $0.clearAll = { throw TestFailure("Cleanup failed") } }

    let result = try await completeOnboarding()

    #expect(result == .error(message: "Cleanup failed"))
  }

  @Test("network error during completion provides helpful message")
  func messagelessError() async throws {
    stubOnboarding(displayName: "John Doe", pin: "123456", biometricsEnabled: true)
    userRepository.stub { $0.saveOnboardingProfile = { _, _, _ in throw MessagelessFailure() } }

    let result = try await completeOnboarding()

    #expect(result == .error(message: "Failed to complete onboarding"))
  }

  @Test("should rethrow cancellation from saveOnboardingProfile")
  func rethrowsCancellation() async {
    // Given - valid setup data, and the caller's task is cancelled while the profile write runs
    stubOnboarding(displayName: "John Doe", pin: "123456", biometricsEnabled: false)
    userRepository.stub { $0.saveOnboardingProfile = { _, _, _ in throw CancellationError() } }

    // When / Then - the cancellation propagates, so the caller stops instead of reporting a
    // failure
    await #expect(throws: CancellationError.self) { try await completeOnboarding() }
    // The temporary data stays in place so the next attempt can complete onboarding
    #expect(!onboardingRepository.calls.contains(.clearAll))
  }

  @Test("biometrics disabled state is preserved correctly")
  func biometricsDisabled() async throws {
    stubOnboarding(
      displayName: "Privacy User", avatar: nil, pin: "999999", biometricsEnabled: false)

    let result = try await completeOnboarding()

    #expect(result == .success)
    #expect(
      saves == [
        .saveOnboardingProfile(
          displayName: "Privacy User", avatar: nil, biometricsEnabled: false)
      ])
  }

  @Test("all required validation steps are performed in correct order")
  func validationOrder() async throws {
    // Given - both the name and the PIN are invalid
    stubOnboarding(displayName: "", pin: "", biometricsEnabled: false)

    let result = try await completeOnboarding()

    // Then - the first check, the display name, is the one reported
    #expect(result == .error(message: "Display name is required"))
    #expect(saves.isEmpty)
  }
}
