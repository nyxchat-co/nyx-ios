import NyxDomain
import NyxFoundation
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureLock

/// The device integrity half of nyx-android's `AppViewModel`: when the security warning is raised,
/// which threat levels may dismiss it, and when a dismissal is remembered. Ported from its
/// `AppViewModelTest`.
///
/// The use cases are the real ones over `FakeDeviceIntegrityRepository`, so the decision under
/// test runs from the repository's findings and policy answer all the way to the warning flag.
/// Android's fake allows use once every finding is acknowledged; this one answers the policy as
/// each test sets it, one answer per check.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class SecurityWarningViewModelTests {
  private var integrityRepository = FakeDeviceIntegrityRepository()
  private let clock = ManualClock(wallMillis: 1_700_000_000_000)

  private let medium = DeviceIntegrity(
    isSecure: false, isRooted: true, threatLevel: .medium, rootDetails: ["SU_BINARY"],
    findings: [.rooted])

  init() {
    integrityRepository.setUsageAllowed(false)
  }

  @Test("holds no integrity and no warning before the first check arrives")
  func initialState() {
    let viewModel = createViewModel()

    #expect(viewModel.securityState == nil)
    #expect(!viewModel.showSecurityWarning)
    #expect(viewModel.warningToShow == nil)
  }

  @Test("raises the warning for an insecure device the policy withholds")
  func insecureAndWithheld() async {
    let viewModel = createViewModel()

    await emit(medium, to: viewModel)

    #expect(viewModel.securityState == medium)
    #expect(viewModel.showSecurityWarning)
    #expect(viewModel.warningToShow == medium)
  }

  @Test("keeps the warning down for an insecure device the policy allows")
  func insecureAndAllowed() async {
    // Debug builds, low threats, and medium threats the user acknowledged
    integrityRepository.setUsageAllowed(true)
    let viewModel = createViewModel()

    await emit(medium, to: viewModel)

    #expect(viewModel.securityState == medium)
    #expect(!viewModel.showSecurityWarning)
  }

  @Test("keeps the warning down on a secure device")
  func secureDevice() async {
    let viewModel = createViewModel()

    await emit(DeviceIntegrity(), to: viewModel)

    #expect(viewModel.securityState == DeviceIntegrity())
    #expect(!viewModel.showSecurityWarning)
    #expect(viewModel.warningToShow == nil)
  }

  @Test("acknowledging records the acknowledgement and hides the warning")
  func acknowledge() async {
    let viewModel = createViewModel()
    await emit(medium, to: viewModel)

    viewModel.acknowledgeSecurityRisk(.rooted)

    #expect(integrityRepository.acknowledgedFindings() == [.rooted])
    #expect(!viewModel.showSecurityWarning)
  }

  @Test("two findings are shown one after the other, each accepted on its own")
  func twoFindings() async {
    let viewModel = createViewModel()
    var both = medium
    both.findings = [.debugger, .injectedTool]
    await emit(both, to: viewModel)
    #expect(viewModel.pendingFindings == [.injectedTool, .debugger])

    viewModel.acknowledgeSecurityRisk(.injectedTool)

    #expect(viewModel.warningToShow == both)
    #expect(viewModel.pendingFindings == [.debugger])
    #expect(integrityRepository.acknowledgedFindings() == [.injectedTool])

    clock.advance(by: SecurityWarningViewModel.acknowledgeDebounce)
    viewModel.acknowledgeSecurityRisk(.debugger)

    #expect(!viewModel.showSecurityWarning)
    #expect(integrityRepository.acknowledgedFindings() == [.injectedTool, .debugger])
  }

  @Test("a warning that has just come up, or come back, takes no tap yet")
  func justComeUp() async {
    let viewModel = createViewModel()
    await emit(medium, to: viewModel, settled: false)

    viewModel.acknowledgeSecurityRisk(.rooted)

    #expect(integrityRepository.acknowledgedFindings().isEmpty)

    clock.advance(by: SecurityWarningViewModel.acknowledgeDebounce)
    viewModel.dismissSecurityWarning()
    await emit(medium, to: viewModel, settled: false)
    viewModel.acknowledgeSecurityRisk(.rooted)

    #expect(integrityRepository.acknowledgedFindings().isEmpty)
    #expect(viewModel.showSecurityWarning)

    clock.advance(by: SecurityWarningViewModel.acknowledgeDebounce)
    viewModel.acknowledgeSecurityRisk(.rooted)

    #expect(integrityRepository.acknowledgedFindings() == [.rooted])
  }

  @Test("a tap right after a check puts another finding first is ignored")
  func checkChangesTheFinding() async {
    let viewModel = createViewModel()
    var tool = medium
    tool.findings = [.injectedTool]
    await emit(medium, to: viewModel)
    await emit(tool, to: viewModel, settled: false)

    viewModel.acknowledgeSecurityRisk(.injectedTool)

    #expect(viewModel.pendingFindings == [.injectedTool])
    #expect(integrityRepository.acknowledgedFindings().isEmpty)

    // The same first finding again does not start the wait over
    clock.advance(by: SecurityWarningViewModel.acknowledgeDebounce - .milliseconds(1))
    await emit(tool, to: viewModel, settled: false)
    clock.advance(by: .milliseconds(1))
    viewModel.acknowledgeSecurityRisk(.injectedTool)

    #expect(integrityRepository.acknowledgedFindings() == [.injectedTool])
  }

  @Test("the second half of a double tap does not accept the next warning")
  func doubleTap() async {
    let viewModel = createViewModel()
    var both = medium
    both.findings = [.debugger, .injectedTool]
    await emit(both, to: viewModel)
    viewModel.acknowledgeSecurityRisk(.injectedTool)

    clock.advance(by: SecurityWarningViewModel.acknowledgeDebounce - .milliseconds(1))
    viewModel.acknowledgeSecurityRisk(.debugger)

    #expect(viewModel.pendingFindings == [.debugger])
    #expect(viewModel.showSecurityWarning)
    #expect(integrityRepository.acknowledgedFindings() == [.injectedTool])
  }

  @Test("accepting one finding does not silence another")
  func anotherFinding() async {
    let viewModel = createViewModel()
    await emit(medium, to: viewModel)
    viewModel.acknowledgeSecurityRisk(.rooted)

    var other = medium
    other.isRooted = false
    other.findings = [.debugger]
    await emit(other, to: viewModel)

    #expect(viewModel.showSecurityWarning)
    #expect(viewModel.pendingFindings == [.debugger])
  }

  @Test("dismissing a medium warning hides it without recording an acknowledgement")
  func dismissMedium() async {
    let viewModel = createViewModel()
    await emit(medium, to: viewModel)

    viewModel.dismissSecurityWarning()

    #expect(!viewModel.showSecurityWarning)
    #expect(integrityRepository.acknowledgedFindings().isEmpty)
  }

  @Test("a high or critical warning cannot be dismissed")
  func highOrCriticalStays() async {
    for level in [DeviceIntegrity.ThreatLevel.high, .critical] {
      // A repository per view model: its stream has one consumer
      integrityRepository = FakeDeviceIntegrityRepository()
      integrityRepository.setUsageAllowed(false)
      let viewModel = createViewModel()
      var finding = medium
      finding.threatLevel = level
      await emit(finding, to: viewModel)

      viewModel.dismissSecurityWarning()

      #expect(viewModel.showSecurityWarning, "\(level) warning was dismissed")
    }
  }

  @Test("a dismissed warning comes back with the next check the policy still withholds")
  func dismissalLastsUntilTheNextCheck() async {
    let viewModel = createViewModel()
    await emit(medium, to: viewModel)
    viewModel.dismissSecurityWarning()

    // The next check finds the same thing: a dismissal is only remembered until then
    await emit(medium, to: viewModel)

    #expect(viewModel.showSecurityWarning)
  }

  @Test("an acknowledged warning stays down on the next check the policy now allows")
  func acknowledgementLasts() async {
    // The policy withholds the first check and, once acknowledged, allows the next
    integrityRepository.setUsageAllowed(false, true)
    let viewModel = createViewModel()
    await emit(medium, to: viewModel)
    viewModel.acknowledgeSecurityRisk(.rooted)

    await emit(medium, to: viewModel)

    #expect(!viewModel.showSecurityWarning)
  }

  @Test("a warning goes when the next check no longer needs it")
  func goesWhenNoLongerNeeded() async {
    integrityRepository.setUsageAllowed(false, true)
    let viewModel = createViewModel()
    await emit(medium, to: viewModel)

    await emit(medium, to: viewModel)

    #expect(!viewModel.showSecurityWarning)
    #expect(viewModel.warningToShow == nil)
  }

  @Test("checking security runs one device integrity check")
  func checkSecurity() async {
    let viewModel = createViewModel()

    viewModel.checkSecurity()
    await settle(viewModel)

    #expect(integrityRepository.calls.filter { $0 == .checkDeviceIntegrity }.count == 1)
  }

  // MARK: - Not on Android

  @Test("should keep the warning up when the acknowledgement cannot be recorded")
  func acknowledgementFails() async {
    let viewModel = createViewModel()
    await emit(medium, to: viewModel)
    integrityRepository.setFailure(KotlinException("store unavailable"))

    viewModel.acknowledgeSecurityRisk(.rooted)

    #expect(viewModel.showSecurityWarning)
    #expect(viewModel.pendingFindings == [.rooted])
    #expect(viewModel.error != nil)
  }

  @Test("should keep a failed check as the error, without a banner")
  func checkFails() async {
    let errorHandler = RecordingErrorHandler()
    let viewModel = createViewModel(errorHandler: errorHandler)
    integrityRepository.setFailure(KotlinException("check failed"))

    viewModel.checkSecurity()
    await settle(viewModel)

    #expect(viewModel.error != nil)
    #expect(errorHandler.errors.isEmpty)
  }

  // MARK: - Fixtures

  /// The view model, started as Android's `init` starts it.
  private func createViewModel(errorHandler: RecordingErrorHandler? = nil)
    -> SecurityWarningViewModel
  {
    let viewModel = SecurityWarningViewModel(
      observeDeviceIntegrityUseCase: ObserveDeviceIntegrityUseCase(
        deviceIntegrityRepository: integrityRepository),
      checkDeviceIntegrityUseCase: CheckDeviceIntegrityUseCase(
        deviceIntegrityRepository: integrityRepository),
      acknowledgeDeviceIntegrityRiskUseCase: AcknowledgeDeviceIntegrityRiskUseCase(
        deviceIntegrityRepository: integrityRepository),
      clock: clock,
      globalErrorHandler: errorHandler
    )
    viewModel.start()
    return viewModel
  }

  /// Sends `integrity` as the next check's finding and waits until the view model has it, as
  /// Android's unconfined dispatcher hands it over inside `emit`.
  /// The clock then moves on, so what the check shows has stood long enough to be tapped; a test
  /// of the taps passes false.
  private func emit(
    _ integrity: DeviceIntegrity, to viewModel: SecurityWarningViewModel, settled: Bool = true
  ) async {
    let received = viewModel.checksReceived
    integrityRepository.emit(integrity)
    #expect(await waitUntil { viewModel.checksReceived > received })
    if settled { clock.advance(by: SecurityWarningViewModel.acknowledgeDebounce) }
  }

  /// Waits until the view model's one-off jobs have finished; the stream it follows runs on.
  private func settle(_ viewModel: SecurityWarningViewModel) async {
    #expect(await waitUntil { viewModel.runningJobCount <= 1 })
  }
}

