import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureSettings

/// The tests of `SettingsViewModelTests` on the port's own; incognito keyboard, screen lock:
/// nyx-android's SettingsViewModelTest; media quality (docs/protocols/attachments.md, "On the
/// device"): nyx-android's SettingsViewModelTest; pIN step-up.
extension SettingsViewModelTests {
  // MARK: The port's own

  @Test("should read nothing until the screen appears, and load once however often it appears")
  func loadsOnceAtFirstAppearance() async {
    // Given
    let vm = fixture.makeViewModel()
    #expect(fixture.getUserProfile.callCount == 0)
    #expect(vm.state.isLoading)

    // When
    vm.onAppear()
    await advanceUntilIdle(vm)
    vm.onAppear()
    await advanceUntilIdle(vm)

    // Then
    #expect(fixture.getUserProfile.callCount == 1)
    #expect(fixture.getAvailableLanguages.callCount == 1)
    #expect(fixture.getNotificationAccess.callCount == 1)
    #expect(fixture.getAppLockTimeout.callCount == 1)
    #expect(!vm.state.isLoading)
  }

  @Test("should load again on retry, showing the spinner from the tap")
  func retriesLoad() async {
    // Given the first read found no profile
    fixture.getUserProfile.stub(.noUser)
    let vm = await fixture.loadedViewModel()
    #expect(vm.state.loadFailed)
    fixture.getUserProfile.stub(.success(SettingsFixture.user()))

    // When
    vm.load()

    // Then the spinner is up before the job runs, as with Dispatchers.Main.immediate
    #expect(vm.state.isLoading)
    #expect(!vm.state.loadFailed)
    await advanceUntilIdle(vm)
    #expect(vm.state.hasContent)
    #expect(vm.state.displayName == SettingsFixture.name)
  }

  @Test("should show the retry state when a read throws")
  func showsRetryWhenReadThrows() async {
    // Given
    fixture.getNotificationAccess.stub(throwing: TestFailure("store unreadable"))

    // When
    let vm = await fixture.loadedViewModel()

    // Then the job ends at the throw: the error is kept, with no banner, and Retry is drawn
    #expect(!vm.state.isLoading)
    #expect(vm.state.loadFailed)
    #expect(vm.error != nil)
    #expect(fixture.errorHandler.errors.isEmpty)
    #expect(fixture.getNotificationAccess.callCount == 1)
  }

  @Test("link previews are off by default and shown as the setting reads")
  func linkPreviewsFollowTheSetting() async {
    #expect(!SettingsUiState().isLinkPreviewEnabled)
    #expect(!(await fixture.loadedViewModel().state.isLinkPreviewEnabled))

    fixture.getLinkPreviewEnabled.stub(true)
    #expect(await fixture.loadedViewModel().state.isLinkPreviewEnabled)
  }

  @Test("a setting that cannot be read shows link previews off")
  func anUnreadableSettingShowsOff() async {
    fixture.getLinkPreviewEnabled.stub(throwing: TestFailure("store unreadable"))

    let vm = await fixture.loadedViewModel()

    #expect(!vm.state.isLinkPreviewEnabled)
    #expect(!vm.state.isLoading)
  }

  @Test("the link preview switch moves at once and writes the setting")
  func theSwitchWritesTheSetting() async {
    let vm = await fixture.loadedViewModel()

    vm.onLinkPreviewToggled(true)

    #expect(vm.state.isLinkPreviewEnabled)
    #expect(fixture.setLinkPreviewEnabled.calls == [true])
    vm.onLinkPreviewToggled(false)
    #expect(!vm.state.isLinkPreviewEnabled)
    #expect(fixture.setLinkPreviewEnabled.calls == [true, false])
  }

  @Test("a write that fails puts the link preview switch back")
  func aFailedWriteRevertsTheSwitch() async {
    let vm = await fixture.loadedViewModel()
    fixture.setLinkPreviewEnabled.fail(with: TestFailure("keychain locked"))

    vm.onLinkPreviewToggled(true)

    #expect(!vm.state.isLinkPreviewEnabled)
    #expect(fixture.setLinkPreviewEnabled.calls == [true])
  }

