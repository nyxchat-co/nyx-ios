import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `EnableBiometricsUseCase`: the choice reaches the onboarding store, and a failure is an error
/// result with the error's message or a fixed one. Ported from nyx-android's
/// `EnableBiometricsUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct EnableBiometricsUseCaseTests {
  private let onboardingRepository = FakeOnboardingRepository()

  private func enableBiometrics(_ enable: Bool) async -> EnableBiometricsUseCase.Result {
    await EnableBiometricsUseCase(onboardingRepository: onboardingRepository)(
      .init(enableBiometrics: enable))
  }

  @Test("enabling biometrics returns Success")
  func enables() async {
    let result = await enableBiometrics(true)

    #expect(result == .success)
    #expect(onboardingRepository.calls == [.setBiometricsEnabled(true)])
  }

  @Test("disabling biometrics returns Success")
  func disables() async {
    let result = await enableBiometrics(false)

    #expect(result == .success)
    #expect(onboardingRepository.calls == [.setBiometricsEnabled(false)])
  }

  @Test(
    "repository exception returns Error with its message",
    arguments: ["Database error", "Invalid state"])
  func errorWithMessage(message: String) async {
    onboardingRepository.stub { $0.setBiometricsEnabled = { _ in throw TestFailure(message) } }

    let result = await enableBiometrics(true)

    #expect(result == .error(message: message))
  }

  @Test("repository exception without message returns default error", arguments: [true, false])
  func errorWithoutMessage(enabled: Bool) async {
    onboardingRepository.stub { $0.setBiometricsEnabled = { _ in throw MessagelessFailure() } }

    let result = await enableBiometrics(enabled)

    #expect(result == .error(message: "Failed to update biometrics preference"))
  }

  @Test("multiple enable calls work correctly")
  func multipleCalls() async {
    let results = [
      await enableBiometrics(true), await enableBiometrics(false), await enableBiometrics(true),
    ]

    #expect(results == [.success, .success, .success])
    #expect(onboardingRepository.calls.filter { $0 == .setBiometricsEnabled(true) }.count == 2)
    #expect(onboardingRepository.calls.filter { $0 == .setBiometricsEnabled(false) }.count == 1)
  }

  @Test("enabling biometrics when already enabled still returns Success")
  func enableTwice() async {
    let results = [await enableBiometrics(true), await enableBiometrics(true)]

    #expect(results == [.success, .success])
    #expect(
      onboardingRepository.calls == [.setBiometricsEnabled(true), .setBiometricsEnabled(true)])
  }

  @Test("disabling biometrics when already disabled still returns Success")
  func disableTwice() async {
    let results = [await enableBiometrics(false), await enableBiometrics(false)]

    #expect(results == [.success, .success])
    #expect(
      onboardingRepository.calls == [.setBiometricsEnabled(false), .setBiometricsEnabled(false)])
  }

  @Test("rapid enable-disable sequence works correctly")
  func rapidSequence() async {
    var results: [EnableBiometricsUseCase.Result] = []
    for enable in [true, false, true, false, true] {
      results.append(await enableBiometrics(enable))
    }

    #expect(results.allSatisfy { $0 == .success })
    #expect(
      onboardingRepository.calls
        == [true, false, true, false, true].map {
          .setBiometricsEnabled($0)
        })
  }

  // MARK: Not on Android

  @Test("should report a cancellation as an error, as Android's catch-all does")
  func cancellationIsAnError() async {
    onboardingRepository.stub { $0.setBiometricsEnabled = { _ in throw CancellationError() } }

    let result = await enableBiometrics(true)

    #expect(result == .error(message: "Failed to update biometrics preference"))
  }
}
