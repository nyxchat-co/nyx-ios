import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// The rename in progress, kept apart from the view model so it outlives one: Android's
/// `SavedStateHandle` under the keys `settings_display_name_draft` and `settings_is_editing_name`.
///
/// Android keeps an in-flight rename across a recreation inside the process (a rotation, a theme
/// change), the one thing on this screen worth keeping across one; a process death loses it, as
/// the new process opens on the PIN with no saved state restored. iOS keeps its view models
/// through a rotation, and the composition root that builds a new `SettingsViewModel` passes the
/// one `SettingsSavedState` of the tab, so a rename survives that too. Nothing writes it to disk,
/// so a process death loses it here as well.
@MainActor
public final class SettingsSavedState {
  /// `settings_display_name_draft`: the draft, or nil while no rename is in progress.
  public var displayNameDraft: String?
  /// `settings_is_editing_name`: whether the editor is open, or nil while no rename is in
  /// progress.
  public var isEditingName: Bool?

  public init(displayNameDraft: String? = nil, isEditingName: Bool? = nil) {
    self.displayNameDraft = displayNameDraft
    self.isEditingName = isEditingName
  }
}

/// Drives the Settings tab.
///
/// Note which use cases this does not take. `SaveUserProfileUseCase`, `SetupPinUseCase` and
/// `EnableBiometricsUseCase` all write into the onboarding store, which exists only to carry
/// setup answers between onboarding screens; calling them here would appear to succeed and lose
/// the change at the next process death. Settings goes through the persisting equivalents
/// instead: `UpdateDisplayNameUseCase`, `SetBiometricsEnabledUseCase` and, for the PIN,
/// `ChangePinUseCase` on the change-PIN screen.
///
/// Android loads the screen in the view model's `init`. Here it loads when the screen first
/// appears (`onAppear()`) and building the view model does nothing: SwiftUI runs a screen's
/// initializer on every evaluation of its parent and keeps only the first `@State` value, so each
/// discarded view model would otherwise read the profile too.
///
/// What a handler changes before its job's first suspension it changes inside the call, before
/// the job is launched, as Android's `Dispatchers.Main.immediate` runs a job up to there at once:
/// a `Task` starts a main-actor turn later, which would leave the screen a turn behind the tap.
@MainActor
@Observable
public final class SettingsViewModel: BaseViewModel {
  public private(set) var state = SettingsUiState()

  private let getUserProfileUseCase: any NoParamsUseCase<GetUserProfileUseCase.Result>
  private let updateDisplayNameUseCase:
    any UseCase<UpdateDisplayNameUseCase.Params, UpdateDisplayNameUseCase.Result>
  private let getBiometricAvailabilityUseCase:
    any NoParamsUseCase<GetBiometricAvailabilityUseCase.Result>
  private let setBiometricsEnabledUseCase:
    any UseCase<SetBiometricsEnabledUseCase.Params, SetBiometricsEnabledUseCase.Result>
  private let biometricVault: any BiometricVault

