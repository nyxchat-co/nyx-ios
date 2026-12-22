import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Security
import Testing

@testable import NyxSecurity

/// `SecurityManager`: Android's threat ladder over jailbreak detection and the integrity checks,
/// the five-minute throttle on the monotonic clock, the outcome published, and the
/// security policy for each threat level and build. nyx-android has no `SecurityManager` test.
///
/// The detector and the checker are real, over fake probes; `SecurityPreferences` is real, over
/// an in-memory Keychain.
@Suite(.timeLimit(.minutes(1)))
struct SecurityManagerTests {
  private let keychain = InMemoryKeychainStore()
  private let clock = ManualClock(wallMillis: 1_700_000_000_000)
  private let sink = RecordingLogSink()

  // MARK: Threat level

  @Test(
    "rates a jailbreak by its confidence and the integrity failures by their risk",
    arguments: [
      (0, AppIntegrityChecker.RiskLevel.none, DeviceIntegrity.ThreatLevel.none),
      (1, .none, .low),
      (2, .none, .medium),
      (3, .none, .medium),  // 0.8 is not over 0.8
      (4, .none, .high),
      (0, .low, .low),
      (0, .medium, .medium),
      (1, .low, .low),  // the higher of the two
      (1, .medium, .medium),
      (2, .low, .medium),
      (2, .medium, .medium),
      (4, .low, .high),
      (4, .medium, .high),  // an integrity finding never lifts a jailbreak to critical
    ])
  func threatLadder(
    methods: Int, risk: AppIntegrityChecker.RiskLevel, expected: DeviceIntegrity.ThreatLevel
  ) {
    let root = JailbreakDetector.DetectionResult(
      isJailbroken: methods > 0,
      detectionMethods: (0..<methods).map { .init(name: "\($0)", detected: true, details: "") },
      confidence: JailbreakDetector.confidence(detectedCount: methods))
    let integrity = AppIntegrityChecker.IntegrityCheckResult(
      isCompromised: risk != .none, checks: [], riskLevel: risk)

    #expect(SecurityManager.threatLevel(root, integrity) == expected)
  }

  // MARK: Checks

