import Foundation
import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The security use cases over the fakes of `NyxLogicTestSupport`. Ported from nyx-android's
/// `AcknowledgeDeviceIntegrityRiskUseCaseTest`, `ChangePinUseCaseTest`,
/// `CheckDeviceIntegrityUseCaseTest` and `ObserveDeviceIntegrityUseCaseTest`; the other use cases
/// have no Android test.
@Suite(.timeLimit(.minutes(1)))
struct SecurityUseCaseTests {
  private let securityRepository = FakeSecurityRepository()
  private let deviceIntegrityRepository = FakeDeviceIntegrityRepository()

  // MARK: AcknowledgeDeviceIntegrityRiskUseCase

  @Test("records the acknowledgement of the finding it is given")
  func acknowledges() throws {
    try AcknowledgeDeviceIntegrityRiskUseCase(
      deviceIntegrityRepository: deviceIntegrityRepository)(.debugger)

    #expect(deviceIntegrityRepository.calls == [.acknowledgeRisk(.debugger)])
  }

  @Test("hands a failed acknowledgement to the caller")
  func acknowledgementFails() {
    deviceIntegrityRepository.setFailure(StubError())

    #expect(throws: StubError.self) {
      try AcknowledgeDeviceIntegrityRiskUseCase(
        deviceIntegrityRepository: deviceIntegrityRepository)(.debugger)
    }
  }

  // MARK: ChangePinUseCase

  @Test("should return Success when the current PIN verifies and the new one is stored")
  func changePinSuccess() async throws {
    // Given
    securityRepository.setUpdatePinResult(.success(.changed))

    // When
    let result = try await changePin(current: current, new: new)

    // Then
    #expect(result == .success(duressPinCleared: false))
    #expect(securityRepository.calls == [.updatePin(currentPin: current, newPin: new)])
  }

  @Test("should return IncorrectCurrentPin when the repository rejects the current PIN")
  func changePinIncorrectCurrent() async throws {
    // Given
    securityRepository.setUpdatePinResult(.success(.incorrectCurrent))

    // When
    let result = try await changePin(current: "999999", new: new)

    // Then
    #expect(result == .incorrectCurrentPin)
  }

  @Test("should say a duress PIN was turned off when the change took it with it")
  func changePinClearsDuress() async throws {
    securityRepository.setUpdatePinResult(.success(.changedDuressPinCleared))

    let result = try await changePin(current: current, new: new)

    #expect(result == .success(duressPinCleared: true))
  }

  @Test("should reject a new PIN the policy does not accept without touching storage")
  func changePinInvalid() async throws {
    for pin in ["1234", "12a", "1234567", "12\u{7}456"] {
      let result = try await changePin(current: current, new: pin)

      #expect(result == .invalidNewPin, "\(pin.count) characters")
    }
    #expect(securityRepository.calls.isEmpty)
  }

  @Test("should reject a new PIN identical to the current one")
  func changePinSame() async throws {
    // When
    let result = try await changePin(current: current, new: current)

    // Then rewriting the same secret is a no-op the user would read as a successful change
    #expect(result == .sameAsCurrentPin)
    #expect(securityRepository.calls.isEmpty)
  }

  @Test("should return a generic Error that leaks nothing when the repository throws")
  func changePinGenericError() async throws {
    // Given a failure whose message could carry the entered digits or key material
    securityRepository.setUpdatePinResult(
      .failure(AppError.cryptoError(message: "keystore failure for pin \(current)")))

    // When
    let result = try await changePin(current: current, new: new)

    // Then the PIN never reaches the message that ends up on screen or in a log
    #expect(result == .error(message: "Failed to change the PIN"))
  }

  @Test("hands cancellation to the caller instead of an Error result")
  func changePinCancelled() async {
    securityRepository.setUpdatePinResult(.failure(CancellationError()))

    await #expect(throws: CancellationError.self) {
      try await changePin(current: current, new: new)
    }
  }

  // MARK: CheckDeviceIntegrityUseCase

  @Test("runs the device integrity check")
  func checksIntegrity() async throws {
    try await CheckDeviceIntegrityUseCase(deviceIntegrityRepository: deviceIntegrityRepository)()

    #expect(deviceIntegrityRepository.calls == [.checkDeviceIntegrity])
  }

  // MARK: ObserveDeviceIntegrityUseCase

  @Test("raises the warning when the device is insecure and the policy withholds use")
  func observeWarns() async {
    deviceIntegrityRepository.setUsageAllowed(false)

    let statuses = await observe([rooted])

    #expect(
      statuses == [
        DeviceIntegrityStatus(
          integrity: rooted, requiresWarning: true, pendingFindings: [.rooted])
      ])
  }

  @Test("stays quiet when the policy allows use despite the findings")
  func observeAllowed() async {
    deviceIntegrityRepository.setUsageAllowed(true)

    let statuses = await observe([rooted])

    #expect(
      statuses == [
        DeviceIntegrityStatus(
          integrity: rooted, requiresWarning: false, pendingFindings: [.rooted])
      ])
  }

  @Test("stays quiet on a secure device without consulting the policy")
  func observeSecure() async {
    deviceIntegrityRepository.setUsageAllowed(false)

    let statuses = await observe([DeviceIntegrity()])

    #expect(
      statuses == [
        DeviceIntegrityStatus(
          integrity: DeviceIntegrity(), requiresWarning: false, pendingFindings: [])
      ])
    #expect(!deviceIntegrityRepository.calls.contains(.isAppUsageAllowed))
  }

  @Test("reads the policy again for every check, including a repeat of the same findings")
  func observeRereadsPolicy() async {
    // Given - the user acknowledged the risk between the two checks
    deviceIntegrityRepository.setUsageAllowed(false, true)

    let statuses = await observe([rooted, rooted])

    #expect(statuses.map(\.requiresWarning) == [true, false])
    #expect(deviceIntegrityRepository.calls.filter { $0 == .isAppUsageAllowed }.count == 2)
  }

  // MARK: GetAppLockTimeoutUseCase

  @Test("reads the stored rung, and one minute for a value that is none")
  func getAppLockTimeout() throws {
    let useCase = GetAppLockTimeoutUseCase(securityRepository: securityRepository)

    securityRepository.stubAppLockTimeoutMs(.success(300_000))
    #expect(try useCase() == .fiveMinutes)
    securityRepository.stubAppLockTimeoutMs(.success(Int64.max))
    #expect(try useCase() == .oneMinute)
    securityRepository.stubAppLockTimeoutMs(.failure(StubError()))
    #expect(throws: StubError.self) { try useCase() }
  }

  // MARK: GetBiometricAvailabilityUseCase

  @Test(
    "tells an enrolled device from an enrollable one and from one without a sensor",
    arguments: [
      (true, false, GetBiometricAvailabilityUseCase.Result.available),
      (true, true, .available),
      (false, true, .notEnrolled),
      (false, false, .unsupported),
    ])
  func biometricAvailability(
    available: Bool, canEnroll: Bool, expected: GetBiometricAvailabilityUseCase.Result
  ) async throws {
    let repository = FakeBiometricsRepository(available: available, canEnroll: canEnroll)

    #expect(
      try await GetBiometricAvailabilityUseCase(biometricsRepository: repository)() == expected)
  }

  @Test("reads a status that cannot be read as unsupported, and hands cancellation on")
  func biometricAvailabilityFailure() async throws {
    let repository = FakeBiometricsRepository(available: true)
    let useCase = GetBiometricAvailabilityUseCase(biometricsRepository: repository)

    repository.setFailure(StubError())
    #expect(try await useCase() == .unsupported)
    repository.setFailure(CancellationError())
    await #expect(throws: CancellationError.self) { try await useCase() }
  }

  // MARK: SetAppLockTimeoutUseCase

  @Test("stores the rung's milliseconds")
  func setAppLockTimeout() async throws {
    let useCase = SetAppLockTimeoutUseCase(securityRepository: securityRepository)

    #expect(try await useCase(.init(timeout: .fifteenMinutes)) == .success)
    #expect(securityRepository.calls == [.setAppLockTimeoutMs(900_000)])
  }

  @Test("answers a failed write with the error's message, or a generic one")
  func setAppLockTimeoutFailure() async throws {
    let useCase = SetAppLockTimeoutUseCase(securityRepository: securityRepository)

    securityRepository.setWriteFailure(AppError.databaseError(message: "Keychain refused"))
    #expect(try await useCase(.init(timeout: .oneMinute)) == .error(message: "Keychain refused"))
    securityRepository.setWriteFailure(StubError())
    #expect(
      try await useCase(.init(timeout: .oneMinute))
        == .error(message: "Failed to save the app lock timeout"))
    securityRepository.setWriteFailure(CancellationError())
    await #expect(throws: CancellationError.self) { try await useCase(.init(timeout: .oneMinute)) }
  }

  // MARK: SetBiometricsEnabledUseCase

  @Test("writes the biometric unlock preference as asked")
  func setBiometricsEnabled() async throws {
    let useCase = SetBiometricsEnabledUseCase(securityRepository: securityRepository)

    #expect(try await useCase(.init(enabled: true)) == .success)
    #expect(try await useCase(.init(enabled: false)) == .success)

    #expect(
      securityRepository.calls == [.setBiometricsEnabled(true), .setBiometricsEnabled(false)])
  }

  @Test("answers a failed write with the error's message, or a generic one")
  func setBiometricsEnabledFailure() async throws {
    let useCase = SetBiometricsEnabledUseCase(securityRepository: securityRepository)

    securityRepository.setWriteFailure(StubError())
    #expect(
      try await useCase(.init(enabled: true))
        == .error(message: "Failed to update the biometric unlock preference"))
    #expect(securityRepository.calls == [.setBiometricsEnabled(true)])
  }

  // MARK: Helpers

  private let current = "111111"
  private let new = "222222"

  private let rooted = DeviceIntegrity(
    isSecure: false, isRooted: true, threatLevel: .medium, rootDetails: ["Jailbreak Files"],
    findings: [.rooted])

  private func changePin(current: String, new: String) async throws -> ChangePinUseCase.Result {
    try await ChangePinUseCase(securityRepository: securityRepository)(
      .init(currentPin: current, newPin: new))
  }

  /// The statuses of `integrities`, sent through the fake's stream, which then ends.
  private func observe(_ integrities: [DeviceIntegrity]) async -> [DeviceIntegrityStatus] {
    let statuses = ObserveDeviceIntegrityUseCase(
      deviceIntegrityRepository: deviceIntegrityRepository)()
    for integrity in integrities {
      deviceIntegrityRepository.emit(integrity)
    }
    deviceIntegrityRepository.finish()
    var collected: [DeviceIntegrityStatus] = []
    for await status in statuses {
      collected.append(status)
    }
    return collected
  }
}

/// An error that carries nothing.
private struct StubError: Error {}