  // MARK: incognito keyboard, screen lock: nyx-android's SettingsViewModelTest

  @Test("should have the incognito keyboard off until the user turns it on")
  func incognitoKeyboardOffByDefault() async {
    #expect(!SettingsUiState().isIncognitoKeyboardEnabled)
    #expect(!(await fixture.loadedViewModel().state.isIncognitoKeyboardEnabled))
  }

  @Test("should have screen security on until the user turns it off")
  func screenSecurityOnByDefault() async {
    #expect(SettingsUiState().isScreenSecurityEnabled)
    #expect(await fixture.loadedViewModel().state.isScreenSecurityEnabled)
  }

  @Test("should store the screen security switch and move it at once")
  func screenSecurityToggleIsStored() async {
    let vm = await fixture.loadedViewModel()

    vm.onScreenSecurityToggled(false)

    #expect(!vm.state.isScreenSecurityEnabled)
    #expect(!fixture.screenSecurityStore.isEnabled)
  }

  @Test("should show the stored incognito keyboard setting")
  func incognitoKeyboardFollowsTheSetting() async {
    fixture.getIncognitoKeyboardEnabled.stub(true)

    #expect(await fixture.loadedViewModel().state.isIncognitoKeyboardEnabled)
  }

  @Test("should show the incognito keyboard on when the setting cannot be read")
  func anUnreadableIncognitoSettingShowsOn() async {
    fixture.getIncognitoKeyboardEnabled.stub(throwing: TestFailure("store unreadable"))

    let vm = await fixture.loadedViewModel()

    #expect(vm.state.isIncognitoKeyboardEnabled)
    #expect(!vm.state.isLoading)
  }

  @Test("should store the incognito keyboard switch and move it at once")
  func incognitoKeyboardSwitchWrites() async {
    let vm = await fixture.loadedViewModel()

    vm.onIncognitoKeyboardToggled(true)

    #expect(vm.state.isIncognitoKeyboardEnabled)
    #expect(fixture.setIncognitoKeyboardEnabled.calls == [true])
    vm.onIncognitoKeyboardToggled(false)
    #expect(!vm.state.isIncognitoKeyboardEnabled)
    #expect(fixture.setIncognitoKeyboardEnabled.calls == [true, false])
  }

  @Test("should put the incognito keyboard switch back when the write fails")
  func aFailedIncognitoWriteRevertsTheSwitch() async {
    let vm = await fixture.loadedViewModel()
    fixture.setIncognitoKeyboardEnabled.fail(with: TestFailure("keychain locked"))

    vm.onIncognitoKeyboardToggled(true)

    #expect(!vm.state.isIncognitoKeyboardEnabled)
  }

  // MARK: media quality (docs/protocols/attachments.md, "On the device"): nyx-android's
  // SettingsViewModelTest

  @Test("should show standard media quality until the user chooses HD")
  func mediaQualityStandardByDefault() async {
    #expect(SettingsUiState().mediaQuality == .standard)
    let vm = await fixture.loadedViewModel()

    #expect(vm.state.mediaQuality == .standard)
    #expect(!vm.state.showMediaQualityModal)
  }

  @Test("should show the stored media quality")
  func mediaQualityFollowsTheSetting() async {
    fixture.getMediaQuality.stub(.hd)

    #expect(await fixture.loadedViewModel().state.mediaQuality == .hd)
  }

  @Test("should show standard when the media quality cannot be read, and still load the screen")
  func anUnreadableMediaQualityShowsStandard() async {
    fixture.getMediaQuality.stub(throwing: TestFailure("store unreadable"))

    let vm = await fixture.loadedViewModel()

    #expect(vm.state.mediaQuality == .standard)
    #expect(vm.state.hasContent)
  }

