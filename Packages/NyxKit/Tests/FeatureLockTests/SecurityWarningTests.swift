import NyxDomain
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
/// Android's fake allows use once the risk is acknowledged; this one answers the policy as each
/// test sets it, one answer per check.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class SecurityWarningViewModelTests {
  private var integrityRepository = FakeDeviceIntegrityRepository()

  private let medium = DeviceIntegrity(
    isSecure: false, isRooted: true, threatLevel: .medium, rootDetails: ["SU_BINARY"])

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

    viewModel.acknowledgeSecurityRisk()

    #expect(integrityRepository.calls.contains(.acknowledgeRisk))
    #expect(!viewModel.showSecurityWarning)
  }

  @Test("dismissing a medium warning hides it without recording an acknowledgement")
  func dismissMedium() async {
    let viewModel = createViewModel()
    await emit(medium, to: viewModel)

    viewModel.dismissSecurityWarning()

    #expect(!viewModel.showSecurityWarning)
    #expect(!integrityRepository.calls.contains(.acknowledgeRisk))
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
    viewModel.acknowledgeSecurityRisk()

    await emit(medium, to: viewModel)

    #expect(!viewModel.showSecurityWarning)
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

    viewModel.acknowledgeSecurityRisk()

    #expect(viewModel.showSecurityWarning)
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
      globalErrorHandler: errorHandler
    )
    viewModel.start()
    return viewModel
  }

  /// Sends `integrity` as the next check's finding and waits until the view model has it, as
  /// Android's unconfined dispatcher hands it over inside `emit`.
  private func emit(_ integrity: DeviceIntegrity, to viewModel: SecurityWarningViewModel) async {
    let received = viewModel.checksReceived
    integrityRepository.emit(integrity)
    #expect(await waitUntil { viewModel.checksReceived > received })
  }

  /// Waits until the view model's one-off jobs have finished; the stream it follows runs on.
  private func settle(_ viewModel: SecurityWarningViewModel) async {
    #expect(await waitUntil { viewModel.runningJobCount <= 1 })
  }
}

/// What the warning says for each finding.
struct SecurityWarningContentTests {
  @Test(
    "should pick the texts and the way out by the threat level and root",
    arguments: [
      (
        DeviceIntegrity.ThreatLevel.low, false, L10nKey.securityTitlePhoneUnsafe,
        L10nKey.securityMsgAppWatched, false
      ),
      (.medium, false, .securityTitlePhoneUnsafe, .securityMsgAppWatched, false),
      (.medium, true, .securityTitlePhoneUnsafe, .securityMsgPhoneRooted, false),
      (.high, true, .securityTitlePhoneBlocked, .securityMsgPhoneBlocked, true),
      (.critical, true, .securityTitlePhoneBlocked, .securityMsgPhoneBlocked, true),
      (.high, false, .securityTitleAppChanged, .securityMsgAppChanged, true),
      (.critical, false, .securityTitleAppChanged, .securityMsgAppChanged, true),
    ])
  func content(
    level: DeviceIntegrity.ThreatLevel, isRooted: Bool, title: L10nKey, message: L10nKey,
    exitOnly: Bool
  ) {
    let content = SecurityWarningContent(
      DeviceIntegrity(isSecure: false, isRooted: isRooted, threatLevel: level))

    #expect(content.titleKey == title)
    #expect(content.messageKey == message)
    #expect(content.exitOnly == exitOnly)
  }
}
