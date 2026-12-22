import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The use cases of the auth stream that nyx-android has no test of: `GetUserProfileUseCase`,
/// `GetLockScreenProfileUseCase` and `RemovePushRegistrationUseCase`, each a call handed to its
/// repository.
@Suite(.timeLimit(.minutes(1)))
struct AuthPassThroughUseCaseTests {
  @Test("should answer with the current user")
  func currentUser() async throws {
    let userRepository = FakeUserRepository()
    let user = User(displayName: "Mark Anderson", avatar: nil, biometricsEnabled: false)
    userRepository.stub { $0.getCurrentUser = { user } }

    let result = try await GetUserProfileUseCase(userRepository: userRepository)()

    #expect(result == .success(user))
  }

  @Test("should answer NoUser when there is no current user")
  func noUser() async throws {
    let result = try await GetUserProfileUseCase(userRepository: FakeUserRepository())()

    #expect(result == .noUser)
  }

  @Test("should let a failed read of the user through, as Android's use case does")
  func failedReadThrows() async {
    let userRepository = FakeUserRepository()
    userRepository.stub { $0.getCurrentUser = { throw TestFailure("store unreadable") } }

    await #expect(throws: TestFailure("store unreadable")) {
      try await GetUserProfileUseCase(userRepository: userRepository)()
    }
  }

  @Test(
    "should answer the lock screen's profile, or NoUser when setup is not complete",
    arguments: [
      (
        LockScreenProfile(biometricsEnabled: true),
        GetLockScreenProfileUseCase.Result.success(
          LockScreenProfile(biometricsEnabled: true))
      ),
      (nil, GetLockScreenProfileUseCase.Result.noUser),
    ])
  func lockScreenProfile(
    stored: LockScreenProfile?, expected: GetLockScreenProfileUseCase.Result
  ) async throws {
    let userRepository = FakeUserRepository()
    userRepository.stub { $0.getLockScreenProfile = { stored } }

    #expect(try await GetLockScreenProfileUseCase(userRepository: userRepository)() == expected)
  }

  @Test("should hand the push registration's removal to the repository")
  func removesThePushRegistration() async {
    let repository = FakePushRegistrationRepository()

    await RemovePushRegistrationUseCase(repository: repository)()

    #expect(repository.calls == [.removeRegistration])
  }
}
