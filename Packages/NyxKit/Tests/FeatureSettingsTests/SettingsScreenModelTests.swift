import Foundation
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import UIKit

@testable import FeatureSettings

/// What the Settings screen draws from a state: the render path, the rows of each section and the
/// texts they show, the branches of Android's `SettingsScreen` and its section composables.
@MainActor
struct SettingsScreenModelTests {
  private let loaded = SettingsUiState(
    isLoading: false,
    displayName: "Mark Anderson",
    biometricAvailability: .available
  )

  @Test("should take the loading path first, then the error path, then the content")
  func renderPaths() {
    #expect(SettingsRenderPath(SettingsUiState()) == .loading)
    #expect(SettingsRenderPath(SettingsUiState(isLoading: true, loadFailed: true)) == .loading)
    #expect(SettingsRenderPath(SettingsUiState(isLoading: false, loadFailed: true)) == .error)
    #expect(SettingsRenderPath(loaded) == .content)
  }

  @Test("should draw the biometric switch only on a device with the hardware")
  func securityRows() {
    var state = loaded
    #expect(
      SettingsSecurityRow.rows(for: state) == [
        .changePin, .duressPin, .presence, .secretCode, .biometric, .lockAfter,
      ])
    state.biometricAvailability = .notEnrolled
    #expect(
      SettingsSecurityRow.rows(for: state) == [
        .changePin, .duressPin, .presence, .secretCode, .biometric, .lockAfter,
      ])
    state.biometricAvailability = .unsupported
    #expect(
      SettingsSecurityRow.rows(for: state) == [
        .changePin, .duressPin, .presence, .secretCode, .lockAfter,
      ])
  }

  private func makeReminderViewModel(
    settings: InMemoryStorageSettings = InMemoryStorageSettings()
  ) -> BackupReminderViewModel {
    let clock = FixedClock(now: 5_000)
    return BackupReminderViewModel(
      getInterval: GetBackupReminderIntervalUseCase(settings: settings),
      startReminder: StartBackupReminderUseCase(settings: settings, clock: clock),
      setInterval: SetBackupReminderIntervalUseCase(
        settings: settings, clock: clock, scheduler: CountingScheduler()))
  }

  @Test("should list the backup, transfer and reminder rows with their copy, each opening its own")
  @MainActor
  func backupRows() {
    // Given the two screens the first rows open, and the reminder's view model for the last
    var opened: [String] = []
    let reminder = makeReminderViewModel()
    reminder.onAppear()
    let actions = SettingsActions(
      viewModel: SettingsFixture().makeViewModel(), backupReminder: reminder,
      onCreateBackup: { opened.append("backup") }, onTransfer: { opened.append("transfer") },
      onLinkedDevices: { opened.append("linked") })

    // Then the rows are in Android's order, with its copy
    #expect(SettingsBackupRow.allCases == [.createBackup, .transfer, .linkedDevices, .reminder])
    #expect(
      SettingsBackupRow.allCases.map(\.labelKey) == [
        .backupSettingsCreate, .backupSettingsTransfer, .linkedDevicesSettingsRow,
        .backupReminderLabel,
      ])
    #expect(
      SettingsBackupRow.allCases.map(\.descriptionKey) == [
        .backupSettingsCreateDescription, .backupSettingsTransferDescription,
        .linkedDevicesSettingsDescription, .backupReminderDescription,
      ])

    // When each row is tapped
    for row in SettingsBackupRow.allCases { actions.action(for: row)() }

    // Then the first three opened their screens, and the last opened the reminder's sheet
    #expect(opened == ["backup", "transfer", "linked"])
    #expect(reminder.state.isChoosing)
  }

  @Test("should name the reminder's intervals with Android's strings")
  func reminderCopy() {
    #expect(BackupReminderCopy.label(.off) == L10n.string(.backupReminderOff))
    #expect(BackupReminderCopy.label(.weekly) == L10n.string(.backupReminderWeekly))
    #expect(BackupReminderCopy.label(.monthly) == L10n.string(.backupReminderMonthly))
    #expect(
      Set(BackupReminderInterval.allCases.map(BackupReminderCopy.label)).count
        == BackupReminderInterval.allCases.count)
  }

  @Test("should hand the sheet's choices to the reminder's view model")
  @MainActor
  func reminderSheetActions() {
    let settings = InMemoryStorageSettings()
    let reminder = makeReminderViewModel(settings: settings)
    reminder.onAppear()
    let actions = SettingsActions(
      viewModel: SettingsFixture().makeViewModel(), backupReminder: reminder)

    actions.action(for: .reminder)()
    #expect(reminder.state.isChoosing)
    actions.onReminderDismiss()
    #expect(!reminder.state.isChoosing)
    actions.action(for: .reminder)()
    actions.onReminderSelect(.weekly)

    #expect(settings.reminderInterval == .weekly)
    #expect(!reminder.state.isChoosing)
  }

  @Test("should add the notification and full-screen rows only while the system stops them")
  func privacyRows() {
    let base: [SettingsPrivacyRow] = [
      .privacyLevel, .linkPreviews, .newChatTimer, .incognitoKeyboard,
      .screenSecurity,
    ]
    var state = loaded
    #expect(SettingsPrivacyRow.rows(for: state) == base)
    state.notificationsEnabled = false
    #expect(SettingsPrivacyRow.rows(for: state) == base + [.allowNotifications])
    state.showFullScreenIntentOffer = true
    #expect(
      SettingsPrivacyRow.rows(for: state) == base + [.allowNotifications, .allowFullScreen])
    state.notificationsEnabled = true
    #expect(SettingsPrivacyRow.rows(for: state) == base + [.allowFullScreen])
  }

  @Test("should say messages arrive only while Nyx is open under the privacy level at maximum only")
  func maximumLevelSaysWhenMessagesArrive() {
    var state = loaded
    let arrival = L10n.string(.settingsPrivacyMaximumArrival)
    for level in [PrivacyLevel.standard, .tor] {
      state.privacyLevel = level
      #expect(!SettingsCopy.privacyLevelSupportingText(state).contains(arrival))
    }
    state.privacyLevel = .maximum
    #expect(SettingsCopy.privacyLevelSupportingText(state).contains(arrival))
  }

  @Test("should show the passcode warning first in Security only while the phone has no passcode")
  func securityRowsWarnWithoutPasscode() {
    var state = loaded
    state.hasSecureLockScreen = false
    state.biometricAvailability = .unsupported
    #expect(
      SettingsSecurityRow.rows(for: state) == [
        .noScreenLock, .changePin, .duressPin, .presence, .secretCode, .lockAfter,
      ])

    state.hasSecureLockScreen = true
    #expect(
      SettingsSecurityRow.rows(for: state) == [
        .changePin, .duressPin, .presence, .secretCode, .lockAfter,
      ])
  }

  @Test("should say on or off on the incognito keyboard row")
  func incognitoKeyboardStateDescription() {
    var state = loaded
    state.isIncognitoKeyboardEnabled = true
    #expect(
      SettingsCopy.incognitoKeyboardStateDescription(state)
        == L10n.string(.settingsPrivacyIncognitoKeyboardStateOn))
    state.isIncognitoKeyboardEnabled = false
    #expect(
      SettingsCopy.incognitoKeyboardStateDescription(state)
        == L10n.string(.settingsPrivacyIncognitoKeyboardStateOff))
  }

  @Test("should wire the media quality row and sheet to the view model")
  func mediaQualityIsWired() async {
    let fixture = SettingsFixture()
    let vm = await fixture.loadedViewModel()
    let actions = SettingsActions(viewModel: vm, backupReminder: makeReminderViewModel())

    actions.onMediaQualityClick()
    #expect(vm.state.showMediaQualityModal)
    #expect(SettingsStateView.isBlurredBehind(vm.state))
    actions.onMediaQualityDismiss()
    #expect(!vm.state.showMediaQualityModal)
    actions.onMediaQualityClick()
    actions.onMediaQualitySelect(.hd)

    #expect(vm.state.mediaQuality == .hd)
    #expect(!vm.state.showMediaQualityModal)
    #expect(fixture.setMediaQuality.calls == [.hd])
  }

  @Test("should wire the double tap row and sheet to the view model, closing except on React")
  func doubleTapIsWired() async {
    let fixture = SettingsFixture()
    let vm = await fixture.loadedViewModel()
    let actions = SettingsActions(viewModel: vm, backupReminder: makeReminderViewModel())
    #expect(vm.state.doubleTap == .default)
    #expect(vm.state.doubleTap.valueText == L10n.string(.settingsDoubleTapReactValue, "❤️"))

    actions.onDoubleTapClick()
    #expect(vm.state.showDoubleTapModal)
    #expect(SettingsStateView.isBlurredBehind(vm.state))
    actions.onDoubleTapSelect(DoubleTapChoice(kind: .react, emoji: "👍"), false)
    #expect(vm.state.showDoubleTapModal)
    actions.onDoubleTapSelect(DoubleTapChoice(kind: .edit), true)

    #expect(!vm.state.showDoubleTapModal)
    #expect(vm.state.doubleTap.kind == .edit)
    #expect(fixture.doubleTapStore.choice == DoubleTapChoice(kind: .edit))
  }

  @Test("should keep the message text size sheet open while a size is picked, and store it")
  func messageTextSizeIsWired() async {
    let fixture = SettingsFixture()
    let vm = await fixture.loadedViewModel()
    let actions = SettingsActions(viewModel: vm, backupReminder: makeReminderViewModel())
    #expect(vm.state.messageTextSize == .normal)

    actions.onMessageTextSizeClick()
    #expect(vm.state.showMessageTextSizeModal)
    #expect(SettingsStateView.isBlurredBehind(vm.state))
    actions.onMessageTextSizeSelect(.extraLarge)

    #expect(vm.state.showMessageTextSizeModal)
    #expect(vm.state.messageTextSize == .extraLarge)
    #expect(fixture.messageTextSizeStore.size == .extraLarge)

    actions.onMessageTextSizeDismiss()
    #expect(!vm.state.showMessageTextSizeModal)
    #expect(vm.state.messageTextSize == .extraLarge)
  }

  @Test("should name each media quality level by its own label, Standard first")
  func mediaQualityLabels() {
    #expect(MediaQuality.allCases.map(\.label) == ["Standard", "HD"])
    #expect(MediaQuality.standard.labelKey == .settingsMediaQualityStandard)
    #expect(MediaQuality.hd.labelKey == .settingsMediaQualityHd)
  }

  @Test("should wire the incognito keyboard switch to the view model")
  func incognitoSwitchIsWired() async {
    let fixture = SettingsFixture()
    let vm = await fixture.loadedViewModel()
    let reminder = makeReminderViewModel()
    let actions = SettingsActions(viewModel: vm, backupReminder: reminder)

    actions.onIncognitoKeyboardToggle(true)

    #expect(vm.state.isIncognitoKeyboardEnabled)
    #expect(fixture.setIncognitoKeyboardEnabled.calls == [true])
  }

  @Test("should say on or off on the link preview row")
  func linkPreviewStateDescription() {
    var state = loaded
    state.isLinkPreviewEnabled = true
    #expect(
      SettingsCopy.linkPreviewStateDescription(state)
        == L10n.string(.settingsPrivacyLinkPreviewsStateOn))
    state.isLinkPreviewEnabled = false
    #expect(
      SettingsCopy.linkPreviewStateDescription(state)
        == L10n.string(.settingsPrivacyLinkPreviewsStateOff))
  }

  @Test("should say a failed settings launch first, then a failed prompt, on the biometric row")
  func biometricSupportingText() {
    var state = loaded
    #expect(
      SettingsCopy.biometricSupportingText(state)
        == DeviceBiometry.currentText(
          named: .settingsSecurityBiometricDescriptionDevice,
          generic: .settingsSecurityBiometricDescription))
    state.biometricError = true
    #expect(
      SettingsCopy.biometricSupportingText(state) == L10n.string(.settingsSecurityBiometricError))
    state.enrollmentLaunchFailed = true
    #expect(
      SettingsCopy.biometricSupportingText(state) == L10n.string(.errorUnableToOpenSettings))
  }

  @Test("should say the switches' state in words")
  func stateDescriptions() {
    var state = loaded
    #expect(
      SettingsCopy.biometricStateDescription(state)
        == L10n.string(.settingsSecurityBiometricStateOff))
    state.isBiometricEnabled = true
    #expect(
      SettingsCopy.biometricStateDescription(state)
        == L10n.string(.settingsSecurityBiometricStateOn))
  }

  @Test("should say a failed lock timeout write on its row")
  func lockAfterSupportingText() {
    var state = loaded
    #expect(
      SettingsCopy.lockAfterSupportingText(state)
        == L10n.string(.settingsSecurityLockAfterDescription))
    state.lockTimeoutError = true
    #expect(SettingsCopy.lockAfterSupportingText(state) == L10n.string(.settingsLockTimeoutError))
  }

  @Test("should say a failed settings launch on the notification and full-screen rows")
  func systemSettingsSupportingText() {
    var state = loaded
    #expect(
      SettingsCopy.allowNotificationsSupportingText(state)
        == L10n.string(.settingsPrivacyAllowNotificationsDescription))
    #expect(
      SettingsCopy.allowFullScreenSupportingText(state)
        == L10n.string(.settingsPrivacyAllowFullScreenDescription))
    state.systemSettingsLaunchFailed = true
    #expect(
      SettingsCopy.allowNotificationsSupportingText(state)
        == L10n.string(.errorUnableToOpenSettings))
    #expect(
      SettingsCopy.allowFullScreenSupportingText(state) == L10n.string(.errorUnableToOpenSettings))
  }

  @Test("should give each rejected rename its own message")
  func displayNameErrorMessages() {
    #expect(SettingsCopy.message(for: .empty) == L10n.string(.settingsProfileErrorEmpty))
    #expect(SettingsCopy.message(for: .tooLong) == L10n.string(.settingsProfileErrorTooLong))
    #expect(SettingsCopy.message(for: .saveFailed) == L10n.string(.settingsProfileErrorFailed))
  }

  @Test("should show the version as name and build number, an odd build number as 0")
  func versionText() {
    #expect(
      SettingsAppVersion.text(info: [
        "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "45",
      ]) == L10n.string(.settingsAboutVersionValue, "1.2.3", Int64(45)))
    #expect(
      SettingsAppVersion.text(info: [
        "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "45.1",
      ]) == L10n.string(.settingsAboutVersionValue, "1.2.3", Int64(0)))
    #expect(
      SettingsAppVersion.text(info: nil) == L10n.string(.settingsAboutVersionValue, "", Int64(0)))
  }
}