  @Test("should raise the media quality modal, which counts as a modal for the blur")
  func mediaQualityModal() async {
    let vm = await fixture.loadedViewModel()

    vm.onMediaQualityClicked()

    #expect(vm.state.showMediaQualityModal)
    #expect(vm.state.isAnyModalVisible)
    vm.onMediaQualityModalDismissed()
    #expect(!vm.state.showMediaQualityModal)
    #expect(!vm.state.isAnyModalVisible)
  }

  @Test("should store the media quality the user picked, close the modal and show it at once")
  func mediaQualityIsStored() async {
    let vm = await fixture.loadedViewModel()
    vm.onMediaQualityClicked()

    vm.onMediaQualitySelected(.hd)

    #expect(vm.state.mediaQuality == .hd)
    #expect(!vm.state.showMediaQualityModal)
    #expect(fixture.setMediaQuality.calls == [.hd])
  }

  @Test("should put the media quality back when the write fails, and close the modal")
  func aFailedMediaQualityWriteRevertsTheRow() async {
    let vm = await fixture.loadedViewModel()
    vm.onMediaQualityClicked()
    fixture.setMediaQuality.fail(with: TestFailure("keychain locked"))

    vm.onMediaQualitySelected(.hd)

    #expect(vm.state.mediaQuality == .standard)
    #expect(!vm.state.showMediaQualityModal)
  }

  @Test("should warn in Security while the phone has no passcode, and still show the screen")
  func warnsWithoutPasscode() async {
    fixture.hasSecureLockScreen.stub(false)

    let vm = await fixture.loadedViewModel()

    #expect(!vm.state.hasSecureLockScreen)
    #expect(vm.state.hasContent)
  }

  @Test("should show no warning when the phone has a passcode, or when that cannot be read")
  func noWarningWithPasscode() async {
    #expect(SettingsUiState().hasSecureLockScreen)
    #expect(await fixture.loadedViewModel().state.hasSecureLockScreen)

    fixture.hasSecureLockScreen.stub(throwing: TestFailure("unreadable"))
    #expect(await fixture.loadedViewModel().state.hasSecureLockScreen)
  }

  @Test("should drop the passcode warning on resume once a passcode is set")
  func dropsTheWarningOnResume() async {
    fixture.hasSecureLockScreen.stub(false)
    let vm = await fixture.loadedViewModel()
    fixture.hasSecureLockScreen.stub(true)

    vm.refreshSecurityState()
    #expect(await NyxTestSupport.advanceUntilIdle(vm))

    #expect(vm.state.hasSecureLockScreen)
  }

  @Test("should change what a tap shows before its job runs")
  func tapsChangeStateAtOnce() async {
    // Given
    let vm = await fixture.loadedViewModel()

    // When
    vm.onEditDisplayNameClicked()
    vm.onDisplayNameDraftChanged("Renamed")
    vm.onDisplayNameSaveClicked()
    vm.onLockTimeoutClicked()
    vm.onLockTimeoutSelected(.fiveMinutes)
    vm.onLanguageClicked()
    vm.onLanguageSelected("sr")

    // Then, before any job has run
    let state = vm.state
    #expect(state.isSavingDisplayName)
    #expect(state.displayNameError == nil)
    #expect(state.lockTimeout == .fiveMinutes)
    #expect(!state.showLockTimeoutModal)
    #expect(!state.showLanguageModal)
    #expect(state.currentLanguage?.code == "sr")
    #expect(fixture.updateDisplayName.calls.isEmpty)
    await advanceUntilIdle(vm)
    #expect(!vm.state.isSavingDisplayName)
  }

