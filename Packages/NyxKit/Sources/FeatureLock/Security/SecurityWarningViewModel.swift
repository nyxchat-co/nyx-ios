import NyxDomain
import Observation

/// When the security warning shows and how it closes: the device integrity half of nyx-android's
/// `AppViewModel`. Its other halves, the banners, the network status and the
/// update prompt, belong to the composition root.
///
/// - Each check the device integrity repository reports arrives as `securityState`, and raises the
///   warning when the device is insecure and the security policy withholds use of the app for the
///   findings.
/// - "I Understand" records the acknowledgement and hides the warning; when it cannot be
///   recorded the warning stays up and the failure is kept as `error`.
/// - "Cancel", a tap outside or the escape gesture hides a warning of a medium threat or less
///   until the next check; a high or critical one stays up.
///
/// Nothing runs as the view model is made: the composition root calls `start()`, which Android
/// runs in `init`, and `checkSecurity()` as the app's content appears.
@MainActor
@Observable
public final class SecurityWarningViewModel: BaseViewModel {
  /// What the last check found, or nil before the first one arrives.
  public private(set) var securityState: DeviceIntegrity?
  public private(set) var showSecurityWarning = false

  private let observeDeviceIntegrityUseCase: ObserveDeviceIntegrityUseCase
  private let checkDeviceIntegrityUseCase: CheckDeviceIntegrityUseCase
  private let acknowledgeDeviceIntegrityRiskUseCase: AcknowledgeDeviceIntegrityRiskUseCase

  @ObservationIgnored private var isObserving = false
  /// How many checks have arrived: a test seam, for the tests that wait for a check that changes
  /// nothing.
  @ObservationIgnored private(set) var checksReceived = 0

  public init(
    observeDeviceIntegrityUseCase: ObserveDeviceIntegrityUseCase,
    checkDeviceIntegrityUseCase: CheckDeviceIntegrityUseCase,
    acknowledgeDeviceIntegrityRiskUseCase: AcknowledgeDeviceIntegrityRiskUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.observeDeviceIntegrityUseCase = observeDeviceIntegrityUseCase
    self.checkDeviceIntegrityUseCase = checkDeviceIntegrityUseCase
    self.acknowledgeDeviceIntegrityRiskUseCase = acknowledgeDeviceIntegrityRiskUseCase
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  /// The finding the warning shows: `securityState` while the warning is raised and the device is
  /// insecure, else nil. Android's `AppContent` shows `SecurityWarningDialog` on the same rule.
  public var warningToShow: DeviceIntegrity? {
    guard showSecurityWarning, let securityState, !securityState.isSecure else { return nil }
    return securityState
  }

  /// Starts following the checks, once.
  public func start() {
    guard !isObserving else { return }
    isObserving = true
    launchWithErrorHandling { [self] in
      for await status in observeDeviceIntegrityUseCase() {
        checksReceived += 1
        securityState = status.integrity

        // Raised when insecure and not allowed; a dismissal lasts until the next such check.
        if status.requiresWarning {
          showSecurityWarning = true
        }
      }
    }
  }

  /// Starts a device integrity check; its result arrives through `start()`'s stream. A check that
  /// fails is kept as `error`, without a banner.
  public func checkSecurity() {
    launchWithErrorHandling { [self] in
      try await checkDeviceIntegrityUseCase()
    }
  }

  /// "I Understand": the acknowledgement is recorded, then the warning goes.
  public func acknowledgeSecurityRisk() {
    do {
      try acknowledgeDeviceIntegrityRiskUseCase()
      showSecurityWarning = false
    } catch {
      // Not recorded: the warning stays, so the risk is never taken as accepted.
      handleError(error, showGlobalBanner: false)
    }
  }

  /// "Cancel", a tap outside or the escape gesture: only a medium threat or less goes.
  public func dismissSecurityWarning() {
    if let securityState, securityState.threatLevel <= .medium {
      showSecurityWarning = false
    }
  }
}