/// The port of nyx-android's `SettingsModalHazeTest`: the blur behind every modal the Settings tab
/// raises, read as the state flag the screen blurs its content by, where Android reads the areas
/// the modals register on the screen's `HazeState`.
@MainActor
struct SettingsModalHazeTests {
  private let loaded = SettingsUiState(
    isLoading: false,
    displayName: "Mark Anderson",
    biometricAvailability: .available
  )

  @Test("should blur behind the language modal, and drop the blur when it closes")
  func blursBehindLanguageModal() {
    var state = loaded
    #expect(!SettingsStateView.isBlurredBehind(state))

    state.showLanguageModal = true
    #expect(SettingsStateView.isBlurredBehind(state))

    state.showLanguageModal = false
    #expect(!SettingsStateView.isBlurredBehind(state))
  }

  @Test("should blur behind the lock timeout modal")
  func blursBehindLockTimeoutModal() {
    var state = loaded
    state.showLockTimeoutModal = true

    #expect(SettingsStateView.isBlurredBehind(state))
  }

  @Test("should blur behind the reminder's sheet")
  func blursBehindReminderSheet() {
    let choosing = BackupReminderUiState(interval: .monthly, isChoosing: true)

    #expect(SettingsStateView.isBlurredBehind(loaded, reminder: choosing))
    #expect(
      !SettingsStateView.isBlurredBehind(
        loaded, reminder: BackupReminderUiState(interval: .monthly)))
  }

  @Test("should blur behind the biometric enrolment prompt")
  func blursBehindEnrolmentPrompt() {
    var state = loaded
    state.showBiometricEnrollmentPrompt = true

    #expect(SettingsStateView.isBlurredBehind(state))
  }
}