  @Test("should keep the rename in the saved state while it is in progress, and drop it after")
  func keepsRenameInSavedState() async {
    // Given
    let savedState = SettingsSavedState()
    let vm = await fixture.loadedViewModel(savedState: savedState)

    // When the editor opens and the draft changes
    vm.onEditDisplayNameClicked()
    #expect(savedState.isEditingName == true)
    #expect(savedState.displayNameDraft == SettingsFixture.name)
    vm.onDisplayNameDraftChanged("Half typed")
    #expect(savedState.displayNameDraft == "Half typed")

    // Then a cancel drops it
    vm.onDisplayNameEditCancelled()
    #expect(savedState.isEditingName == nil)
    #expect(savedState.displayNameDraft == nil)
    #expect(vm.state.displayNameDraft == SettingsFixture.name)
    #expect(!vm.state.isEditingDisplayName)

    // And so does a save that lands, but not one that is refused
    fixture.updateDisplayName.stub(.invalid(.tooLong))
    vm.onEditDisplayNameClicked()
    vm.onDisplayNameDraftChanged("Too long")
    vm.onDisplayNameSaveClicked()
    await advanceUntilIdle(vm)
    #expect(vm.state.displayNameError == .tooLong)
    #expect(savedState.displayNameDraft == "Too long")
    fixture.updateDisplayName.stub(.success)
    vm.onDisplayNameSaveClicked()
    await advanceUntilIdle(vm)
    #expect(savedState.isEditingName == nil)
    #expect(savedState.displayNameDraft == nil)
  }

  @Test("should clear the settings launch notice as a notification row is tapped again")
  func clearsSettingsLaunchNoticeOnTap() async {
    // Given
    let vm = await fixture.loadedViewModel()

    // When / Then
    vm.onSystemSettingsLaunchFailed()
    vm.onAllowNotificationsClicked()
    #expect(!vm.state.systemSettingsLaunchFailed)
    vm.onSystemSettingsLaunchFailed()
    vm.onAllowFullScreenIntentClicked()
    #expect(!vm.state.systemSettingsLaunchFailed)
  }

  @Test("should raise one prompt for a second tap on the biometric switch before the first ends")
  func ignoresSecondTapWhilePromptPending() async {
    // Given the first tap's event has reached the screen, which has not raised the prompt yet
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    #expect(await log.waitFor(count: 1))
    #expect(vm!.isBiometricPromptPending)

    // When the switch is tapped again
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    await advanceUntilIdle(vm!)
    vm = nil

    // Then no second request goes out, which the screen would answer with a second prompt
    #expect(await log.waitForEnd())
    #expect(log.events == [.requestBiometricAuthentication])
    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
  }

  @Test(
    "should ask for a new prompt once the pending one has ended",
    arguments: [SettingsPromptResult.succeeded, .cancelled, .failed])
  func asksAgainAfterPromptEnds(result: SettingsPromptResult) async {
    // Given a prompt is pending
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    #expect(await log.waitFor(count: 1))

    // When it ends and the switch is tapped again
    switch result {
    case .succeeded: vm!.onBiometricAuthenticationSucceeded()
    case .cancelled: vm!.onBiometricAuthenticationCancelled()
    case .failed: vm!.onBiometricAuthenticationFailed()
    }
    #expect(!vm!.isBiometricPromptPending)
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    #expect(await log.waitFor(count: 2))
    await advanceUntilIdle(vm!)
    vm = nil

    // Then the second tap asks for a prompt of its own
    #expect(await log.waitForEnd())
    #expect(log.events == [.requestBiometricAuthentication, .requestBiometricAuthentication])
  }

  @Test("should let go of a pending prompt when the tab resumes, so the switch never stays dead")
  func releasesPendingPromptOnResume() async {
    // Given a request whose outcome never comes back, as when its event reached no screen
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    #expect(await log.waitFor(count: 1))

    // When the tab resumes and the switch is tapped again
    vm!.refreshSecurityState()
    #expect(!vm!.isBiometricPromptPending)
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    #expect(await log.waitFor(count: 2))
    await advanceUntilIdle(vm!)
    vm = nil

    // Then
    #expect(await log.waitForEnd())
    #expect(log.events == [.requestBiometricAuthentication, .requestBiometricAuthentication])
  }

  /// Android's `SettingsViewModelTest` has no case of accepting the enrolment prompt either.
  @Test("should close the enrolment prompt, clear the launch notice and open the system settings")
  func acceptsEnrolmentPrompt() async {
    // Given the enrolment prompt is up and an earlier launch failure is still on the row
    fixture.getBiometricAvailability.stub(.notEnrolled)
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)
    vm!.onBiometricToggled(true)
    vm!.onBiometricEnrollmentLaunchFailed()
    #expect(vm!.state.showBiometricEnrollmentPrompt)
    #expect(vm!.state.enrollmentLaunchFailed)

