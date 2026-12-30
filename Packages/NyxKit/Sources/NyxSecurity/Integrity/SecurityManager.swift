import Foundation
import NyxDomain
import NyxFoundation
import os

/// Runs jailbreak detection and the app integrity checks, keeps their latest outcome and applies
/// the security policy to it.
///
/// A check within `checkInterval` of one that found nothing is skipped unless forced. The interval
/// is measured on the monotonic clock, where Android reads the wall clock, so winding the clock
/// back cannot hold the checks off. Each check's outcome is published to `observeSecurityState()`; the
/// user's acknowledgement of a risk is in `SecurityPreferences`. Checks run one at a time.
public final class SecurityManager: Sendable {
  /// The outcome of the latest check: a secure device before the first one.
  public struct SecurityState: Sendable, Hashable {
    /// True when jailbreak detection found nothing and every integrity check passed.
    public var isSecure: Bool
    /// True when jailbreak detection fired. Named after Android's root detection.
    public var isRooted: Bool
    /// True when at least one app integrity check failed.
    public var isCompromised: Bool
    /// How serious the findings are taken together.
    public var threatLevel: DeviceIntegrity.ThreatLevel
    /// When the check ran, in milliseconds since 1970; 0 before the first.
    public var lastCheckTime: Int64
    /// The names of the jailbreak detection methods that fired.
    public var rootDetails: [String]
    /// The names of the app integrity checks that failed.
    public var integrityDetails: [String]
    /// What the two found, as the warning tells it apart.
    public var findings: Set<DeviceIntegrity.Finding>

    public init(
      isSecure: Bool = true,
      isRooted: Bool = false,
      isCompromised: Bool = false,
      threatLevel: DeviceIntegrity.ThreatLevel = .none,
      lastCheckTime: Int64 = 0,
      rootDetails: [String] = [],
      integrityDetails: [String] = [],
      findings: Set<DeviceIntegrity.Finding> = []
    ) {
      self.isSecure = isSecure
      self.isRooted = isRooted
      self.isCompromised = isCompromised
      self.threatLevel = threatLevel
      self.lastCheckTime = lastCheckTime
      self.rootDetails = rootDetails
      self.integrityDetails = integrityDetails
      self.findings = findings
    }
  }

  /// What one call of `performSecurityChecks(force:)` did.
  public struct SecurityCheckResult: Sendable, Hashable {
    /// Whether the device is secure: the new outcome's, or the latest one's when skipped.
    public var passed: Bool
    /// The jailbreak detection's result; nil when skipped.
    public var rootDetection: JailbreakDetector.DetectionResult?
    /// The integrity checks' result; nil when skipped.
    public var integrityCheck: AppIntegrityChecker.IntegrityCheckResult?
    /// True when the call fell within the check interval and checked nothing.
    public var skipped: Bool

    public init(
      passed: Bool,
      rootDetection: JailbreakDetector.DetectionResult?,
      integrityCheck: AppIntegrityChecker.IntegrityCheckResult?,
      skipped: Bool
    ) {
      self.passed = passed
      self.rootDetection = rootDetection
      self.integrityCheck = integrityCheck
      self.skipped = skipped
    }
  }

  /// The least time between two checks that are not forced: Android's 5 minutes.
  public static let checkInterval: Duration = .seconds(5 * 60)

  private struct State: Sendable {
    var current = SecurityState()
    var lastCheck: ContinuousClock.Instant?
    var observers: [UUID: AsyncStream<SecurityState>.Continuation] = [:]
  }

  private let jailbreakDetector: JailbreakDetector
  private let appIntegrityChecker: AppIntegrityChecker
  private let securityPreferences: SecurityPreferences
  private let clock: any NyxClock
  private let isDebugBuild: Bool
  private let log: NyxLog
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let checking = AsyncLock()

  /// A manager over `jailbreakDetector` and `appIntegrityChecker` whose policy asks
  /// `securityPreferences` what was accepted, with the policy of this build.
  public convenience init(
    jailbreakDetector: JailbreakDetector,
    appIntegrityChecker: AppIntegrityChecker,
    securityPreferences: SecurityPreferences,
    clock: any NyxClock = SystemClock()
  ) {
    self.init(
      jailbreakDetector: jailbreakDetector,
      appIntegrityChecker: appIntegrityChecker,
      securityPreferences: securityPreferences,
      clock: clock,
      isDebugBuild: BuildConfiguration.isDebug
    )
  }

  /// A manager with the policy of a debug build or of a release build, for tests.
  init(
    jailbreakDetector: JailbreakDetector,
    appIntegrityChecker: AppIntegrityChecker,
    securityPreferences: SecurityPreferences,
    clock: any NyxClock,
    isDebugBuild: Bool,
    log: NyxLog = NyxLog(.lock)
  ) {
    self.jailbreakDetector = jailbreakDetector
    self.appIntegrityChecker = appIntegrityChecker
    self.securityPreferences = securityPreferences
    self.clock = clock
    self.isDebugBuild = isDebugBuild
    self.log = log
  }

  /// The latest outcome.
  public var securityState: SecurityState {
    state.withLock { $0.current }
  }