/// The parts of the Settings components that are not drawing: the lock timeout sheet's rows, the
/// switch's colours, and the line box Compose gives text.
@MainActor
struct SettingsComponentModelTests {
  @Test("should label each lock timeout rung with its own string")
  func lockTimeoutLabels() {
    #expect(AppLockTimeout.thirtySeconds.labelKey == .settingsLockTimeout30Seconds)
    #expect(AppLockTimeout.oneMinute.labelKey == .settingsLockTimeout1Minute)
    #expect(AppLockTimeout.fiveMinutes.labelKey == .settingsLockTimeout5Minutes)
    #expect(AppLockTimeout.fifteenMinutes.labelKey == .settingsLockTimeout15Minutes)
    #expect(AppLockTimeout.oneMinute.label == L10n.string(.settingsLockTimeout1Minute))
    #expect(Set(AppLockTimeout.allCases.map(\.labelKey)).count == AppLockTimeout.allCases.count)
  }

  @Test("should give the current timeout the selected trait, and the others their state in words")
  func lockTimeoutRowSemantics() {
    #expect(LockTimeoutItem.accessibilityTraits(isSelected: true) == [.isButton, .isSelected])
    #expect(LockTimeoutItem.accessibilityTraits(isSelected: false) == [.isButton])
    #expect(LockTimeoutItem.accessibilityValue(isSelected: true).isEmpty)
    #expect(
      LockTimeoutItem.accessibilityValue(isSelected: false)
        == L10n.string(.settingsLockTimeoutNotSelected))
  }

  @Test("should draw the switch in the row's colours: white with a dark thumb on, soft off")
  func switchColors() {
    let scheme = NyxTheme.dark.colorScheme
    let colors = SettingsToggleRow.switchColors(scheme)

    // On is white with a dark thumb and a white outline, not the accent.
    #expect(colors.thumb(enabled: true, checked: true) == NyxColor(argb: 0xFF09_0C10))
    #expect(colors.track(enabled: true, checked: true) == NyxColor(argb: 0xFFFF_FFFF))
    #expect(colors.border(enabled: true, checked: true) == NyxColor(argb: 0xFFFF_FFFF))
    #expect(colors.track(enabled: true, checked: true) != scheme.primary)
    #expect(colors.thumb(enabled: true, checked: false) == scheme.onSurface.copy(alpha: 0.75))
    #expect(colors.track(enabled: true, checked: false) == scheme.onSurface.copy(alpha: 0.05))
    #expect(colors.border(enabled: true, checked: false) == scheme.onSurface.copy(alpha: 0.15))
  }

  @Test("should keep Android's alphas")
  func alphas() {
    #expect(SettingsDefaults.surfaceAlpha == 0.05)
    #expect(SettingsDefaults.borderAlpha == 0.15)
    #expect(SettingsDefaults.fieldAlpha == 0.08)
    #expect(SettingsDefaults.dividerAlpha == 0.08)
    #expect(SettingsDefaults.labelAlpha == 1)
    #expect(SettingsDefaults.supportingAlpha == 0.6)
    #expect(SettingsDefaults.secondaryAlpha == 0.75)
    #expect(SettingsDefaults.placeholderAlpha == 0.4)
    #expect(SettingsDefaults.chevronAlpha == 0.35)
    #expect(SettingsDefaults.disabledAlpha == 0.38)
  }

  @Test("should pad a text by half of what its line adds to the font's, and never by less than 0")
  func halfLeading() {
    #expect(SettingsLineBox.halfLeading(lineHeight: 24, fontLineHeight: 19) == 2.5)
    #expect(SettingsLineBox.halfLeading(lineHeight: 20, fontLineHeight: 20) == 0)
    #expect(SettingsLineBox.halfLeading(lineHeight: 16, fontLineHeight: 19) == 0)
  }
}

