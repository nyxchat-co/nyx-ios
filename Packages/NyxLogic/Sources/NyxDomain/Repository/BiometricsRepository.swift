/// The device's biometric authentication, behind the platform's API.
public protocol BiometricsRepository: Sendable {
  /// Whether biometric authentication is available on the device.
  func isBiometricAvailable() async throws -> Bool

  /// Whether the user has enrolled biometrics on the device.
  func isBiometricEnrolled() async throws -> Bool

  /// Whether the biometric hardware is there but nothing is enrolled.
  func canEnrollBiometric() async throws -> Bool

  /// Starts the system's biometric enrollment and returns whether it started.
  func launchBiometricEnrollment() async throws -> Bool

  /// A description of the biometric status, for the user.
  func getBiometricStatusMessage() async throws -> String
}