  /// The PIN prompt that stands in front of turning biometrics on; the screen shows it.
  @ObservationIgnored public let stepUp: PinStepUpPrompt
  private let getAppLockTimeoutUseCase: any NoParamsSyncUseCase<AppLockTimeout>
  private let setAppLockTimeoutUseCase:
    any UseCase<SetAppLockTimeoutUseCase.Params, SetAppLockTimeoutUseCase.Result>
  private let getAvailableLanguagesUseCase: any NoParamsUseCase<GetAvailableLanguagesUseCase.Result>
  private let setLanguageUseCase: any UseCase<SetLanguageUseCase.Params, SetLanguageUseCase.Result>
  private let privacyLevel: @Sendable () -> PrivacyLevel
  private let getNotificationAccessUseCase: any NoParamsUseCase<NotificationAccess>
  private let getLinkPreviewEnabledUseCase: any NoParamsSyncUseCase<Bool>
  private let setLinkPreviewEnabledUseCase: any SyncUseCase<Bool, Void>
  private let getIncognitoKeyboardEnabledUseCase: any NoParamsSyncUseCase<Bool>
  private let setIncognitoKeyboardEnabledUseCase: any SyncUseCase<Bool, Void>
  private let getMediaQualityUseCase: any NoParamsSyncUseCase<MediaQuality>
  private let setMediaQualityUseCase: any SyncUseCase<MediaQuality, Void>
  private let hasSecureLockScreenUseCase: any NoParamsSyncUseCase<Bool>
  /// The interval of the presence check while it is on, read each time the screen appears.
  private let presenceInterval: @Sendable () -> PresenceInterval?
  /// The subscription of its section, read each time the screen appears.
  private let subscription: (any SubscriptionService)?
  private let doubleTapStore: DoubleTapStore
  private let newChatTimerStore: NewChatTimerStore
  private let messageTextSizeStore: MessageTextSizeStore
  private let screenSecurityStore: ScreenSecurityStore
  private let savedState: SettingsSavedState
  private let setProfilePicture: SetProfilePictureUseCase?
  private let makeAvatar: AvatarMaking
  private let pictureNotice: (any PictureNoticeRepository)?
  /// The picture that waits for the user's answer to the notice; never kept anywhere else.
  @ObservationIgnored private var pendingPicture: Data?
  /// A picked photo is being made into a picture.
  @ObservationIgnored private var isMakingPicture = false
  private let eventSource = ViewModelEvents<SettingsEvent>()

  /// Whether the screen has appeared, so the screen has started loading.
  @ObservationIgnored private var hasAppeared = false

  /// Whether a biometric prompt has been asked for and its outcome has not come back, so another
  /// tap on the switch raises no second prompt. Android has no such guard (see parity.md, Platform
  /// differences, Settings biometric prompt).
  @ObservationIgnored private(set) var isBiometricPromptPending = false