/// Which text the warning opens with for what a check found: the port of nyx-android's
/// `SecurityWarningTextTest`, plus the iOS-only finding.
@Suite(.timeLimit(.minutes(1)))
struct SecurityWarningContentTests {
  @Test(
    "the warning tells the most serious finding",
    arguments: [
      ([.rooted], .medium, .securityTitlePhoneRooted, .securityMsgPhoneRooted),
      ([.rooted], .high, .securityTitlePhoneBlocked, .securityMsgPhoneBlocked),
      ([.appChanged], .critical, .securityTitleAppChanged, .securityMsgAppChanged),
      ([.injectedTool], .medium, .securityTitleInjectedTool, .securityMsgInjectedTool),
      ([.injectedTool], .high, .securityTitleInjectedTool, .securityMsgInjectedTool),
      ([.debugger], .medium, .securityTitleDebugger, .securityMsgDebugger),
      ([.debugger], .high, .securityTitleDebugger, .securityMsgDebugger),
      ([.unknownSource], .low, .securityTitleUnknownSource, .securityMsgUnknownSource),
      ([.unknownSource], .high, .securityTitleUnknownSource, .securityMsgUnknownSource),
      ([.testBuild], .medium, .securityTitleTestBuild, .securityMsgTestBuild),
      ([.testBuild], .high, .securityTitleTestBuild, .securityMsgTestBuild),
      ([.emulator], .medium, .securityTitleEmulator, .securityMsgEmulator),
      ([.emulator], .high, .securityTitleEmulator, .securityMsgEmulator),
      ([.rooted, .appChanged], .critical, .securityTitlePhoneBlocked, .securityMsgPhoneBlocked),
      ([.injectedTool, .rooted], .critical, .securityTitlePhoneBlocked, .securityMsgPhoneBlocked),
      ([.injectedTool, .appChanged], .critical, .securityTitleAppChanged, .securityMsgAppChanged),
      (
        [.testBuild, .emulator, .injectedTool], .high, .securityTitleTestBuild,
        .securityMsgTestBuild
      ),
      (
        [.emulator, .debugger, .injectedTool], .high, .securityTitleInjectedTool,
        .securityMsgInjectedTool
      ),
      ([.emulator, .debugger], .high, .securityTitleDebugger, .securityMsgDebugger),
      (
        [.emulator, .testBuild, .unknownSource], .medium, .securityTitleUnknownSource,
        .securityMsgUnknownSource
      ),
    ] as [(Set<DeviceIntegrity.Finding>, DeviceIntegrity.ThreatLevel, L10nKey, L10nKey)])
  func content(
    findings: Set<DeviceIntegrity.Finding>, level: DeviceIntegrity.ThreatLevel, title: L10nKey,
    message: L10nKey
  ) async {
    let repository = FakeDeviceIntegrityRepository()
    var statuses = ObserveDeviceIntegrityUseCase(deviceIntegrityRepository: repository)()
      .makeAsyncIterator()
    repository.emit(DeviceIntegrity(isSecure: false, threatLevel: level, findings: findings))

    let first = await statuses.next()?.pendingFindings.first
    let content = first.map { SecurityWarningContent($0, exitOnly: level >= .high) }

    #expect(content?.titleKey == title)
    #expect(content?.messageKey == message)
    #expect(content?.exitOnly == (level >= .high))
  }
}