  /// The latest outcome and every new one.
  ///
  /// Hot, as Android's `StateFlow`: each stream starts with the latest outcome, then yields each
  /// outcome that differs from the one before (every check does, by its check time), the latest
  /// only when the caller falls behind, until the caller stops iterating.
  public func observeSecurityState() -> AsyncStream<SecurityState> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: SecurityState.self, bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    state.withLock { state in
      continuation.yield(state.current)
      state.observers[id] = continuation
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.observers.removeValue(forKey: id) }
    }
    return stream
  }

  /// Runs the first checks.
  ///
  /// - Throws: what `performSecurityChecks(force:)` throws.
  public func initialize() async throws {
    try await performSecurityChecks()
  }

  /// Runs jailbreak detection and the app integrity checks, unless the previous check ran within
  /// `checkInterval`, found nothing and `force` is false. The outcome is published and logged.
  ///
  /// - Throws: `CancellationError` when the task is cancelled while another check runs.
  @discardableResult
  public func performSecurityChecks(force: Bool = false) async throws -> SecurityCheckResult {
    try await checking.withLock {
      let now = clock.monotonicNow
      let skip = state.withLock { state -> SecurityState? in
        guard !force, state.current.isSecure, let lastCheck = state.lastCheck,
          now - lastCheck < Self.checkInterval
        else { return nil }
        return state.current
      }
      if let skip {
        return SecurityCheckResult(
          passed: skip.isSecure, rootDetection: nil, integrityCheck: nil, skipped: true)
      }

      let currentTime = clock.currentTimeMillis
      let rootResult = await jailbreakDetector.isDeviceJailbroken()
      let integrityResult = appIntegrityChecker.checkIntegrity()
      let isSecure = !rootResult.isJailbroken && !integrityResult.isCompromised
      let threatLevel = Self.threatLevel(rootResult, integrityResult)
      let failed = integrityResult.checks.filter { !$0.passed }
      var findings = Set(failed.map(\.finding))
      if rootResult.isJailbroken { findings.insert(.rooted) }
      let newState = SecurityState(
        isSecure: isSecure,
        isRooted: rootResult.isJailbroken,
        isCompromised: integrityResult.isCompromised,
        threatLevel: threatLevel,
        lastCheckTime: currentTime,
        rootDetails: rootResult.detectionMethods.filter(\.detected).map(\.name),
        integrityDetails: failed.map(\.name),
        findings: findings
      )
      publish(newState, checkedAt: now)
      logSecurityEvent(newState)

      return SecurityCheckResult(
        passed: isSecure, rootDetection: rootResult, integrityCheck: integrityResult,
        skipped: false)
    }
  }

  /// Whether the security policy lets the user keep using the app with the latest outcome.
  ///
  /// A debug build always does, and only warns. A release build does at `ThreatLevel.none` and
  /// `ThreatLevel.low`, at `ThreatLevel.medium` once the user has acknowledged every finding, and
  /// never at `ThreatLevel.high` or `ThreatLevel.critical`. An acknowledgement that cannot be read
  /// counts as none.
  public func shouldAllowAppUsage() -> Bool {
    let current = securityState
    if isDebugBuild {
      if !current.isSecure {
        log.warning("Security issues detected in debug build - normally would block")
      }
      return true
    }
    switch current.threatLevel {
    case .none, .low:
      return true
    case .medium:
      return securityPreferences.acknowledgedFindings().isSuperset(of: current.findings)
    case .high, .critical:
      return false
    }
  }

  /// The threat ladder: a jailbreak is high at a confidence over 0.8, medium over 0.5 and low
  /// otherwise; an integrity finding is as high as its risk, low or medium. The outcome is the
  /// higher of the two. Android's ladder makes a jailbroken device with a failed integrity check
  /// critical; here an integrity finding is a warning, so it never lifts a jailbreak to a level
  /// that offers only "Exit App".
  static func threatLevel(
    _ rootResult: JailbreakDetector.DetectionResult,
    _ integrityResult: AppIntegrityChecker.IntegrityCheckResult
  ) -> DeviceIntegrity.ThreatLevel {
    let integrityLevel: DeviceIntegrity.ThreatLevel =
      switch integrityResult.riskLevel {
      case .medium: .medium
      case .low: .low
      case .none: .none
      }
    guard rootResult.isJailbroken else { return integrityLevel }
    let rootLevel: DeviceIntegrity.ThreatLevel =
      rootResult.confidence > 0.8 ? .high : rootResult.confidence > 0.5 ? .medium : .low
    return max(rootLevel, integrityLevel)
  }

  /// Makes `newState` the latest outcome, checked at `instant`, and yields it to every stream
  /// when it differs from the one before.
  private func publish(_ newState: SecurityState, checkedAt instant: ContinuousClock.Instant) {
    state.withLock { state in
      state.lastCheck = instant
      guard state.current != newState else { return }
      state.current = newState
      for observer in state.observers.values {
        observer.yield(newState)
      }
    }
  }

  /// One warning line per finding, with the names of the methods and checks only.
  private func logSecurityEvent(_ state: SecurityState) {
    if state.isRooted {
      log.warning("Jailbreak detected: \(state.rootDetails.joined(separator: ", "))")
    }
    if state.isCompromised {
      log.warning("Integrity compromised: \(state.integrityDetails.joined(separator: ", "))")
    }
  }
}
