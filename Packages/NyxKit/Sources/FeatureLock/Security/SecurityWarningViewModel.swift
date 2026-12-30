import NyxDomain
import NyxFoundation
import Observation

/// When the security warning shows and how it closes: the device integrity half of nyx-android's
/// `AppViewModel`. Its other halves, the banners, the network status and the
/// update prompt, belong to the composition root.
///
/// - Each check the device integrity repository reports arrives as `securityState`, and raises the
///   warning when the device is insecure and the security policy withholds use of the app for the
///   findings, or takes it down when it no longer does.
/// - The warning tells one finding at a time, the most serious first. "I Understand" records that
///   one and the next follows; the warning hides after the last. When it cannot be recorded the
///   warning stays up and the failure is kept as `error`.
/// - "I Understand" is ignored for `acknowledgeDebounce` after the finding on screen changes: a
///   warning that comes up or comes back, the next one after an acknowledgement, another one a
///   check brings. The tap was meant for what stood there a moment ago.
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
  /// What the warning has still to tell, the first one on screen.
  public private(set) var pendingFindings: [DeviceIntegrity.Finding] = []

  static let acknowledgeDebounce: Duration = .milliseconds(500)

  private let observeDeviceIntegrityUseCase: ObserveDeviceIntegrityUseCase
  private let checkDeviceIntegrityUseCase: CheckDeviceIntegrityUseCase
  private let acknowledgeDeviceIntegrityRiskUseCase: AcknowledgeDeviceIntegrityRiskUseCase

  private let clock: any NyxClock

  @ObservationIgnored private var isObserving = false
  /// When the finding on screen last changed.
  @ObservationIgnored private var findingShownAt: ContinuousClock.Instant?
  /// How many checks have arrived: a test seam, for the tests that wait for a check that changes
  /// nothing.
  @ObservationIgnored private(set) var checksReceived = 0

  public init(
    observeDeviceIntegrityUseCase: ObserveDeviceIntegrityUseCase,
    checkDeviceIntegrityUseCase: CheckDeviceIntegrityUseCase,
    acknowledgeDeviceIntegrityRiskUseCase: AcknowledgeDeviceIntegrityRiskUseCase,
    clock: any NyxClock = SystemClock(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.observeDeviceIntegrityUseCase = observeDeviceIntegrityUseCase
    self.checkDeviceIntegrityUseCase = checkDeviceIntegrityUseCase
    self.acknowledgeDeviceIntegrityRiskUseCase = acknowledgeDeviceIntegrityRiskUseCase
    self.clock = clock
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  /// The check the warning is about: `securityState` while the warning is raised, the device is
  /// insecure and a finding is left to tell, else nil. The finding shown is the first of
  /// `pendingFindings`. Android's `AppContent` shows `SecurityWarningDialog` on the same rule.
  public var warningToShow: DeviceIntegrity? {
    guard showSecurityWarning, let securityState, !securityState.isSecure,
      !pendingFindings.isEmpty
    else { return nil }
    return securityState
  }

  /// Starts following the checks, once.
  public func start() {
    guard !isObserving else { return }
    isObserving = true
    launchWithErrorHandling { [self] in
      for await status in observeDeviceIntegrityUseCase() {
        checksReceived += 1
        updateWarning {
          securityState = status.integrity
          pendingFindings = status.pendingFindings
          // Up only while the latest check needs it; a dismissal lasts until the next that does.
          showSecurityWarning = status.requiresWarning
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

  /// "I Understand": the acknowledgement of `finding` is recorded, then the next one shows, or the
  /// warning goes.
  public func acknowledgeSecurityRisk(_ finding: DeviceIntegrity.Finding) {
    if let findingShownAt, clock.monotonicNow - findingShownAt < Self.acknowledgeDebounce {
      return
    }
    do {
      try acknowledgeDeviceIntegrityRiskUseCase(finding)
      updateWarning {
        pendingFindings.removeAll { $0 == finding }
        if pendingFindings.isEmpty { showSecurityWarning = false }
      }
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

  private var findingOnScreen: DeviceIntegrity.Finding? {
    showSecurityWarning ? pendingFindings.first : nil
  }

  private func updateWarning(_ update: () -> Void) {
    let before = findingOnScreen
    update()
    if findingOnScreen != before { findingShownAt = clock.monotonicNow }
  }
}
