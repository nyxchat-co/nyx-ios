import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ValidatePinUseCase`: how each answer of `SecurityRepository.verifyPin` maps to what the login
/// screen shows, and a thrown check to a validation error. Ported from nyx-android's
/// `ValidatePinUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ValidatePinUseCaseTests {
  private let securityRepository = FakeSecurityRepository()

  private func validate(_ pin: String) async -> ValidatePinUseCase.Result {
    await ValidatePinUseCase(securityRepository: securityRepository)(.init(enteredPin: pin))
  }

  /// Makes `verifyPin` answer `result` for every PIN.
  private func stubVerify(_ result: AuthenticationResult) {
    securityRepository.stubVerifyPin { _ in result }
  }

  @Test("successful PIN validation returns Success")
  func success() async {
    stubVerify(.success)

    let result = await validate("123456")

    #expect(result == .success)
    #expect(securityRepository.calls == [.verifyPin("123456")])
  }

  @Test(
    "invalid PIN returns InvalidPin result, whatever the PIN holds",
    arguments: ["999999", "", "1234567890123456789012345678901234567890", "!@#$%^"])
  func invalidPin(pin: String) async {
    stubVerify(.failure(reason: .invalidCredentials))

    let result = await validate(pin)

    #expect(result == .invalidPin)
    #expect(securityRepository.calls == [.verifyPin(pin)])
  }

  @Test("locked out app returns LockedOut with remaining seconds")
  func lockedOut() async {
    stubVerify(.lockedOut(remainingSeconds: 300))

    let result = await validate("123456")

    #expect(result == .lockedOut(remainingSeconds: 300))
    #expect(securityRepository.calls == [.verifyPin("123456")])
  }

  @Test(
    "a biometric, cancel or system failure returns authentication failed error",
    arguments: [
      FailureReason.biometricError, .biometricNotRecognized, .userCancelled,
      .systemError,
    ])
  func authenticationFailed(reason: FailureReason) async {
    stubVerify(.failure(reason: reason))

    #expect(await validate("123456") == .error(.authenticationFailed))
  }

  @Test("repository exception returns validation error")
  func repositoryThrows() async {
    securityRepository.stubVerifyPin { _ in throw TestFailure("Repository error") }

    #expect(await validate("123456") == .error(.validationError))
  }

  @Test("null pointer exception returns validation error")
  func messagelessThrow() async {
    securityRepository.stubVerifyPin { _ in throw MessagelessFailure() }

    #expect(await validate("123456") == .error(.validationError))
  }

  @Test("different lockout durations are preserved")
  func lockoutDurations() async {
    for expectedSeconds: Int64 in [60, 300, 1_800, 3_600, 86_400] {
      stubVerify(.lockedOut(remainingSeconds: expectedSeconds))

      let result = await validate("123456")

      #expect(
        result == .lockedOut(remainingSeconds: expectedSeconds),
        "Remaining seconds should match for \(expectedSeconds)")
    }
  }

  @Test("multiple sequential calls work correctly")
  func sequentialCalls() async {
    let replies = Replies<AuthenticationResult>(.failure(reason: .invalidCredentials), .success)
    securityRepository.stubVerifyPin { _ in replies.next() }

    let first = await validate("123456")
    let second = await validate("123456")

    #expect(first == .invalidPin)
    #expect(second == .success)
    #expect(securityRepository.calls == [.verifyPin("123456"), .verifyPin("123456")])
  }

  // MARK: Not on Android

  @Test("should report a cancellation as a validation error, as Android's catch-all does")
  func cancellationIsAValidationError() async {
    securityRepository.stubVerifyPin { _ in throw CancellationError() }

    #expect(await validate("123456") == .error(.validationError))
  }
}
