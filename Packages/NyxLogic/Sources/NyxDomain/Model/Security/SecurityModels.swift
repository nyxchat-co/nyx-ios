/// The result of an authentication attempt.
public enum AuthenticationResult: Sendable, Hashable {
  /// Authentication was successful.
  case success
  /// Authentication failed for `reason`.
  case failure(reason: FailureReason)
  /// The app is locked out after too many failed attempts.
  case lockedOut(remainingSeconds: Int64)
}

/// Why an authentication attempt failed. The raw value is the Kotlin name.
public enum FailureReason: String, Sendable, Hashable, CaseIterable {
  /// The PIN or password is incorrect.
  case invalidCredentials = "INVALID_CREDENTIALS"
  /// The biometric data does not match the enrolled data.
  case biometricNotRecognized = "BIOMETRIC_NOT_RECOGNIZED"
  /// The biometric hardware failed or is unavailable.
  case biometricError = "BIOMETRIC_ERROR"
  case userCancelled = "USER_CANCELLED"
  /// A system-level error occurred.
  case systemError = "SYSTEM_ERROR"
}

/// PIN attempt information and lockout status, as `SecurityRepository.getPinAttemptInfo` reports
/// it.
public struct PinAttemptInfo: Sendable, Hashable {
  /// Failed attempts in the current cycle.
  public var failedAttempts: Int
  /// Attempts remaining before lockout.
  public var remainingAttempts: Int
  public var isLockedOut: Bool
  /// Seconds remaining in the lockout, 0 when not locked out.
  public var remainingLockoutSeconds: Int64

  public init(
    failedAttempts: Int = 0,
    remainingAttempts: Int = 6,
    isLockedOut: Bool = false,
    remainingLockoutSeconds: Int64 = 0
  ) {
    self.failedAttempts = failedAttempts
    self.remainingAttempts = remainingAttempts
    self.isLockedOut = isLockedOut
    self.remainingLockoutSeconds = remainingLockoutSeconds
  }
}

/// The outcome of the latest device integrity check, as the security warning renders it: the
/// jailbreak detection plus the app integrity checks (signature, debugger, hooking frameworks).
///
/// The defaults describe a device with no findings, which is also what is reported before the
/// first check completes.
public struct DeviceIntegrity: Sendable, Hashable {
  /// True when jailbreak detection found nothing and every integrity check passed.
  public var isSecure: Bool
  /// True when jailbreak detection fired. Named after Android's root detection.
  public var isRooted: Bool
  /// True when at least one app integrity check failed.
  public var isCompromised: Bool
  /// How serious the findings are taken together.
  public var threatLevel: ThreatLevel
  /// Names of the jailbreak detection methods that fired.
  public var rootDetails: [String]
  /// Names of the app integrity checks that failed.
  public var integrityDetails: [String]
  /// What the two found, as the warning tells it apart.
  public var findings: Set<Finding>

  public init(
    isSecure: Bool = true,
    isRooted: Bool = false,
    isCompromised: Bool = false,
    threatLevel: ThreatLevel = .none,
    rootDetails: [String] = [],
    integrityDetails: [String] = [],
    findings: Set<Finding> = []
  ) {
    self.isSecure = isSecure
    self.isRooted = isRooted
    self.isCompromised = isCompromised
    self.threatLevel = threatLevel
    self.rootDetails = rootDetails
    self.integrityDetails = integrityDetails
    self.findings = findings
  }

  /// One thing a check can find. Declared from the most serious, which is the order they are
  /// warned about. `unknownSource` is iOS only.
  public enum Finding: Sendable, Hashable, CaseIterable, Comparable {
    case rooted
    case appChanged
    case unknownSource
    case testBuild
    case injectedTool
    case debugger
    case emulator
  }

  /// Severity of the findings, in ascending order, so levels compare with `<` and `>`. What the
  /// app does at each level is up to `DeviceIntegrityRepository.isAppUsageAllowed`. The raw value
  /// is the Kotlin name.
  public enum ThreatLevel: String, Sendable, Hashable, CaseIterable, Comparable {
    case none = "NONE"
    case low = "LOW"
    case medium = "MEDIUM"
    case high = "HIGH"
    case critical = "CRITICAL"

    public static func < (lhs: ThreatLevel, rhs: ThreatLevel) -> Bool {
      lhs.ordinal < rhs.ordinal
    }

    /// The position of the level in its declaration, as Kotlin's `ordinal`.
    private var ordinal: Int {
      switch self {
      case .none: 0
      case .low: 1
      case .medium: 2
      case .high: 3
      case .critical: 4
      }
    }
  }
}

/// One device integrity check as the app-wide security warning sees it.
public struct DeviceIntegrityStatus: Sendable, Hashable {
  /// What the check found.
  public var integrity: DeviceIntegrity
  /// True when the device is insecure and the security policy withholds use of the app for these
  /// findings, so the warning has to be raised.
  public var requiresWarning: Bool
  /// The findings a warning has still to tell, the most serious first.
  public var pendingFindings: [DeviceIntegrity.Finding]

  public init(
    integrity: DeviceIntegrity, requiresWarning: Bool,
    pendingFindings: [DeviceIntegrity.Finding]
  ) {
    self.integrity = integrity
    self.requiresWarning = requiresWarning
    self.pendingFindings = pendingFindings
  }
}
