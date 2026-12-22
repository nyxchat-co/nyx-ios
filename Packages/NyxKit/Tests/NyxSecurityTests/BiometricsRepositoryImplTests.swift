import LocalAuthentication
import Testing

@testable import NyxSecurity

/// `BiometricsRepositoryImpl`: LocalAuthentication's answers mapped onto the `BiometricManager`
/// codes nyx-android's `BiometricsRepositoryImpl` reads, and every answer of the repository for
/// each of them. nyx-android has no `BiometricsRepositoryImpl` test.
///
/// The `LAContext` is a `FakeBiometricPolicy`, so each device state can be described on the
/// simulator.
struct BiometricsRepositoryImplTests {
  @Test(
    "maps LocalAuthentication's answer onto Android's code",
    arguments: [
      (nil, LABiometryType.faceID, BiometricStatus.success),
      (nil, .touchID, .success),
      (.biometryLockout, .faceID, .success),
      (.biometryNotEnrolled, .faceID, .noneEnrolled),
      (.passcodeNotSet, .touchID, .noneEnrolled),
      (.passcodeNotSet, .none, .noHardware),
      (.biometryNotAvailable, .none, .noHardware),
      (.biometryNotAvailable, .faceID, .hardwareUnavailable),
      (.invalidContext, .faceID, .unknown),
      (.notInteractive, .faceID, .unknown),
    ] as [(LAError.Code?, LABiometryType, BiometricStatus)])
  func mapping(error: LAError.Code?, biometryType: LABiometryType, expected: BiometricStatus) {
    let repository = repository(FakeBiometricPolicy(error: error, biometryType: biometryType))

    #expect(repository.status() == expected)
  }

  @Test("offers biometrics only with a sensor and an enrolled biometric")
  func available() async throws {
    let enrolled = repository(FakeBiometricPolicy())
    let notEnrolled = repository(FakeBiometricPolicy(error: .biometryNotEnrolled))
    let noSensor = repository(
      FakeBiometricPolicy(error: .biometryNotAvailable, biometryType: .none))

    #expect(try await enrolled.isBiometricAvailable())
    #expect(try await enrolled.isBiometricEnrolled())
    #expect(try await !enrolled.canEnrollBiometric())

    #expect(try await !notEnrolled.isBiometricAvailable())
    #expect(try await !notEnrolled.isBiometricEnrolled())
    #expect(try await notEnrolled.canEnrollBiometric())

    #expect(try await !noSensor.isBiometricAvailable())
    #expect(try await !noSensor.canEnrollBiometric())
  }

  @Test("reads the device's state anew for every answer")
  func readsEachTime() async throws {
    let policy = FakeBiometricPolicy()
    let repository = repository(policy)

    _ = try await repository.isBiometricAvailable()
    _ = try await repository.canEnrollBiometric()
    _ = try await repository.getBiometricStatusMessage()

    #expect(policy.calls == 3)
  }

  @Test("writes Android's status line for each code")
  func statusMessages() async throws {
    let cases: [(LAError.Code?, LABiometryType, String)] = [
      (nil, .faceID, "Biometric authentication is available"),
      (.biometryNotAvailable, .none, "No biometric hardware available"),
      (.biometryNotAvailable, .faceID, "Biometric hardware is unavailable"),
      (.biometryNotEnrolled, .faceID, "No biometric credentials enrolled"),
      (.invalidContext, .faceID, "Biometric status unknown"),
    ]
    for (error, biometryType, message) in cases {
      let repository = repository(FakeBiometricPolicy(error: error, biometryType: biometryType))
      #expect(try await repository.getBiometricStatusMessage() == message)
    }
  }

  @Test("opens the Settings app for enrollment and answers whether it opened")
  func enrollment() async throws {
    let opened = BiometricsRepositoryImpl(policy: FakeBiometricPolicy(), openSettings: { true })
    let refused = BiometricsRepositoryImpl(policy: FakeBiometricPolicy(), openSettings: { false })

    #expect(try await opened.launchBiometricEnrollment())
    #expect(try await !refused.launchBiometricEnrollment())
  }

  // MARK: Helpers

  private func repository(_ policy: FakeBiometricPolicy) -> BiometricsRepositoryImpl {
    BiometricsRepositoryImpl(policy: policy, openSettings: { false })
  }
}
