import Foundation
import NyxDomain
import NyxFoundation
import Security
import Testing

@testable import NyxSecurity

/// `DeviceIntegrityRepositoryImpl`: `SecurityManager`'s state maps onto `DeviceIntegrity` field for
/// field, and the check, the policy and the acknowledgement go to `SecurityManager` and
/// `SecurityPreferences`. Ported from nyx-android's `DeviceIntegrityRepositoryImplTest`, over a real
/// `SecurityManager` with fake probes where Android mocks it.
///
/// The check reads the file system and the loaded images, so it has to run off the caller's actor;
/// the probe records whether any of its calls ran on the main thread.
@Suite(.timeLimit(.minutes(1)))
struct DeviceIntegrityRepositoryImplTests {
  private let keychain = InMemoryKeychainStore()
  private let clock = ManualClock(wallMillis: 1_700_000_000_000)

  // MARK: Ported from DeviceIntegrityRepositoryImplTest

  @Test("maps every field of the security state")
  func mapsEveryField() {
    let state = SecurityManager.SecurityState(
      isSecure: false,
      isRooted: true,
      isCompromised: true,
      threatLevel: .critical,
      lastCheckTime: 1_234,
      rootDetails: ["Jailbreak Files", "Jailbreak Bootstrap"],
      integrityDetails: ["App Signature"],
      findings: [.rooted]
    )

    let integrity = DeviceIntegrityRepositoryImpl.integrity(of: state)

    #expect(
      integrity
        == DeviceIntegrity(
          isSecure: false,
          isRooted: true,
          isCompromised: true,
          threatLevel: .critical,
          rootDetails: ["Jailbreak Files", "Jailbreak Bootstrap"],
          integrityDetails: ["App Signature"],
          findings: [.rooted]
        ))
  }

  @Test("maps every threat level onto the level of the same name and rank")
  func mapsThreatLevels() {
    // One type on iOS: SecurityManager's state carries the domain's level
    let mapped = DeviceIntegrity.ThreatLevel.allCases.map {
      DeviceIntegrityRepositoryImpl.integrity(of: .init(threatLevel: $0)).threatLevel
    }

    #expect(mapped.map(\.rawValue) == ["NONE", "LOW", "MEDIUM", "HIGH", "CRITICAL"])
    #expect(mapped == mapped.sorted())
  }

  @Test("passes on every check, including one whose findings match the previous check")
  func passesRepeats() async throws {
    // Given - two checks a few minutes apart differ only in their check time, which
    // DeviceIntegrity drops
    let (manager, repository, _) = make(jailbreak: FakeJailbreakProbe(files: ["/var/jb"]))
    var integrities = repository.observeDeviceIntegrity().makeAsyncIterator()
    _ = await integrities.next()

    // When
    try await manager.performSecurityChecks()
    let first = await integrities.next()
    clock.advance(by: SecurityManager.checkInterval)
    try await manager.performSecurityChecks()
    let second = await integrities.next()

    // Then
    #expect(first != nil)
    #expect(first == second)
    #expect(first?.isRooted == true)
  }

  @Test("runs the security checks without forcing them past the check interval")
  func notForced() async throws {
    // Given
    let (manager, repository, probe) = make()
    try await manager.performSecurityChecks()
    let calls = probe.calls

    // When
    try await repository.checkDeviceIntegrity()

    // Then - skipped, as the check interval has not passed, and no acknowledgement written
    #expect(probe.calls == calls)
    #expect(SecurityPreferences(keychain: keychain).acknowledgedFindings().isEmpty)
  }

  @Test("runs the security checks off the caller's actor, never on the main one")
  @MainActor
  func runsOffMainActor() async throws {
    // Given
    let (_, repository, probe) = make()

    // When
    try await repository.checkDeviceIntegrity()

    // Then
    #expect(probe.calls > 0)
    #expect(!probe.askedOnMainThread, "The security checks ran on the caller's actor")
  }

  @Test("answers usage from the security manager's policy")
  func usageFromPolicy() async throws {
    // Given - a medium threat, which the policy lets through once acknowledged
    let (manager, repository, _) = make(
      jailbreak: FakeJailbreakProbe(files: ["/var/jb"], schemes: ["cydia"]))
    try await manager.performSecurityChecks()
    #expect(manager.securityState.threatLevel == .medium)

    // When / Then
    #expect(!repository.isAppUsageAllowed())
    try repository.acknowledgeRisk(.rooted)
    #expect(repository.isAppUsageAllowed())
  }

  @Test("stores and reads the acknowledgements in the security preferences")
  func storesAcknowledgement() throws {
    // Given
    let (manager, repository, probe) = make()

    // When
    try repository.acknowledgeRisk(.testBuild)

    // Then - and runs no check
    #expect(repository.acknowledgedFindings() == [.testBuild])
    #expect(SecurityPreferences(keychain: keychain).acknowledgedFindings() == [.testBuild])
    #expect(probe.calls == 0)
    #expect(manager.securityState == SecurityManager.SecurityState())
  }

  // MARK: iOS

  @Test("hands a failed acknowledgement to the caller, which keeps the warning up")
  func acknowledgementFailure() {
    keychain.fail(with: errSecInteractionNotAllowed)
    let (_, repository, _) = make()

    #expect(throws: KeychainError.self) { try repository.acknowledgeRisk(.rooted) }
  }

  // MARK: Helpers

  private func make(
    jailbreak: FakeJailbreakProbe = FakeJailbreakProbe()
  ) -> (SecurityManager, DeviceIntegrityRepositoryImpl, FakeJailbreakProbe) {
    let preferences = SecurityPreferences(keychain: keychain)
    let manager = SecurityManager(
      jailbreakDetector: JailbreakDetector(probe: jailbreak),
      appIntegrityChecker: AppIntegrityChecker(
        probe: FakeAppIntegrityProbe(),
        isDebugBuild: false),
      securityPreferences: preferences,
      clock: clock,
      isDebugBuild: false
    )
    return (
      manager,
      DeviceIntegrityRepositoryImpl(securityManager: manager, securityPreferences: preferences),
      jailbreak
    )
  }
}