/// When the Settings tab reads the security state and the notification access again: Android's
/// `repeatOnLifecycle(RESUMED)`.
struct SettingsResumeTrackerTests {
  /// Feeds `steps` to a tracker that has just appeared: each a scene phase, or nil for the tab
  /// leaving the screen. Returns whether each phase resumed the tab.
  private func resumes(after steps: [ScenePhase?]) -> [Bool] {
    var tracker = SettingsResumeTracker()
    _ = tracker.appeared()
    var results: [Bool] = []
    for step in steps {
      if let phase = step {
        results.append(tracker.scenePhaseChanged(to: phase))
      } else {
        tracker.disappeared()
      }
    }
    return results
  }

  @Test("should resume each time the tab appears")
  func resumesOnAppear() {
    var tracker = SettingsResumeTracker()
    let first = tracker.appeared()
    tracker.disappeared()
    let second = tracker.appeared()

    #expect(first && second)
  }

  @Test("should resume when the app comes back from the background while the tab is on screen")
  func resumesFromBackground() {
    // Once only: a second active phase without a trip to the background does not resume it.
    #expect(
      resumes(after: [.inactive, .background, .inactive, .active, .active])
        == [false, false, false, true, false])
  }

  @Test("should not resume when the scene was only inactive, as around a Face ID prompt")
  func ignoresInactive() {
    #expect(resumes(after: [.inactive, .active]) == [false, false])
  }

  @Test("should not resume from the background while another tab is on screen")
  func ignoresWhenOffScreen() {
    #expect(resumes(after: [nil, .background, .active]) == [false, false])
  }
}