    // When the user accepts it
    vm!.onBiometricEnrollmentAccepted()
    let state = vm!.state
    await advanceUntilIdle(vm!)
    vm = nil

    // Then
    #expect(!state.showBiometricEnrollmentPrompt)
    #expect(!state.isAnyModalVisible)
    #expect(!state.enrollmentLaunchFailed)
    #expect(await log.waitForEnd())
    #expect(log.events == [.openBiometricEnrollmentSettings])
    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
  }

  @Test("should put the old language back and say so when setting the new one fails")
  func restoresLanguageWhenSettingFails() async {
    // Given
    fixture.setLanguage.stub(.error(message: "unknown code"))
    let vm = await fixture.loadedViewModel()

    // When
    vm.onLanguageSelected("sr")
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.state.currentLanguage?.code == "en")
    #expect(fixture.errorHandler.errors.map(\.kind) == [.actionFailed])
  }

  // MARK: PIN step-up

  @Test("should ask for the PIN before it asks for the biometric prompt")
  func asksForThePinBeforeTheBiometricPrompt() async {
    // Given
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // When the switch is turned on
    vm!.onBiometricToggled(true)

    // Then the PIN is asked and no prompt is requested yet
    #expect(await PinStepUpTesting.wait(until: { vm!.stepUp.state != nil }))
    #expect(log.events.isEmpty)
    #expect(!vm!.isBiometricPromptPending)

    // When the PIN is typed
    await PinStepUpTesting.pass(vm!.stepUp)

    // Then the prompt is requested
    #expect(await log.waitFor(count: 1))
    #expect(vm!.isBiometricPromptPending)
    vm = nil
    #expect(await log.waitForEnd())
    #expect(log.events == [.requestBiometricAuthentication])
  }

  @Test("should request no biometric prompt when the PIN prompt is closed")
  func closedPinPromptRequestsNothing() async {
    // Given
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)
    vm!.onBiometricToggled(true)
    #expect(await PinStepUpTesting.wait(until: { vm!.stepUp.state != nil }))

    // When
    vm!.stepUp.dismiss()
    await advanceUntilIdle(vm!)
    vm = nil

    // Then
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
  }

  @Test("should turn biometrics off without asking for the PIN")
  func turningOffAsksForNoPin() async {
    // Given
    fixture.getUserProfile.stub(.success(SettingsFixture.user(biometricsEnabled: true)))
    fixture.setBiometricsEnabled.stub(.success)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onBiometricToggled(false)
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.stepUp.state == nil)
    #expect(fixture.setBiometricsEnabled.calls == [.init(enabled: false)])
  }

  @Test("should open the duress PIN screen from its row")
  func duressRowNavigates() async {
    // Given
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // When
    vm!.onDuressPinClicked()
    vm = nil

    // Then
    #expect(await log.waitForEnd())
    #expect(log.events == [.navigateToDuressPin])
  }

  @Test("should open the secret code screen from its row")
  func secretCodeRowNavigates() async {
    // Given
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // When
    vm!.onSecretCodeClicked()
    vm = nil

    // Then
    #expect(await log.waitForEnd())
    #expect(log.events == [.navigateToSecretCode])
  }

  @Test("the default timer of new chats opens its sheet, is stored when chosen and read back")
  func defaultTimerOfNewChats() async {
    let vm = await fixture.loadedViewModel()
    #expect(vm.state.newChatTimerSecs == 0)

    vm.onNewChatTimerClicked()
    #expect(vm.state.showNewChatTimerModal)
    vm.onNewChatTimerSelected(86_400)

    #expect(!vm.state.showNewChatTimerModal)
    #expect(vm.state.newChatTimerSecs == 86_400)
    #expect(fixture.newChatTimerStore.secs == 86_400)
  }
}