  /// `savedState` holds a rename in progress across view models; a new one by default.
  public init(
    getUserProfileUseCase: any NoParamsUseCase<GetUserProfileUseCase.Result>,
    updateDisplayNameUseCase: any UseCase<
      UpdateDisplayNameUseCase.Params, UpdateDisplayNameUseCase.Result
    >,
    getBiometricAvailabilityUseCase: any NoParamsUseCase<GetBiometricAvailabilityUseCase.Result>,
    setBiometricsEnabledUseCase: any UseCase<
      SetBiometricsEnabledUseCase.Params, SetBiometricsEnabledUseCase.Result
    >,
    biometricVault: any BiometricVault,
    getAppLockTimeoutUseCase: any NoParamsSyncUseCase<AppLockTimeout>,
    setAppLockTimeoutUseCase: any UseCase<
      SetAppLockTimeoutUseCase.Params, SetAppLockTimeoutUseCase.Result
    >,
    getAvailableLanguagesUseCase: any NoParamsUseCase<GetAvailableLanguagesUseCase.Result>,
    setLanguageUseCase: any UseCase<SetLanguageUseCase.Params, SetLanguageUseCase.Result>,
    privacyLevel: @escaping @Sendable () -> PrivacyLevel,
    getNotificationAccessUseCase: any NoParamsUseCase<NotificationAccess>,
    getLinkPreviewEnabledUseCase: any NoParamsSyncUseCase<Bool>,
    setLinkPreviewEnabledUseCase: any SyncUseCase<Bool, Void>,
    getIncognitoKeyboardEnabledUseCase: any NoParamsSyncUseCase<Bool>,
    setIncognitoKeyboardEnabledUseCase: any SyncUseCase<Bool, Void>,
    getMediaQualityUseCase: any NoParamsSyncUseCase<MediaQuality>,
    setMediaQualityUseCase: any SyncUseCase<MediaQuality, Void>,
    hasSecureLockScreenUseCase: any NoParamsSyncUseCase<Bool>,
    doubleTapStore: DoubleTapStore,
    newChatTimerStore: NewChatTimerStore,
    messageTextSizeStore: MessageTextSizeStore,
    screenSecurityStore: ScreenSecurityStore,
    pinStepUp: PinStepUp,
    presenceInterval: @escaping @Sendable () -> PresenceInterval? = { nil },
    subscription: (any SubscriptionService)? = nil,
    setProfilePicture: SetProfilePictureUseCase? = nil,
    makeAvatar: @escaping AvatarMaking = { _ in nil },
    pictureNotice: (any PictureNoticeRepository)? = nil,
    savedState: SettingsSavedState = SettingsSavedState(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getUserProfileUseCase = getUserProfileUseCase
    self.updateDisplayNameUseCase = updateDisplayNameUseCase
    self.getBiometricAvailabilityUseCase = getBiometricAvailabilityUseCase
    self.setBiometricsEnabledUseCase = setBiometricsEnabledUseCase
    self.biometricVault = biometricVault
    self.getAppLockTimeoutUseCase = getAppLockTimeoutUseCase
    self.setAppLockTimeoutUseCase = setAppLockTimeoutUseCase
    self.getAvailableLanguagesUseCase = getAvailableLanguagesUseCase
    self.setLanguageUseCase = setLanguageUseCase
    self.privacyLevel = privacyLevel
    self.getNotificationAccessUseCase = getNotificationAccessUseCase
    self.getLinkPreviewEnabledUseCase = getLinkPreviewEnabledUseCase
    self.setLinkPreviewEnabledUseCase = setLinkPreviewEnabledUseCase
    self.getIncognitoKeyboardEnabledUseCase = getIncognitoKeyboardEnabledUseCase
    self.setIncognitoKeyboardEnabledUseCase = setIncognitoKeyboardEnabledUseCase
    self.getMediaQualityUseCase = getMediaQualityUseCase
    self.setMediaQualityUseCase = setMediaQualityUseCase
    self.hasSecureLockScreenUseCase = hasSecureLockScreenUseCase
    self.doubleTapStore = doubleTapStore
    self.newChatTimerStore = newChatTimerStore
    self.messageTextSizeStore = messageTextSizeStore
    self.screenSecurityStore = screenSecurityStore
    self.stepUp = pinStepUp.prompt()
    self.presenceInterval = presenceInterval
    self.subscription = subscription
    self.setProfilePicture = setProfilePicture
    self.makeAvatar = makeAvatar
    self.pictureNotice = pictureNotice
    self.savedState = savedState
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot instructions. Each read subscribes anew; an event sent with no
  /// subscriber is dropped, as Android's shared flow drops it.
  public var events: AsyncStream<SettingsEvent> { eventSource.stream }

  /// The screen has appeared: loads it the first time, as Android's `init` does, and does nothing
  /// on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    load()
  }

  // MARK: Loading

  /// Reads every section. A read that fails is logged and shows the retry state.
  public func load() {
    state.isLoading = true
    state.loadFailed = false

    launchWithErrorHandling { [self] in
      do {
        try await readSections()
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        state.isLoading = false
        state.loadFailed = true
        throw error
      }
    }
  }

  private func readSections() async throws {
    guard case .success(let user) = try await getUserProfileUseCase() else {
      // No stored user means the encrypted profile could not be read. Settings has nothing
      // truthful to show, so this is the error path rather than an empty one.
      state.isLoading = false
      state.loadFailed = true
      return
    }

    let availability = try await getBiometricAvailabilityUseCase()
    let timeout = try getAppLockTimeoutUseCase()
    let languages: [Language] =
      switch try await getAvailableLanguagesUseCase() {
      case .success(let languages): languages
      case .error: []
      }
    let notificationAccess = try await getNotificationAccessUseCase()
    // Shown as the fetch behaves: a setting that cannot be read loads no page
    let linkPreviewEnabled = (try? getLinkPreviewEnabledUseCase()) ?? false
    // Shown as the composer behaves: a setting that cannot be read keeps the keyboards of other
    // apps out of the chats
    let incognitoKeyboardEnabled = (try? getIncognitoKeyboardEnabledUseCase()) ?? true
    // Shown as the preparer reads it: a level that cannot be read is the default one
    let mediaQuality = (try? getMediaQualityUseCase()) ?? .default

    let savedDraft = savedState.displayNameDraft
    let wasEditing = savedState.isEditingName ?? false

    state.isLoading = false
    state.loadFailed = false
    state.displayName = user.displayName
    state.avatarUrl = user.avatar
    state.pictureRef = user.pictureRef
    state.isEditingDisplayName = wasEditing
    state.displayNameDraft = savedDraft ?? user.displayName
    state.biometricAvailability = availability
    state.isBiometricEnabled = user.biometricsEnabled && availability == .available
    state.lockTimeout = timeout
    state.availableLanguages = languages
    state.currentLanguage = languages.first(where: \.isSelected)
    state.privacyLevel = privacyLevel()
    state.notificationsEnabled = notificationAccess.notificationsEnabled
    state.showFullScreenIntentOffer = notificationAccess.fullScreenIntentBlocked
    state.isLinkPreviewEnabled = linkPreviewEnabled
    state.isIncognitoKeyboardEnabled = incognitoKeyboardEnabled
    state.isScreenSecurityEnabled = screenSecurityStore.isEnabled
    state.mediaQuality = mediaQuality
    state.doubleTap = doubleTapStore.choice
    state.newChatTimerSecs = newChatTimerStore.secs
    state.messageTextSize = messageTextSizeStore.size
    state.hasSecureLockScreen = readsSecureLockScreen()
    state.presenceInterval = presenceInterval()
    refreshSubscription()
  }

  private func refreshSubscription() {
    launchWithErrorHandling { [self] in
      state.subscription = await subscription?.status()
    }
  }

  /// Whether the phone has a passcode; a state that cannot be read is no warning.
  private func readsSecureLockScreen() -> Bool {
    (try? hasSecureLockScreenUseCase()) ?? true
  }

  /// Reads again the parts of the screen the user can change outside the app.
  ///
  /// Called when the tab is back on screen: the user may have just come back from the system's
  /// settings, or changed their PIN on the change-PIN screen.
  ///
  /// It also lets go of a biometric prompt still marked as pending: the tab only resumes when it
  /// appears or the app comes back from the background, and the system ends a prompt as the app
  /// leaves the front, so an outcome still due then is one whose event never reached a screen.
  public func refreshSecurityState() {
    isBiometricPromptPending = false
    // The interval changes on its own screen, so the row reads it each time it appears
    state.presenceInterval = presenceInterval()
    // The level changes on its own screen, so the Privacy row reads it each time
    state.privacyLevel = privacyLevel()
    refreshSubscription()
    launchWithErrorHandling { [self] in
      let availability = try await getBiometricAvailabilityUseCase()
      let enabled: Bool =
        switch try await getUserProfileUseCase() {
        case .success(let user): user.biometricsEnabled
        case .noUser: false
        }
      let timeout = try getAppLockTimeoutUseCase()

      state.biometricAvailability = availability
      state.isBiometricEnabled = enabled && availability == .available
      state.lockTimeout = timeout
      // The user may have just set a passcode in the system's settings
      state.hasSecureLockScreen = readsSecureLockScreen()
      // Stale once the user is back: they either enrolled or they did not, and the availability
      // above now says which.
      state.enrollmentLaunchFailed = false
    }
  }

  // MARK: Profile

  /// A photo was picked and is being loaded: Save waits for it.
  public func onPictureLoading() { state.isSavingPicture = true }

  /// The photo that was picked could not be loaded, which is told while the editor is open.
  public func onPictureLoadFailed() {
    state.isSavingPicture = false
    state.pictureFailed = state.isEditingDisplayName
  }

  /// The picked photo's bytes: they are made into a picture, which waits for Save like the name
  /// does. The first one also waits for the notice to be accepted.
  public func onPictureChosen(_ photo: Data) {
    guard !isMakingPicture else { return }
    isMakingPicture = true
    state.isSavingPicture = true
    launchWithErrorHandling { [self] in
      defer {
        isMakingPicture = false
        state.isSavingPicture = false
      }
      guard let jpeg = await makeAvatar(photo) else {
        state.pictureFailed = true
        return
      }
      // The editor was left while the picture was being made
      guard state.isEditingDisplayName else { return }
      if (try? pictureNotice?.hasSeen()) == false {
        pendingPicture = jpeg
        state.showPictureNotice = true
        return
      }
      state.pictureDraft = .chosen(jpeg)
    }
  }

  /// The notice was accepted: it is not shown again.
  public func onPictureNoticeAccepted() {
    guard let jpeg = pendingPicture else { return }
    pendingPicture = nil
    state.showPictureNotice = false
    try? pictureNotice?.markSeen()
    state.pictureDraft = .chosen(jpeg)
  }

  public func onPictureFailedDismissed() { state.pictureFailed = false }

  public func onPictureNoticeDismissed() {
    pendingPicture = nil
    state.showPictureNotice = false
  }

  public func onPictureRemoved() {
    state.pictureDraft = state.pictureRef == nil ? nil : .removed
  }

  /// A picture that cannot be stored is told once the editor is gone; the name keeps.
  private func savePicture(_ draft: PictureDraft?) async {
    guard let draft else { return }
    let jpeg: Data? = if case .chosen(let data) = draft { data } else { nil }
    do {
      guard try await setProfilePicture?(jpeg) == true else {
        state.pictureFailed = true
        return
      }
      if case .success(let user) = try await getUserProfileUseCase() {
        state.pictureRef = user.pictureRef
      }
    } catch is CancellationError {
      return
    } catch {
      state.pictureFailed = true
    }
  }

  public func onEditDisplayNameClicked() {
    savedState.isEditingName = true
    savedState.displayNameDraft = state.displayName
    state.isEditingDisplayName = true
    state.displayNameDraft = state.displayName
    state.displayNameError = nil
    state.pictureDraft = nil
  }

  public func onDisplayNameDraftChanged(_ draft: String) {
    savedState.displayNameDraft = draft
    state.displayNameDraft = draft
    state.displayNameError = nil
  }

  public func onDisplayNameEditCancelled() {
    clearDraft()
    state.isEditingDisplayName = false
    state.displayNameDraft = state.displayName
    state.displayNameError = nil
    state.pictureDraft = nil
  }

  /// Saves the draft as it is typed: trimming is the use case's rule to own. The card shows the
  /// spinner from the tap on, so a second tap cannot start a second save.
  public func onDisplayNameSaveClicked() {
    let draft = state.displayNameDraft
    let picture = state.pictureDraft
    let sameName = !draft.isEmpty && KotlinText.trim(draft) == state.displayName
    // Nothing changed, so the editor closes with no update and no notice.
    if sameName && picture == nil {
      onDisplayNameEditCancelled()
      return
    }
    state.isSavingDisplayName = true
    state.displayNameError = nil

    launchWithErrorHandling { [self] in
      if sameName {
        defer { state.isSavingDisplayName = false }
        await savePicture(picture)
        onDisplayNameEditCancelled()
        return
      }
      switch try await updateDisplayNameUseCase(.init(displayName: draft)) {
      case .success:
        await savePicture(picture)
        clearDraft()
        let saved = KotlinText.trim(draft)
        state.isSavingDisplayName = false
        state.isEditingDisplayName = false
        state.displayName = saved
        state.displayNameDraft = saved
        state.displayNameError = nil
        state.pictureDraft = nil
        eventSource.send(.displayNameSaved)
      case .invalid(let reason):
        state.isSavingDisplayName = false
        state.displayNameError =
          switch reason {
          case .empty: .empty
          case .tooLong: .tooLong
          }
      case .error:
        state.isSavingDisplayName = false
        state.displayNameError = .saveFailed
      }
    }
  }

  private func clearDraft() {
    savedState.displayNameDraft = nil
    savedState.isEditingName = nil
  }

  // MARK: Security

  public func onChangePinClicked() {
    eventSource.send(.navigateToChangePin)
  }

  /// The row is the same whether a duress PIN is set or not, so `SettingsUiState` carries nothing
  /// about it.
  public func onDuressPinClicked() {
    eventSource.send(.navigateToDuressPin)
  }

  public func onSubscriptionClicked() {
    eventSource.send(.navigateToSubscription)
  }

  /// Reads the subscription again each time it may have changed, while the screen shows.
  public func followSubscription() async {
    guard let subscription else { return }
    for await _ in subscription.changes() { refreshSubscription() }
  }

  /// The App Store's own sheet may have ended or changed the plan, so the status is read after it.
  public func onManageSubscriptionClicked() {
    launchWithErrorHandling { [self] in
      await subscription?.manage()
      state.subscription = await subscription?.status()
    }
  }

  /// The App Store's own sheet for an offer code, and the status read after it, as after Manage.
  public func onRedeemStoreCodeClicked() {
    launchWithErrorHandling { [self] in
      await subscription?.redeemStoreCode()
      state.subscription = await subscription?.status()
    }
  }

  public func onRedeemCodeClicked() {
    state.showRedeemCodeSheet = true
  }

  public func onRedeemCodeSheetDismissed() {
    state.showRedeemCodeSheet = false
    refreshSubscription()
  }

  public func onPresenceClicked() {
    eventSource.send(.navigateToPresence)
  }

  /// The row is the same whether a secret code is set or not, or anything is hidden, so
  /// `SettingsUiState` carries nothing about it.
  public func onSecretCodeClicked() {
    eventSource.send(.navigateToSecretCode)
  }

  /// Handles a tap on the biometric switch.
  ///
  /// Turning it on needs a live biometric prompt, which only the screen can raise, so this sends
  /// an event and waits for `onBiometricAuthenticationSucceeded()`, which wraps the data keys in
  /// the biometric Keychain item (`BiometricVault.enrol()`). Turning it off needs no proof:
  /// dropping a convenience never weakens the PIN underneath it, and it clears the vault's
  /// biometric block (`BiometricVault.removeBlock()`). A block that cannot be cleared is only
  /// logged, and the preference goes off all the same, as Android's `RemoveBiometricBlockUseCase`
  /// swallows the failure ("Nothing to tell the user"): the login offers a block only while the
  /// preference is on, and the next enrolment replaces the one left behind.
  ///
  /// While a prompt is pending, from the event until its outcome comes back, a tap is ignored:
  /// the screen takes one event at a time, so a second request would raise a second prompt after
  /// the first.
  public func onBiometricToggled(_ enabled: Bool) {
    guard !isBiometricPromptPending else { return }
    state.biometricError = false
    state.enrollmentLaunchFailed = false

    if !enabled {
      launchWithErrorHandling { [self] in
        do {
          try await biometricVault.removeBlock()
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          log.warning("Biometric block not removed: \(errorTypeName(error))")
        }
        try await persistBiometrics(false)
      }
    } else if state.biometricAvailability == .notEnrolled {
      state.showBiometricEnrollmentPrompt = true
    } else if state.biometricAvailability == .available {
      // A face or fingerprint of anyone who is enrolled on the phone would open the vault from
      // here on, so the PIN is asked again first, however fresh the unlock is.
      stepUp.require { [weak self] in
        guard let self, !isBiometricPromptPending else { return }
        isBiometricPromptPending = true
        eventSource.send(.requestBiometricAuthentication)
      }
    }
    // `.unsupported`: the row is not drawn, so nothing can toggle it.
  }

  /// The user passed the system's biometric prompt: the data keys are wrapped in the biometric
  /// Keychain item, and only then may the preference be stored. A wrap that fails leaves the
  /// preference as it is, and the row says so.
  public func onBiometricAuthenticationSucceeded() {
    isBiometricPromptPending = false
    launchWithErrorHandling { [self] in
      do {
        try await biometricVault.enrol()
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        state.biometricError = true
        return
      }
      try await persistBiometrics(true)
    }
  }

  /// The prompt was cancelled: the stored preference stays as it is, and nothing is said.
  public func onBiometricAuthenticationCancelled() {
    isBiometricPromptPending = false
    state.biometricError = false
  }

  /// The prompt failed: the stored preference stays as it is, and the row says so.
  public func onBiometricAuthenticationFailed() {
    isBiometricPromptPending = false
    state.biometricError = true
  }

  public func onBiometricEnrollmentPromptDismissed() {
    state.showBiometricEnrollmentPrompt = false
  }

  public func onBiometricEnrollmentAccepted() {
    state.showBiometricEnrollmentPrompt = false
    state.enrollmentLaunchFailed = false
    eventSource.send(.openBiometricEnrollmentSettings)
  }

  /// The system's settings did not open.
  public func onBiometricEnrollmentLaunchFailed() {
    state.enrollmentLaunchFailed = true
  }

  private func persistBiometrics(_ enabled: Bool) async throws {
    switch try await setBiometricsEnabledUseCase(.init(enabled: enabled)) {
    case .success:
      state.isBiometricEnabled = enabled
      state.biometricError = false
    case .error:
      state.biometricError = true
    }
  }

  public func onLockTimeoutClicked() {
    state.showLockTimeoutModal = true
    state.lockTimeoutError = false
  }

  public func onLockTimeoutModalDismissed() {
    state.showLockTimeoutModal = false
  }

  /// Closes the sheet and shows the new timeout at once; the write is a preferences edit that
  /// cannot meaningfully fail, and a failure puts the old value back, so the row never claims a
  /// longer unlocked window than is stored.
  public func onLockTimeoutSelected(_ timeout: AppLockTimeout) {
    let previous = state.lockTimeout
    state.showLockTimeoutModal = false
    state.lockTimeout = timeout

    launchWithErrorHandling { [self] in
      switch try await setAppLockTimeoutUseCase(.init(timeout: timeout)) {
      case .success:
        state.lockTimeoutError = false
      case .error:
        state.lockTimeout = previous
        state.lockTimeoutError = true
      }
    }
  }

  // MARK: Privacy

  /// Turns on or off the loading of the pages the user links to, to build their previews. The
  /// switch moves at once; a write that fails puts it back. Previews that arrive show either way.
  public func onLinkPreviewToggled(_ enabled: Bool) {
    state.isLinkPreviewEnabled = enabled
    do {
      try setLinkPreviewEnabledUseCase(enabled)
    } catch {
      log.warning("Link preview setting not saved: \(errorTypeName(error))")
      state.isLinkPreviewEnabled = !enabled
    }
  }

  /// Turns the incognito keyboard of ordinary chats on or off: whether their composer refuses the
  /// keyboards of other apps and does not autocorrect, as a whistle's always does. The switch
  /// moves at once; a write that fails puts it back.
  public func onIncognitoKeyboardToggled(_ enabled: Bool) {
    state.isIncognitoKeyboardEnabled = enabled
    do {
      try setIncognitoKeyboardEnabledUseCase(enabled)
    } catch {
      log.warning("Incognito keyboard setting not saved: \(errorTypeName(error))")
      state.isIncognitoKeyboardEnabled = !enabled
    }
  }

  /// Turns screen security on or off: whether the app covers itself in the app switcher and while
  /// the screen is recorded or mirrored. The switch moves at once and the cover follows the store;
  /// a write that fails puts it back.
  public func onScreenSecurityToggled(_ enabled: Bool) {
    state.isScreenSecurityEnabled = enabled
    do {
      try screenSecurityStore.set(enabled)
    } catch {
      log.warning("Screen security setting not saved: \(errorTypeName(error))")
      state.isScreenSecurityEnabled = !enabled
    }
  }

  // MARK: Chats

  /// The user tapped the media quality row.
  public func onMediaQualityClicked() {
    state.showMediaQualityModal = true
  }

  public func onMediaQualityModalDismissed() {
    state.showMediaQualityModal = false
  }

  /// The user picked the level photos and videos are sent at. The row moves at once; each item
  /// prepared from now on reads it, one already encrypted keeps what it was prepared with. A write
  /// that fails puts the old level back, so the row never claims a finer level than is stored.
  public func onMediaQualitySelected(_ quality: MediaQuality) {
    let previous = state.mediaQuality
    state.showMediaQualityModal = false
    state.mediaQuality = quality
    do {
      try setMediaQualityUseCase(quality)
    } catch {
      log.warning("Media quality not saved: \(errorTypeName(error))")
      state.mediaQuality = previous
    }
  }

  /// The user tapped the double tap row.
  public func onDoubleTapClicked() {
    state.showDoubleTapModal = true
  }

  public func onDoubleTapModalDismissed() {
    state.showDoubleTapModal = false
  }

  /// The user picked what a double tap does and, for a reaction, with which emoji. The row moves at
  /// once; `closeModal` is false while a reaction is picked and its emoji is still to choose. A
  /// write that fails puts the old choice back.
  public func onDoubleTapSelected(_ choice: DoubleTapChoice, closeModal: Bool) {
    let previous = state.doubleTap
    state.showDoubleTapModal = !closeModal
    state.doubleTap = choice
    do {
      try doubleTapStore.set(choice)
    } catch {
      log.warning("Double tap choice not saved: \(errorTypeName(error))")
      state.doubleTap = previous
    }
  }

  /// The user tapped the default timer row.
  public func onNewChatTimerClicked() {
    state.showNewChatTimerModal = true
  }

  public func onNewChatTimerModalDismissed() {
    state.showNewChatTimerModal = false
  }

  /// The user picked the lifetime new chats start with. The row moves at once and the sheet
  /// closes; a write that fails puts the old choice back.
  public func onNewChatTimerSelected(_ secs: Int) {
    let previous = state.newChatTimerSecs
    state.showNewChatTimerModal = false
    state.newChatTimerSecs = secs
    do {
      try newChatTimerStore.set(secs)
    } catch {
      log.warning("Default chat timer not saved: \(errorTypeName(error))")
      state.newChatTimerSecs = previous
    }
  }

  /// The user tapped the message text size row.
  public func onMessageTextSizeClicked() {
    state.showMessageTextSizeModal = true
  }

  /// Done, a tap on the scrim and the escape gesture all end up here: the size was stored with
  /// each tap, so closing keeps it.
  public func onMessageTextSizeModalDismissed() {
    state.showMessageTextSizeModal = false
  }

  /// The user picked a message text size. It is stored at once and the sheet stays open, so the
  /// sample bubble shows it. A write that fails puts the old size back.
  public func onMessageTextSizeSelected(_ size: MessageTextSize) {
    let previous = state.messageTextSize
    state.messageTextSize = size
    do {
      try messageTextSizeStore.set(size)
    } catch {
      log.warning("Message text size not saved: \(errorTypeName(error))")
      state.messageTextSize = previous
    }
  }

  /// Reads again what the system lets the app show. Called when the tab is back on screen: the
  /// user may have just allowed notifications in the system's settings.
  public func refreshNotificationAccess() {
    launchWithErrorHandling { [self] in
      let access = try await getNotificationAccessUseCase()
      state.notificationsEnabled = access.notificationsEnabled
      state.showFullScreenIntentOffer = access.fullScreenIntentBlocked
      // Stale once the user is back: the rows above now say what changed.
      state.systemSettingsLaunchFailed = false
    }
  }

  public func onAllowNotificationsClicked() {
    state.systemSettingsLaunchFailed = false
    eventSource.send(.openNotificationSettings)
  }

  public func onAllowFullScreenIntentClicked() {
    state.systemSettingsLaunchFailed = false
    eventSource.send(.openFullScreenIntentSettings)
  }

  /// The system's settings did not open.
  public func onSystemSettingsLaunchFailed() {
    state.systemSettingsLaunchFailed = true
  }

  // MARK: Language

  public func onLanguageClicked() {
    state.showLanguageModal = true
  }

  public func onLanguageModalDismissed() {
    state.showLanguageModal = false
  }

  /// Applies a new app language, as `WelcomeViewModel.onLanguageSelected(_:)` does: the selection
  /// moves at once, so the tick moves on the same frame, then `SetLanguageUseCase` sets the app's
  /// language, which every screen reads its strings in. A language that was not set puts the tick
  /// back and says so.
  public func onLanguageSelected(_ languageCode: String) {
    let previous = state.availableLanguages
    let updated = state.availableLanguages.map { language in
      var marked = language
      marked.isSelected = KotlinText.equals(language.code, languageCode)
      return marked
    }
    state.showLanguageModal = false
    state.availableLanguages = updated
    state.currentLanguage = updated.first(where: \.isSelected)

    launchWithErrorHandling { [self] in
      if case .error = try await setLanguageUseCase(.init(languageCode: languageCode)) {
        log.warning("The language was not set")
        state.availableLanguages = previous
        state.currentLanguage = previous.first(where: \.isSelected)
        showBanner(
          .actionFailed(
            message: "Language change failed",
            messageKey: L10nKey.settingsLanguageChangeFailed.rawValue))
      }
    }
  }

  // MARK: Storage

  public func onStorageClicked() {
    eventSource.send(.navigateToStorage)
  }

  // MARK: About

  public func onTermsClicked() {
    eventSource.send(.navigateToTerms)
  }
}
