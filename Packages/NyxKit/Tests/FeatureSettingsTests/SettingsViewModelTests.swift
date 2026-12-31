import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureSettings

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsViewModelTests {
  let fixture = SettingsFixture()

  // MARK: Loading

  @Test("should populate every section when the profile loads")
  func populatesEverySection() async {
    // Given the default stubs

    // When
    let vm = await fixture.loadedViewModel()

    // Then
    let state = vm.state
    #expect(!state.isLoading)
    #expect(!state.loadFailed)
    #expect(state.displayName == SettingsFixture.name)
    #expect(state.lockTimeout == .oneMinute)
    #expect(state.currentLanguage == SettingsFixture.english)
    #expect(state.showBiometricRow)
  }

  @Test("should show the error path when there is no stored profile")
  func errorPathWithoutProfile() async {
    // Given the encrypted profile cannot be read
    fixture.getUserProfile.stub(.noUser)

    // When
    let vm = await fixture.loadedViewModel()

    // Then Settings has nothing truthful to render, so this is an error rather than empty
    let state = vm.state
    #expect(!state.isLoading)
    #expect(state.loadFailed)
    #expect(!state.hasContent)
  }

  // MARK: Display name

  @Test("should persist the trimmed display name and close the editor when saving succeeds")
  func persistsTrimmedName() async {
    // Given
    fixture.updateDisplayName.stub(.success)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onEditDisplayNameClicked()
    vm.onDisplayNameDraftChanged("  Renamed User  ")
    vm.onDisplayNameSaveClicked()
    await advanceUntilIdle(vm)

    // Then
    let state = vm.state
    #expect(state.displayName == "Renamed User")
    #expect(!state.isEditingDisplayName)
    #expect(!state.isSavingDisplayName)
    #expect(state.displayNameError == nil)
    // The raw draft goes to the use case; trimming is the use case's rule to own.
    #expect(fixture.updateDisplayName.calls == [.init(displayName: "  Renamed User  ")])
  }

  @Test("should emit DisplayNameSaved when the rename lands")
  func emitsDisplayNameSaved() async {
    // Given
    fixture.updateDisplayName.stub(.success)
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // When
    vm!.onEditDisplayNameClicked()
    vm!.onDisplayNameDraftChanged("Renamed User")
    vm!.onDisplayNameSaveClicked()
    await advanceUntilIdle(vm!)
    vm = nil

    // Then
    #expect(await log.waitForEnd())
    #expect(log.events == [.displayNameSaved])
  }

  @Test("a chosen picture waits for Save, and Cancel leaves the picture as it was")
  func pictureWaitsForSave() async {
    let outbox = FakeControlOutboxRepository()
    let vm = fixture.makeViewModel(
      setProfilePicture: SetProfilePictureUseCase(
        controlOutbox: outbox, flush: FlushControlOutboxUseCase(repository: outbox)))
    vm.onAppear()
    await advanceUntilIdle(vm)

    vm.onEditDisplayNameClicked()
    vm.onPictureChosen(Data([1]))
    await advanceUntilIdle(vm)
    #expect(vm.state.pictureDraft == .chosen(Data([1])))
    vm.onDisplayNameEditCancelled()
    #expect(vm.state.pictureDraft == nil)
    #expect(outbox.calls.isEmpty)

    vm.onEditDisplayNameClicked()
    vm.onPictureChosen(Data([2]))
    await advanceUntilIdle(vm)
    vm.onDisplayNameSaveClicked()
    await advanceUntilIdle(vm)

    #expect(outbox.calls.first == .setAvatar(Data([2])))
    #expect(!vm.state.isEditingDisplayName)
    #expect(fixture.updateDisplayName.calls.isEmpty)
  }

  @Test("a profile photo still loading holds Save, and one that cannot be loaded is told")
  func profilePhotoIsLoaded() async {
    let vm = fixture.makeViewModel()
    vm.onAppear()
    await advanceUntilIdle(vm)
    vm.onEditDisplayNameClicked()

    vm.onPictureLoading()
    #expect(vm.state.isSavingPicture)
    vm.onPictureLoadFailed()
    #expect(vm.state.pictureFailed && !vm.state.isSavingPicture)

    vm.onPictureLoading()
    vm.onPictureChosen(Data([1]))
    await advanceUntilIdle(vm)
    #expect(vm.state.pictureDraft == .chosen(Data([1])) && !vm.state.isSavingPicture)
  }

  @Test("should close the editor without saving when the trimmed name is unchanged")
  func unchangedNameClosesEditor() async {
    // Given
    let vm = await fixture.loadedViewModel()
    let current = vm.state.displayName

    // When
    vm.onEditDisplayNameClicked()
    vm.onDisplayNameDraftChanged("  \(current) ")
    vm.onDisplayNameSaveClicked()
    await advanceUntilIdle(vm)

    // Then
    #expect(!vm.state.isEditingDisplayName)
    #expect(!vm.state.isSavingDisplayName)
    #expect(fixture.updateDisplayName.calls.isEmpty)
  }

  @Test("should keep the editor open and surface the reason when the name is empty")
  func keepsEditorOpenWhenEmpty() async {
    // Given
    fixture.updateDisplayName.stub(.invalid(.empty))
    let vm = await fixture.loadedViewModel()

    // When
    vm.onEditDisplayNameClicked()
    vm.onDisplayNameDraftChanged("   ")
    vm.onDisplayNameSaveClicked()
    await advanceUntilIdle(vm)

    // Then the user stays in the editor with their text intact
    let state = vm.state
    #expect(state.isEditingDisplayName)
    #expect(state.displayNameError == .empty)
    #expect(state.displayName == SettingsFixture.name)
  }

  @Test("should report a save failure without dropping the draft")
  func reportsSaveFailure() async {
    // Given
    fixture.updateDisplayName.stub(.error(message: "disk full"))
    let vm = await fixture.loadedViewModel()

    // When
    vm.onEditDisplayNameClicked()
    vm.onDisplayNameDraftChanged("Renamed User")
    vm.onDisplayNameSaveClicked()
    await advanceUntilIdle(vm)

    // Then
    let state = vm.state
    #expect(state.displayNameError == .saveFailed)
    #expect(state.displayNameDraft == "Renamed User")
    #expect(state.isEditingDisplayName)
  }

  @Test("should restore an in-flight rename from SavedStateHandle after process death")
  func restoresInFlightRename() async {
    // Given the view model went mid-edit
    let savedState = SettingsSavedState(displayNameDraft: "Half typed", isEditingName: true)

    // When the screen is rebuilt
    let vm = await fixture.loadedViewModel(savedState: savedState)

    // Then the user finds their editor exactly where they left it
    let state = vm.state
    #expect(state.isEditingDisplayName)
    #expect(state.displayNameDraft == "Half typed")
  }

  // MARK: Lock timeout

  @Test("should persist the chosen lock timeout and close the sheet")
  func persistsLockTimeout() async {
    // Given
    fixture.setAppLockTimeout.stub(.success)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onLockTimeoutClicked()
    vm.onLockTimeoutSelected(.fifteenMinutes)
    await advanceUntilIdle(vm)

    // Then
    let state = vm.state
    #expect(state.lockTimeout == .fifteenMinutes)
    #expect(!state.showLockTimeoutModal)
    #expect(!state.lockTimeoutError)
    #expect(fixture.setAppLockTimeout.calls == [.init(timeout: .fifteenMinutes)])
  }

  @Test("should roll the displayed lock timeout back when the write fails")
  func rollsLockTimeoutBack() async {
    // Given the preferences write fails
    fixture.setAppLockTimeout.stub(.error(message: "nope"))
    let vm = await fixture.loadedViewModel()

    // When
    vm.onLockTimeoutSelected(.fifteenMinutes)
    await advanceUntilIdle(vm)

    // Then the row must not claim a longer unlocked window than is actually stored
    let state = vm.state
    #expect(state.lockTimeout == .oneMinute)
    #expect(state.lockTimeoutError)
  }

  // MARK: Biometrics

  @Test(
    "should ask for biometric authentication before enabling rather than writing straight away")
  func asksForAuthenticationBeforeEnabling() async {
    // Given hardware with an enrolled biometric
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // When
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    await advanceUntilIdle(vm!)
    let isBiometricEnabled = vm!.state.isBiometricEnabled
    vm = nil

    // Then the preference is untouched until the prompt is cleared
    #expect(await log.waitForEnd())
    #expect(log.events == [.requestBiometricAuthentication])
    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
    #expect(!isBiometricEnabled)
  }

  @Test("should persist biometrics once the prompt is cleared")
  func persistsBiometricsAfterPrompt() async {
    // Given
    fixture.setBiometricsEnabled.stub(.success)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm.stepUp)
    vm.onBiometricAuthenticationSucceeded()
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.state.isBiometricEnabled)
    #expect(fixture.setBiometricsEnabled.calls == [.init(enabled: true)])
    #expect(fixture.biometricVault.calls == [.enrol], "the key block is made before the flag")
  }

  @Test("should store no preference and show the error when the biometric key block fails")
  func enrolFailure() async {
    // Given
    fixture.biometricVault.stub { $0.enrol = { throw TestFailure("keychain") } }
    let vm = await fixture.loadedViewModel()

    // When
    vm.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm.stepUp)
    vm.onBiometricAuthenticationSucceeded()
    await advanceUntilIdle(vm)

    // Then - the switch does not claim to be on, and nothing is stored
    #expect(!vm.state.isBiometricEnabled)
    #expect(vm.state.biometricError)
    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
  }

  @Test("should remove the biometric key block before it stores the preference as off")
  func removesTheBlockWhenTurnedOff() async {
    // Given
    fixture.getUserProfile.stub(.success(SettingsFixture.user(biometricsEnabled: true)))
    fixture.setBiometricsEnabled.stub(.success)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onBiometricToggled(false)
    await advanceUntilIdle(vm)

    // Then
    #expect(fixture.biometricVault.calls == [.removeBlock])
    #expect(!vm.state.isBiometricEnabled)
    #expect(fixture.setBiometricsEnabled.calls == [.init(enabled: false)])
  }

  @Test("should turn biometrics off, as Android does, when the key block cannot be removed")
  func removalFailureStillTurnsBiometricsOff() async {
    // Given
    fixture.getUserProfile.stub(.success(SettingsFixture.user(biometricsEnabled: true)))
    fixture.setBiometricsEnabled.stub(.success)
    fixture.biometricVault.stub { $0.removeBlock = { throw TestFailure("keychain") } }
    let vm = await fixture.loadedViewModel()

    // When
    vm.onBiometricToggled(false)
    await advanceUntilIdle(vm)

    // Then - Android's `RemoveBiometricBlockUseCase` swallows the failure, and the preference goes
    // off: nothing is shown, and the failure is logged by its type
    #expect(!vm.state.isBiometricEnabled)
    #expect(fixture.setBiometricsEnabled.calls == [.init(enabled: false)])
    #expect(vm.error == nil)
    #expect(!vm.state.biometricError)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("should disable biometrics immediately without a prompt")
  func disablesWithoutPrompt() async {
    // Given biometrics are currently on
    fixture.getUserProfile.stub(.success(SettingsFixture.user(biometricsEnabled: true)))
    fixture.setBiometricsEnabled.stub(.success)
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    #expect(vm!.state.isBiometricEnabled)
    let log = SettingsEventLog(vm!)

    // When
    vm!.onBiometricToggled(false)
    await advanceUntilIdle(vm!)
    let isBiometricEnabled = vm!.state.isBiometricEnabled
    vm = nil

    // Then dropping a convenience never needs proof: no prompt is raised
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
    #expect(!isBiometricEnabled)
    #expect(fixture.setBiometricsEnabled.calls == [.init(enabled: false)])
  }

  @Test("should offer device enrolment instead of a prompt when nothing is enrolled")
  func offersEnrolment() async {
    // Given hardware is present but the user has no fingerprint or face registered
    fixture.getBiometricAvailability.stub(.notEnrolled)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onBiometricToggled(true)
    await advanceUntilIdle(vm)

    // Then
    let state = vm.state
    #expect(state.showBiometricEnrollmentPrompt)
    #expect(state.isAnyModalVisible)
    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
  }

  @Test("should leave the preference alone when the biometric prompt is cancelled")
  func leavesPreferenceOnCancel() async {
    // Given
    let vm = await fixture.loadedViewModel()

    // When the user backs out of the system prompt
    vm.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm.stepUp)
    vm.onBiometricAuthenticationCancelled()
    await advanceUntilIdle(vm)

    // Then nothing is written and no error is shown: cancelling is not a failure
    let state = vm.state
    #expect(!state.isBiometricEnabled)
    #expect(!state.biometricError)
    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
  }

  @Test("should surface an error when persisting the biometric preference fails")
  func surfacesPersistFailure() async {
    // Given
    fixture.setBiometricsEnabled.stub(.error(message: "keystore unavailable"))
    let vm = await fixture.loadedViewModel()

    // When
    vm.onBiometricAuthenticationSucceeded()
    await advanceUntilIdle(vm)

    // Then the switch must not claim to be on
    let state = vm.state
    #expect(!state.isBiometricEnabled)
    #expect(state.biometricError)
  }

  @Test("should not show biometrics as on when the device no longer supports it")
  func hidesUnsupportedBiometrics() async {
    // Given the user enabled biometrics before removing their enrolment
    fixture.getUserProfile.stub(.success(SettingsFixture.user(biometricsEnabled: true)))
    fixture.getBiometricAvailability.stub(.unsupported)

    // When
    let vm = await fixture.loadedViewModel()

    // Then the row is hidden and the switch does not lie about the current protection
    let state = vm.state
    #expect(!state.showBiometricRow)
    #expect(!state.isBiometricEnabled)
  }

  @Test("should report when no activity can handle the biometric enrolment intent")
  func reportsEnrolmentLaunchFailure() async {
    // Given a device with biometric hardware but nothing enrolled
    fixture.getBiometricAvailability.stub(.notEnrolled)
    let vm = await fixture.loadedViewModel()

    // When the user accepts the prompt but the system's settings do not open
    vm.onBiometricToggled(true)
    vm.onBiometricEnrollmentAccepted()
    vm.onBiometricEnrollmentLaunchFailed()
    await advanceUntilIdle(vm)

    // Then the row says so rather than leaving the user waiting for a screen that never opens
    #expect(vm.state.enrollmentLaunchFailed)
  }

  @Test("should clear the enrolment failure notice on resume")
  func clearsEnrolmentFailureOnResume() async {
    // Given the notice is showing
    fixture.getBiometricAvailability.stub(.notEnrolled)
    let vm = await fixture.loadedViewModel()
    vm.onBiometricEnrollmentLaunchFailed()
    await advanceUntilIdle(vm)
    #expect(vm.state.enrollmentLaunchFailed)

    // When the tab comes back to the front
    vm.refreshSecurityState()
    await advanceUntilIdle(vm)

    // Then the stale notice is gone: availability now says what actually happened
    #expect(!vm.state.enrollmentLaunchFailed)
  }

  // MARK: Language

  @Test("should apply a new language and move the selection")
  func appliesNewLanguage() async {
    // Given
    fixture.setLanguage.stub(.success)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onLanguageClicked()
    vm.onLanguageSelected("sr")
    await advanceUntilIdle(vm)

    // Then
    let state = vm.state
    #expect(!state.showLanguageModal)
    #expect(state.currentLanguage?.code == "sr")
    #expect(state.availableLanguages.filter { $0.code == "sr" }.map(\.isSelected) == [true])
    #expect(state.availableLanguages.filter { $0.code == "en" }.map(\.isSelected) == [false])
    #expect(fixture.setLanguage.calls == [.init(languageCode: "sr")])
  }

  // MARK: Navigation

  @Test("should emit navigation events for change PIN, storage and terms")
  func emitsNavigationEvents() async {
    // Given
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // When
    vm!.onChangePinClicked()
    #expect(await log.waitFor(count: 1))
    vm!.onStorageClicked()
    #expect(await log.waitFor(count: 2))
    vm!.onTermsClicked()
    #expect(await log.waitFor(count: 3))
    vm = nil

    // Then
    #expect(await log.waitForEnd())
    #expect(log.events == [.navigateToChangePin, .navigateToStorage, .navigateToTerms])
  }

  @Test("should re-read biometric availability and lock timeout on resume")
  func rereadsOnResume() async {
    // Given the user leaves for the system's settings and enrols a fingerprint
    fixture.getBiometricAvailability.stub(.notEnrolled)
    let vm = await fixture.loadedViewModel()
    #expect(vm.state.biometricAvailability == .notEnrolled)

    fixture.getBiometricAvailability.stub(.available)
    fixture.getAppLockTimeout.stub(.thirtySeconds)

    // When the tab comes back to the front
    vm.refreshSecurityState()
    await advanceUntilIdle(vm)

    // Then
    let state = vm.state
    #expect(state.biometricAvailability == .available)
    #expect(state.lockTimeout == .thirtySeconds)
  }

  @Test("should never route Settings writes through the onboarding scratch store")
  func routesWritesThroughPersistingUseCases() async {
    // Given a full pass over every persisting action on the screen
    fixture.updateDisplayName.stub(.success)
    fixture.setAppLockTimeout.stub(.success)
    fixture.setBiometricsEnabled.stub(.success)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onEditDisplayNameClicked()
    vm.onDisplayNameDraftChanged("Renamed")
    vm.onDisplayNameSaveClicked()
    vm.onLockTimeoutSelected(.fiveMinutes)
    vm.onBiometricAuthenticationSucceeded()
    await advanceUntilIdle(vm)

    // Then each one reached the repository-backed use case. This guards against reaching for
    // SaveUserProfileUseCase or EnableBiometricsUseCase, which write to the onboarding store and
    // vanish at the next process death: the view model cannot take them at all.
    #expect(fixture.updateDisplayName.calls.count == 1)
    #expect(fixture.setAppLockTimeout.calls.count == 1)
    #expect(fixture.setBiometricsEnabled.calls == [.init(enabled: true)])
  }

  // MARK: Privacy

  @Test("should say how to allow notifications when they are off")
  func saysHowToAllowNotifications() async {
    // Given
    fixture.getNotificationAccess.stub(
      NotificationAccess(notificationsEnabled: false, fullScreenIntentBlocked: false))
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // When
    vm!.onAllowNotificationsClicked()
    await advanceUntilIdle(vm!)
    let notificationsEnabled = vm!.state.notificationsEnabled
    vm = nil

    // Then
    #expect(!notificationsEnabled)
    #expect(await log.waitForEnd())
    #expect(log.events == [.openNotificationSettings])
  }

  @Test("should read notification access again when the screen resumes")
  func rereadsNotificationAccess() async {
    // Given notifications were off, and the user allowed them in the system's settings
    fixture.getNotificationAccess.stub(
      NotificationAccess(notificationsEnabled: false, fullScreenIntentBlocked: false))
    let vm = await fixture.loadedViewModel()
    fixture.getNotificationAccess.stub(
      NotificationAccess(notificationsEnabled: true, fullScreenIntentBlocked: false))

    // When
    vm.refreshNotificationAccess()
    await advanceUntilIdle(vm)

    // Then
    #expect(vm.state.notificationsEnabled)
  }

  @Test("should offer the full-screen setting when rings cannot take the full screen")
  func offersFullScreenSetting() async {
    // Given
    fixture.getNotificationAccess.stub(
      NotificationAccess(notificationsEnabled: true, fullScreenIntentBlocked: true))
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // When
    vm!.onAllowFullScreenIntentClicked()
    await advanceUntilIdle(vm!)
    let showFullScreenIntentOffer = vm!.state.showFullScreenIntentOffer
    vm = nil

    // Then
    #expect(showFullScreenIntentOffer)
    #expect(await log.waitForEnd())
    #expect(log.events == [.openFullScreenIntentSettings])
  }

  @Test("should say so when the Android settings screen does not open")
  func saysSoWhenSettingsDoNotOpen() async {
    // Given
    let vm = await fixture.loadedViewModel()

    // When
    vm.onSystemSettingsLaunchFailed()

    // Then
    #expect(vm.state.systemSettingsLaunchFailed)

    // And a fresh look at the screen clears it
    vm.refreshNotificationAccess()
    await advanceUntilIdle(vm)
    #expect(!vm.state.systemSettingsLaunchFailed)
  }
}
