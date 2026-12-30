import NyxDomain
import NyxFoundation

/// `DeviceIntegrityRepository` over `SecurityManager`, which runs the checks and applies the
/// security policy, and `SecurityPreferences`, which holds the findings the user accepted.
public final class DeviceIntegrityRepositoryImpl: DeviceIntegrityRepository {
  private let securityManager: SecurityManager
  private let securityPreferences: SecurityPreferences

  public init(securityManager: SecurityManager, securityPreferences: SecurityPreferences) {
    self.securityManager = securityManager
    self.securityPreferences = securityPreferences
  }

  /// Each outcome mapped as it comes, without dropping repeats: `DeviceIntegrity` carries no check
  /// time, so two checks with the same findings compare equal, and each of them still has to reach
  /// the warning decision.
  public func observeDeviceIntegrity() -> AsyncStream<DeviceIntegrity> {
    let states = securityManager.observeSecurityState()
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task {
        for await state in states {
          continuation.yield(Self.integrity(of: state))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// Runs the checks off the caller's actor, as this nonisolated function does, since they read
  /// the file system and the loaded images; the findings reach observers through
  /// `observeDeviceIntegrity()`, so the returned copy is dropped.
  public func checkDeviceIntegrity() async throws {
    try await securityManager.performSecurityChecks()
  }

  public func isAppUsageAllowed() -> Bool {
    securityManager.shouldAllowAppUsage()
  }

  public func acknowledgedFindings() -> Set<DeviceIntegrity.Finding> {
    securityPreferences.acknowledgedFindings()
  }

  public func acknowledgeRisk(_ finding: DeviceIntegrity.Finding) throws {
    try securityPreferences.acknowledge(finding)
  }

  /// `state` field for field, without its check time.
  static func integrity(of state: SecurityManager.SecurityState) -> DeviceIntegrity {
    DeviceIntegrity(
      isSecure: state.isSecure,
      isRooted: state.isRooted,
      isCompromised: state.isCompromised,
      threatLevel: state.threatLevel,
      rootDetails: state.rootDetails,
      integrityDetails: state.integrityDetails,
      findings: state.findings
    )
  }
}