  @Test("starts secure, then publishes each check's outcome")
  func publishes() async throws {
    // Given
    let manager = manager(
      jailbreak: FakeJailbreakProbe(files: ["/Applications/Cydia.app"]),
      integrity: FakeAppIntegrityProbe(isSimulator: true))
    #expect(manager.securityState == SecurityManager.SecurityState())

    // When
    let result = try await manager.performSecurityChecks()

    // Then
    #expect(!result.passed)
    #expect(!result.skipped)
    #expect(result.rootDetection?.isJailbroken == true)
    #expect(result.integrityCheck?.riskLevel == .low)
    #expect(
      manager.securityState
        == SecurityManager.SecurityState(
          isSecure: false, isRooted: true, isCompromised: true, threatLevel: .low,
          lastCheckTime: clock.currentTimeMillis, rootDetails: ["Jailbreak Files"],
          integrityDetails: ["Simulator Detection"]))
    #expect(
      sink.entries.contains {
        $0.message == "Jailbreak detected: Jailbreak Files" && $0.level == .warning
      })
    #expect(sink.entries.contains { $0.message == "Integrity compromised: Simulator Detection" })
  }

  @Test("skips a check within five minutes of the last one unless forced")
  func throttle() async throws {
    // Given
    let probe = FakeJailbreakProbe()
    let manager = manager(jailbreak: probe)
    try await manager.initialize()
    let calls = probe.calls
    #expect(calls > 0)

    // When / Then - within the interval
    clock.advance(by: .seconds(5 * 60 - 1))
    let skipped = try await manager.performSecurityChecks()
    #expect(skipped == .init(passed: true, rootDetection: nil, integrityCheck: nil, skipped: true))
    #expect(probe.calls == calls)

    // When / Then - forced
    let forced = try await manager.performSecurityChecks(force: true)
    #expect(!forced.skipped)
    #expect(probe.calls == calls * 2)

    // When / Then - the interval measured from the forced check
    clock.advance(by: .seconds(5 * 60 - 1))
    #expect(try await manager.performSecurityChecks().skipped)
    clock.advance(by: .seconds(1))
    #expect(try await !manager.performSecurityChecks().skipped)
    #expect(probe.calls == calls * 3)
  }

  @Test(
    "measures the interval on the monotonic clock, so winding the wall clock back changes nothing")
  func monotonicThrottle() async throws {
    // Given
    let probe = FakeJailbreakProbe()
    let manager = manager(jailbreak: probe)
    try await manager.performSecurityChecks()
    let calls = probe.calls

    // When - the wall clock wound a day back, and forward a day, with no time passing
    clock.setWall(Date(timeIntervalSince1970: 1_700_000_000 - 86_400))
    #expect(try await manager.performSecurityChecks().skipped)
    clock.setWall(Date(timeIntervalSince1970: 1_700_000_000 + 86_400))
    #expect(try await manager.performSecurityChecks().skipped)

    // Then
    #expect(probe.calls == calls)
  }

  @Test("runs one check at a time")
  func oneAtATime() async throws {
    let probe = FakeJailbreakProbe()
    let manager = manager(jailbreak: probe)

    async let first = manager.performSecurityChecks()
    async let second = manager.performSecurityChecks()
    let results = try await [first, second]

    // One ran, and the other came after it, within the interval
    #expect(results.map(\.skipped).sorted { !$0 && $1 } == [false, true])
  }

  @Test("starts each stream with the latest outcome, then yields each new one")
  func observe() async throws {
    // Given
    let manager = manager(integrity: FakeAppIntegrityProbe(isSimulator: true))
    var states = manager.observeSecurityState().makeAsyncIterator()
    let initial = await states.next()
    #expect(initial == SecurityManager.SecurityState())

    // When
    try await manager.performSecurityChecks()

    // Then
    let checked = await states.next()
    #expect(checked?.threatLevel == .low)
    #expect(checked?.lastCheckTime == clock.currentTimeMillis)

    // And a stream started now starts with it
    var later = manager.observeSecurityState().makeAsyncIterator()
    let latest = await later.next()
    #expect(latest == checked)

    // And a check with the same findings is new by its check time
    clock.advance(by: .seconds(1))
    try await manager.performSecurityChecks(force: true)
    let repeated = await states.next()
    #expect(repeated?.lastCheckTime == clock.currentTimeMillis)
    #expect(repeated?.integrityDetails == checked?.integrityDetails)
  }

  // MARK: Policy

  @Test(
    "lets a release build be used at no and low threat, at medium once acknowledged, never above",
    arguments: [
      (FakeJailbreakProbe(), FakeAppIntegrityProbe(), DeviceIntegrity.ThreatLevel.none, true, true),
      (FakeJailbreakProbe(files: ["/var/jb"]), FakeAppIntegrityProbe(), .low, true, true),
      (
        FakeJailbreakProbe(files: ["/var/jb"], schemes: ["cydia"]), FakeAppIntegrityProbe(),
        .medium, false, true
      ),
      (
        FakeJailbreakProbe(),
        FakeAppIntegrityProbe(receiptName: nil, isSimulator: true, debuggerAttached: true),
        .medium, false, true
      ),
      // A hook is a warning the user can accept, not a reason to exit
      (
        FakeJailbreakProbe(), FakeAppIntegrityProbe(images: ["/usr/lib/frida.dylib"]), .medium,
        false, true
      ),
      (
        FakeJailbreakProbe(files: ["/var/jb"]),
        FakeAppIntegrityProbe(images: ["/usr/lib/frida.dylib"]), .medium, false, true
      ),
    ])
  func releasePolicy(
    jailbreak: FakeJailbreakProbe, integrity: FakeAppIntegrityProbe,
    threat: DeviceIntegrity.ThreatLevel, allowed: Bool, allowedOnceAcknowledged: Bool
  ) async throws {
    // Given
    let manager = manager(jailbreak: jailbreak, integrity: integrity)
    try await manager.performSecurityChecks()
    #expect(manager.securityState.threatLevel == threat)

    // When / Then
    #expect(manager.shouldAllowAppUsage() == allowed)
    try SecurityPreferences(keychain: keychain).setUserAcknowledgedRisk(true)
    #expect(manager.shouldAllowAppUsage() == allowedOnceAcknowledged)
  }

  @Test("lets a debug build be used at any threat, with a warning")
  func debugPolicy() async throws {
    // Given
    let manager = manager(
      integrity: FakeAppIntegrityProbe(images: ["/usr/lib/frida.dylib"]), isDebugBuild: true)
    try await manager.performSecurityChecks()
    #expect(manager.securityState.threatLevel == .medium)

    // When / Then
    #expect(manager.shouldAllowAppUsage())
    #expect(
      sink.entries.contains {
        $0.message == "Security issues detected in debug build - normally would block"
      })
  }

  @Test("counts an acknowledgement that cannot be read as none")
  func unreadableAcknowledgement() async throws {
    // Given - a medium threat, and a Keychain that refuses every read
    keychain.fail(with: errSecInteractionNotAllowed)
    let manager = manager(jailbreak: FakeJailbreakProbe(files: ["/var/jb"], schemes: ["cydia"]))
    _ = try? await manager.performSecurityChecks()
    #expect(manager.securityState.threatLevel == .medium)

    // When / Then
    #expect(!manager.shouldAllowAppUsage())
  }

  // MARK: Helpers

  private func manager(
    jailbreak: FakeJailbreakProbe = FakeJailbreakProbe(),
    integrity: FakeAppIntegrityProbe = FakeAppIntegrityProbe(),
    isDebugBuild: Bool = false
  ) -> SecurityManager {
    let log = NyxLog(.lock, sink: sink, debugLevelsEnabled: true)
    return SecurityManager(
      jailbreakDetector: JailbreakDetector(probe: jailbreak, log: log),
      appIntegrityChecker: AppIntegrityChecker(
        probe: integrity,
        isDebugBuild: isDebugBuild),
      securityPreferences: SecurityPreferences(keychain: keychain),
      clock: clock,
      isDebugBuild: isDebugBuild,
      log: log
    )
  }
}