/// How a biometric prompt raised from Settings ends for the view model:
/// `rememberSettingsBiometricPrompt`'s callback.
struct SettingsPromptResultTests {
  @Test("should count a success, a cancellation and every other end apart")
  func outcomes() {
    #expect(SettingsPromptResult(.succeeded) == .succeeded)
    #expect(SettingsPromptResult(.error(message: "Cancel", isCancellation: true)) == .cancelled)
    #expect(SettingsPromptResult(.error(message: "Lockout", isCancellation: false)) == .failed)
    #expect(SettingsPromptResult(.failed) == .failed)
    #expect(SettingsPromptResult(.startFailed) == .failed)
  }
}

/// What the Settings screen does with each event: the `events.collect` of Android's screen.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsEventRouterTests {
  private let fixture = SettingsFixture()

  /// The URLs the router asked to open, and which of them open.
  @MainActor
  private final class Opener {
    var opened: [String] = []
    var opens: Set<String> = []

    func open(_ url: URL) -> Bool {
      opened.append(url.absoluteString)
      return opens.contains(url.absoluteString)
    }
  }

  private final class Calls {
    var changePin = 0
    var duressPin = 0
    var presence = 0
    var secretCode = 0
    var storage = 0
    var terms = 0
    var namesSaved = 0
  }

  private func router(
    device: FakeBiometricsDevice = FakeBiometricsDevice(), opener: Opener = Opener(),
    calls: Calls = Calls()
  ) -> SettingsEventRouter {
    var router = SettingsEventRouter(
      device: device,
      openURL: { opener.open($0) },
      onChangePin: { calls.changePin += 1 },
      onDuressPin: { calls.duressPin += 1 },
      onSecretCode: { calls.secretCode += 1 },
      onStorage: { calls.storage += 1 },
      onTerms: { calls.terms += 1 }
    )
    router.onNameSaved = { calls.namesSaved += 1 }
    router.onPresence = { calls.presence += 1 }
    return router
  }

  @Test("should open the change PIN, duress PIN, secret code, storage and terms")
  func navigates() async {
    let calls = Calls()
    let router = router(calls: calls)
    let vm = await fixture.loadedViewModel()

    await router.handle(.navigateToChangePin, viewModel: vm)
    await router.handle(.navigateToDuressPin, viewModel: vm)
    await router.handle(.navigateToPresence, viewModel: vm)
    await router.handle(.navigateToSecretCode, viewModel: vm)
    await router.handle(.navigateToStorage, viewModel: vm)
    await router.handle(.navigateToTerms, viewModel: vm)

    #expect(calls.changePin == 1)
    #expect(calls.duressPin == 1)
    #expect(calls.presence == 1)
    #expect(calls.secretCode == 1)
    #expect(calls.storage == 1)
    #expect(calls.terms == 1)
  }

  @Test("should raise the prompt with the onboarding copy and store biometrics once it passes")
  func promptSucceeds() async {
    let device = FakeBiometricsDevice(outcome: .succeeded)
    let vm = await fixture.loadedViewModel()

    await router(device: device).handle(.requestBiometricAuthentication, viewModel: vm)
    await advanceUntilIdle(vm)

    #expect(
      device.prompts == [
        DeviceBiometry.currentText(
          named: .biometricsPromptReasonDevice, generic: .biometricsPromptSubtitle)
      ])
    #expect(device.cancelTitles == [L10n.string(.biometricsPromptCancel)])
    #expect(fixture.setBiometricsEnabled.calls == [.init(enabled: true)])
    #expect(vm.state.isBiometricEnabled)
  }

  @Test("should leave the preference alone and say nothing when the prompt is cancelled")
  func promptCancelled() async {
    let device = FakeBiometricsDevice(outcome: .error(message: "Cancel", isCancellation: true))
    let vm = await fixture.loadedViewModel()

    await router(device: device).handle(.requestBiometricAuthentication, viewModel: vm)
    await advanceUntilIdle(vm)

    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
    #expect(!vm.state.biometricError)
  }

  @Test("should say so on the row when the prompt fails")
  func promptFails() async {
    let device = FakeBiometricsDevice(outcome: .failed)
    let vm = await fixture.loadedViewModel()

    await router(device: device).handle(.requestBiometricAuthentication, viewModel: vm)
    await advanceUntilIdle(vm)

    #expect(fixture.setBiometricsEnabled.calls.isEmpty)
    #expect(vm.state.biometricError)
  }

  @Test(
    "should take no second tap on the switch until the screen hands back the prompt's outcome",
    arguments: [
      BiometricPromptOutcome.succeeded, .error(message: "Cancel", isCancellation: true), .failed,
    ])
  func promptGuardEndsWithOutcome(outcome: BiometricPromptOutcome) async {
    let device = FakeBiometricsDevice(outcome: outcome)
    var vm: SettingsViewModel? = await fixture.loadedViewModel()
    let log = SettingsEventLog(vm!)

    // A tap, and a second one before the screen raises the prompt
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    #expect(await log.waitFor(count: 1))
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)

    // The screen raises the prompt and hands its outcome back; then a tap asks again
    await router(device: device).handle(.requestBiometricAuthentication, viewModel: vm!)
    vm!.onBiometricToggled(true)
    await PinStepUpTesting.pass(vm!.stepUp)
    #expect(await log.waitFor(count: 2))
    await advanceUntilIdle(vm!)
    vm = nil

    #expect(await log.waitForEnd())
    #expect(log.events == [.requestBiometricAuthentication, .requestBiometricAuthentication])
    #expect(device.prompts.count == 1)
  }

  @Test("should open the biometric settings, and say so when they do not open")
  func enrollmentSettings() async {
    let opens = FakeBiometricsDevice(opensSettings: true)
    let vm = await fixture.loadedViewModel()
    await router(device: opens).handle(.openBiometricEnrollmentSettings, viewModel: vm)
    #expect(opens.settingsOpened == 1)
    #expect(!vm.state.enrollmentLaunchFailed)

    let fails = FakeBiometricsDevice(opensSettings: false)
    await router(device: fails).handle(.openBiometricEnrollmentSettings, viewModel: vm)
    #expect(fails.settingsOpened == 1)
    #expect(vm.state.enrollmentLaunchFailed)
  }

  @Test("should tell the user when a rename lands")
  func tellsRename() async {
    let calls = Calls()
    let vm = await fixture.loadedViewModel()

    await router(calls: calls).handle(.displayNameSaved, viewModel: vm)

    #expect(calls.namesSaved == 1)
  }

  @Test("should open the app's notification settings first")
  func opensNotificationSettings() async {
    let opener = Opener()
    opener.opens = [UIApplication.openNotificationSettingsURLString]
    let vm = await fixture.loadedViewModel()

    await router(opener: opener).handle(.openNotificationSettings, viewModel: vm)

    #expect(opener.opened == [UIApplication.openNotificationSettingsURLString])
    #expect(!vm.state.systemSettingsLaunchFailed)
  }

  @Test("should fall back to the app's settings page, and say so when neither opens")
  func notificationSettingsFallBack() async {
    let opener = Opener()
    opener.opens = [UIApplication.openSettingsURLString]
    let vm = await fixture.loadedViewModel()

    await router(opener: opener).handle(.openNotificationSettings, viewModel: vm)
    #expect(
      opener.opened == [
        UIApplication.openNotificationSettingsURLString, UIApplication.openSettingsURLString,
      ])
    #expect(!vm.state.systemSettingsLaunchFailed)

    opener.opens = []
    await router(opener: opener).handle(.openNotificationSettings, viewModel: vm)
    #expect(vm.state.systemSettingsLaunchFailed)
  }

  @Test("should open the app's settings page for the full-screen call row")
  func opensFullScreenIntentSettings() async {
    let opener = Opener()
    let vm = await fixture.loadedViewModel()

    await router(opener: opener).handle(.openFullScreenIntentSettings, viewModel: vm)

    #expect(opener.opened == [UIApplication.openSettingsURLString])
    #expect(vm.state.systemSettingsLaunchFailed)
  }
}
