import FeatureAttachmentViewer
import FeatureBackup
import FeatureChat
import FeatureChats
import FeatureGroups
import FeatureLock
import FeatureOnboarding
import FeatureSettings
import FeatureWhistles
import Foundation
import NyxAttachments
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxFoundation

/// The view models of the screens on the back stack, each built over the container the first
/// time its entry asks for it and kept as long as the entry (`ScreenStore`): what `hiltViewModel()`
/// does for each `NavBackStackEntry`.
///
/// The onboarding and lock screens take the container's key-free members only. The screens past
/// the PIN reach the session: a request for one gives nil while the session is not open
/// (`AppShell.isSessionOpen`, which the PIN opens and the lock closes), and the screen draws again
/// once it is.
extension AppShell {
  var app: AppContainer { container }

  /// The `T` of `entry`, made by `make` the first time it is asked for.
  func screen<T: AnyObject>(_ entry: BackStackEntry, _ make: () -> T) -> T {
    router.screens.object(T.self, for: entry.id, make: make)
  }

  /// The `T` of `entry` over the session, or nil while the session is not open. It never opens
  /// the database itself: a view's body asks for it on the main actor.
  func sessionScreen<T: AnyObject>(_ entry: BackStackEntry, _ make: (SessionContainer) -> T) -> T? {
    // Read as the body draws, so the screen draws again once the session opens
    guard isSessionOpen else { return nil }
    let session = app.session()
    return screen(entry) { make(session) }
  }

  // MARK: - Onboarding and the lock

  /// The restore part of Welcome: its own view model, as Android's `WelcomeScreen` has two.
  func welcomeRestoreViewModel(_ entry: BackStackEntry) -> WelcomeRestoreViewModel {
    screen(entry) {
      WelcomeRestoreViewModel(
        getStartDestinationUseCase: GetStartDestinationUseCase(
          userRepository: app.userRepository, pinProtector: app.keyVault,
          joinMarker: app.joinMarker),
        flow: app.restoreFlowStore, erasedNotice: app.erasedNoticeStore,
        globalErrorHandler: app.errorHandler)
    }
  }

  /// Where the PIN leads on: the profile steps, or the restore the user chose on Welcome.
  func postPinRouteViewModel() -> PostPinRouteViewModel {
    PostPinRouteViewModel(flow: app.restoreFlowStore)
  }

  func privacyLevelSetupViewModel() -> PrivacyLevelSetupViewModel {
    PrivacyLevelSetupViewModel(choose: app.chooseInitialPrivacyLevel, flow: app.restoreFlowStore)
  }

  func appearanceViewModel() -> AppearanceViewModel {
    AppearanceViewModel(store: app.themeModeStore)
  }

  func welcomeViewModel(_ entry: BackStackEntry) -> WelcomeViewModel {
    screen(entry) {
      WelcomeViewModel(
        getStartDestinationUseCase: GetStartDestinationUseCase(
          userRepository: app.userRepository, pinProtector: app.keyVault,
          joinMarker: app.joinMarker),
        getAvailableLanguagesUseCase: GetAvailableLanguagesUseCase(
          languageRepository: app.languageRepository),
        setLanguageUseCase: SetLanguageUseCase(languageRepository: app.languageRepository),
        flow: app.restoreFlowStore,
        globalErrorHandler: app.errorHandler)
    }
  }

  func pinSetupViewModel(_ entry: BackStackEntry) -> PinSetupViewModel {
    screen(entry) {
      PinSetupViewModel(
        setupPinUseCase: SetupPinUseCase(
          onboardingRepository: app.onboardingRepository, pinProtector: app.keyVault),
        recoverInterruptedRestore: app.recoverInterruptedRestore,
        globalErrorHandler: app.errorHandler)
    }
  }

  func biometricsViewModel(_ entry: BackStackEntry) -> BiometricsViewModel {
    screen(entry) {
      BiometricsViewModel(
        enableBiometricsUseCase: EnableBiometricsUseCase(
          onboardingRepository: app.onboardingRepository),
        biometricVault: app.biometricVault,
        globalErrorHandler: app.errorHandler)
    }
  }

  func aboutYouViewModel(_ entry: BackStackEntry) -> AboutYouViewModel {
    screen(entry) {
      AboutYouViewModel(
        saveUserProfileUseCase: SaveUserProfileUseCase(
          onboardingRepository: app.onboardingRepository),
        completeOnboardingUseCase: CompleteOnboardingUseCase(
          onboardingRepository: app.onboardingRepository, userRepository: app.userRepository),
        authStateManager: app.authenticationStateManager,
        hasSecureLockScreenUseCase: HasSecureLockScreenUseCase(
          deviceLockState: app.deviceLockState),
        makeAvatar: { photo in await Task.detached { AvatarMaker().avatar(of: photo) }.value },
        // Resolved when called, after setup: the session's database is not open before it
        setProfilePicture: { [app] jpeg in
          try await SetProfilePictureUseCase(
            controlOutbox: app.session().controlOutboxRepository,
            flush: app.session().flushControlOutboxUseCase)(jpeg)
        },
        pictureNotice: app.pictureNoticeRepository,
        globalErrorHandler: app.errorHandler)
    }
  }

  func logInViewModel(_ entry: BackStackEntry) -> LogInViewModel {
    screen(entry) { makeLogInViewModel(isOverCall: false) }
  }

  /// The login view model of the call's PIN step: the same checks as the lock screen, over the
  /// call screen instead of in place of it.
  func callPinViewModel() -> LogInViewModel {
    makeLogInViewModel(
      isOverCall: true,
      onUnlocked: { [app] in
        app.navigationHandler.send(ScreenNavigation.loginSucceeded)
      })
  }

  private func makeLogInViewModel(
    isOverCall: Bool, onUnlocked: @escaping @MainActor () -> Void = {}
  ) -> LogInViewModel {
    LogInViewModel(
      getLockScreenProfileUseCase: GetLockScreenProfileUseCase(userRepository: app.userRepository),
      validatePinUseCase: ValidatePinUseCase(securityRepository: app.securityRepository),
      getPinAttemptInfoUseCase: GetPinAttemptInfoUseCase(
        securityRepository: app.securityRepository),
      clearExpiredLockoutUseCase: ClearExpiredLockoutUseCase(
        securityRepository: app.securityRepository),
      setBiometricsEnabledUseCase: SetBiometricsEnabledUseCase(
        securityRepository: app.securityRepository),
      biometricVault: app.biometricVault,
      authStateManager: app.authenticationStateManager,
      recoverInterruptedRestore: app.recoverInterruptedRestore,
      repairSetupFlag: RepairSetupFlagUseCase(userRepository: app.userRepository),
      isJoinPending: { [app] in await app.isJoinPending() },
      pads: app.loginPads, isOverCall: isOverCall,
      globalErrorHandler: app.errorHandler,
      onUnlocked: onUnlocked)
  }

  func changePinViewModel(_ entry: BackStackEntry) -> ChangePinViewModel {
    screen(entry) {
      ChangePinViewModel(
        validatePinUseCase: ValidatePinUseCase(securityRepository: app.securityRepository),
        changePinUseCase: ChangePinUseCase(securityRepository: app.securityRepository),
        globalErrorHandler: app.errorHandler)
    }
  }

  func duressPinViewModel(_ entry: BackStackEntry) -> DuressPinViewModel {
    screen(entry) {
      DuressPinViewModel(
        pinStepUp: pinStepUp,
        getDuressPinStatus: GetDuressPinStatusUseCase(securityRepository: app.securityRepository),
        setDuressPin: SetDuressPinUseCase(securityRepository: app.securityRepository),
        clearDuressPin: ClearDuressPinUseCase(securityRepository: app.securityRepository),
        globalErrorHandler: app.errorHandler)
    }
  }

  func subscriptionViewModel(
    _ entry: BackStackEntry, reason: PaywallReason? = nil
  ) -> SubscriptionViewModel {
    screen(entry) {
      let offer = SetupOffer(
        preferences: app.autoDownloadPreferences, subscription: app.subscription)
      return SubscriptionViewModel(
        service: app.subscription, reason: reason ?? app.paywallRequests.take(),
        offerSeen: { offer.markSeen() }, storeMissed: { offer.markMissed() },
        globalErrorHandler: app.errorHandler)
    }
  }

  func redeemCodeViewModel(_ entry: BackStackEntry) -> RedeemCodeViewModel {
    screen(entry) {
      RedeemCodeViewModel(
        service: app.subscription, takesActivation: app.platform.payCodeEntry,
        globalErrorHandler: app.errorHandler)
    }
  }

  func familyCodesViewModel(_ entry: BackStackEntry) -> FamilyCodesViewModel {
    screen(entry) {
      FamilyCodesViewModel(service: app.familyCodes, globalErrorHandler: app.errorHandler)
    }
  }

  func presenceCheckViewModel(_ entry: BackStackEntry) -> PresenceCheckViewModel {
    screen(entry) {
      PresenceCheckViewModel(
        presenceCheck: app.presenceCheck, pinStepUp: pinStepUp,
        notificationsEnabled: {
          [
            access = GetNotificationAccessUseCase(
              repository: app.notificationAccessRepository)
          ] in
          // A state that cannot be read shows no warning
          (try? await access())?.notificationsEnabled ?? true
        },
        globalErrorHandler: app.errorHandler)
    }
  }

  func deleteAccountViewModel(_ entry: BackStackEntry) -> DeleteAccountViewModel {
    screen(entry) {
      DeleteAccountViewModel(
        deleteAccount: { [app] in app.session().deleteAccountUseCase }, pinStepUp: pinStepUp,
        globalErrorHandler: app.errorHandler)
    }
  }

  /// The PIN re-entry that stands in front of a backup, a transfer, biometrics and the duress PIN
  /// screen: every one of them checks the PIN with the login's `ValidatePinUseCase`.
  var pinStepUp: PinStepUp {
    PinStepUp(validatePin: ValidatePinUseCase(securityRepository: app.securityRepository))
  }

  // MARK: - The main screen and its tabs

  func mainViewModel(_ entry: BackStackEntry) -> MainViewModel? {
    sessionScreen(entry) { session in
      MainViewModel(
        observeUnreadCount: ObserveUnreadCountUseCase(messageRepository: session.messageRepository),
        clearIncomingNotifications: ClearIncomingNotificationsUseCase(
          clearer: app.incomingNotifier))
    }
  }

  func chatsViewModel(_ entry: BackStackEntry) -> ChatsViewModel? {
    sessionScreen(entry) { session in
      ChatsViewModel(
        getUserProfileUseCase: GetUserProfileUseCase(userRepository: app.userRepository),
        getConversationsUseCase: GetConversationsUseCase(
          messageRepository: session.messageRepository),
        filterConversationsUseCase: FilterConversationsUseCase(),
        searchConversationsUseCase: SearchConversationsUseCase(
          filterConversationsUseCase: FilterConversationsUseCase()),
        getRecentContactsUseCase: GetRecentContactsUseCase(
          recentContactsRepository: session.recentContactsRepository),
        searchPeopleUseCase: SearchPeopleUseCase(
          recentContactsRepository: session.recentContactsRepository),
        searchMessagesUseCase: SearchMessagesUseCase(
          messageRepository: session.messageRepository, groupRepository: session.groupRepository),
        matchHiddenCodeUseCase: MatchHiddenCodeUseCase(
          hiddenCodes: session.hiddenCodeRepository),
        openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: session.messageRepository),
        hiddenReveal: app.hiddenReveal,
        selection: selection(session),
        getConversationForContactUseCase: GetConversationForContactUseCase(
          messageRepository: session.messageRepository),
        getLeftGroupMemberNamesUseCase: GetLeftGroupMemberNamesUseCase(
          groupRepository: session.groupRepository),
        getGroupsWeWereRemovedFromUseCase: GetGroupsWeWereRemovedFromUseCase(
          groupRepository: session.groupRepository),
        observeMailboxChats: ObserveMailboxConversationsUseCase(
          directory: session.mailboxRepository),
        observeMoveProgress: ObserveMailboxMigrationUseCase(directory: session.mailboxRepository),
        observePrivacyLevel: ObservePrivacyLevelUseCase(repository: app.mediatorRouteRepository),
        owedHistory: app.owedHistory,
        globalErrorHandler: app.errorHandler)
    }
  }

  func lowSpaceBannerViewModel(_ entry: BackStackEntry) -> LowSpaceBannerViewModel? {
    sessionScreen(entry) { session in
      LowSpaceBannerViewModel(
        getBanner: GetLowSpaceBannerUseCase(
          space: app.freeSpace, settings: app.storageSettings,
          repository: session.storageRepository, clock: app.systemClock),
        dismissBanner: DismissLowSpaceBannerUseCase(
          settings: app.storageSettings, clock: app.systemClock),
        globalErrorHandler: app.errorHandler)
    }
  }

  func subscriptionBannerViewModel(_ entry: BackStackEntry) -> SubscriptionBannerViewModel? {
    sessionScreen(entry) { _ in
      SubscriptionBannerViewModel(
        status: { [subscription = app.subscription] in await subscription.status() },
        globalErrorHandler: app.errorHandler)
    }
  }

  func plansBackBannerViewModel(_ entry: BackStackEntry) -> PlansBackBannerViewModel? {
    sessionScreen(entry) { _ in
      let offer = SetupOffer(
        preferences: app.autoDownloadPreferences, subscription: app.subscription)
      return PlansBackBannerViewModel(
        isMissed: { offer.isMissed }, clearMissed: { offer.clearMissed() },
        status: { [subscription = app.subscription] in await subscription.status() },
        offers: { [subscription = app.subscription] in await subscription.offers() },
        globalErrorHandler: app.errorHandler)
    }
  }

  func updateBannerViewModel(_ entry: BackStackEntry) -> UpdateBannerViewModel? {
    sessionScreen(entry) { _ in
      UpdateBannerViewModel(
        observeSoftUpdate: { [unowned app] in app.webSocketRepository.observeSoftUpdate() },
        runningBuild: AppContainer.appVersionCode(),
        storeURL: AppConstants.Update.appStoreURL,
        openURL: Self.openInSystem,
        dismissals: app.storageSettings,
        observeUpdateRequired: { [unowned app] in app.webSocketRepository.observeUpdateRequired() },
        globalErrorHandler: app.errorHandler)
    }
  }

  /// Held by the signed-in shell, which starts it: the daily storage work.
  func storageWorkViewModel(_ entry: BackStackEntry) -> StorageWorkViewModel? {
    sessionScreen(entry) { _ in
      StorageWorkViewModel(
        startStorageWork: app.startStorageWorkUseCase,
        runMessageExpiry: app.runMessageExpiryUseCase,
        runScheduledSend: app.runScheduledSendUseCase,
        runNoteReminders: app.runNoteRemindersUseCase, globalErrorHandler: app.errorHandler)
    }
  }

  func storageViewModel(_ entry: BackStackEntry) -> StorageViewModel? {
    sessionScreen(entry) { session in
      StorageViewModel(
        getUsage: GetStorageUsageUseCase(repository: session.storageRepository),
        deleteOldMedia: DeleteOldMediaUseCase(
          repository: session.storageRepository, clock: app.systemClock),
        getAutoDelete: GetAutoDeletePeriodUseCase(settings: app.storageSettings),
        setAutoDelete: SetAutoDeletePeriodUseCase(
          settings: app.storageSettings, scheduler: app.storageWorkScheduler),
        runAutoDelete: RunAutoDeleteUseCase(
          settings: app.storageSettings, repository: session.storageRepository,
          clock: app.systemClock),
        globalErrorHandler: app.errorHandler)
    }
  }

  func torSettingsViewModel(_ entry: BackStackEntry) -> TorSettingsViewModel {
    screen(entry) {
      let repository = app.torRepository
      return TorSettingsViewModel(
        observeState: ObserveTorStateUseCase(repository: repository),
        observeRoute: ObserveTorRouteUseCase(repository: repository),
        getBridges: GetTorBridgesUseCase(repository: repository),
        applyBridges: ApplyTorBridgesUseCase(repository: repository),
        startTor: StartTorUseCase(repository: repository),
        releaseTor: ReleaseTorUseCase(repository: repository),
        resetTor: ResetTorUseCase(repository: repository),
        observePrivacyLevel: ObservePrivacyLevelUseCase(repository: app.mediatorRouteRepository),
        isTorForAllAvailable: IsTorForAllAvailableUseCase(repository: app.mediatorRouteRepository),
        setPrivacyLevel: app.setPrivacyLevel,
        relink: app.session().relinkAtMaximum,
        pinStepUp: pinStepUp,
        anonymity: Anonymity(
          progress: ObserveMailboxMigrationUseCase(directory: app.session().mailboxRepository)),
        globalErrorHandler: app.errorHandler)
    }
  }

  /// The Advanced screen works on the view model of the privacy level screen under it.
  func torAdvancedViewModel(_ entry: BackStackEntry) -> TorSettingsViewModel? {
    guard let entries = router.stack?.entries, let index = entries.firstIndex(of: entry),
      index > 0, entries[index - 1].destination == .torSettings
    else { return nil }
    return torSettingsViewModel(entries[index - 1])
  }

  func storageChatViewModel(_ entry: BackStackEntry, conversationId: String)
    -> StorageChatViewModel?
  {
    sessionScreen(entry) { session in
      StorageChatViewModel(
        conversationId: conversationId,
        getChatUsage: GetChatStorageUsageUseCase(repository: session.storageRepository),
        deleteOldMedia: DeleteOldMediaUseCase(
          repository: session.storageRepository, clock: app.systemClock),
        clearChat: ClearChatOnThisPhoneUseCase(repository: session.storageRepository),
        globalErrorHandler: app.errorHandler)
    }
  }

  func whistlesViewModel(_ entry: BackStackEntry) -> WhistlesViewModel? {
    sessionScreen(entry) { session in
      WhistlesViewModel(
        getConversationsUseCase: GetConversationsUseCase(
          messageRepository: session.messageRepository),
        openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: session.messageRepository),
        selection: selection(session),
        globalErrorHandler: app.errorHandler)
    }
  }

  /// The hidden chats, which the secret code in the chat-list search opens.
  func hiddenChatsViewModel(_ entry: BackStackEntry) -> HiddenChatsViewModel? {
    sessionScreen(entry) { session in
      HiddenChatsViewModel(
        getHiddenConversations: GetHiddenConversationsUseCase(
          messageRepository: session.messageRepository),
        hiddenReveal: app.hiddenReveal,
        selection: selection(session, inHiddenList: true),
        globalErrorHandler: app.errorHandler)
    }
  }

  /// The archived chats, or the archived whistles when `whistles`.
  func archivedChatsViewModel(_ entry: BackStackEntry, whistles: Bool) -> ArchivedChatsViewModel? {
    sessionScreen(entry) { session in
      ArchivedChatsViewModel(
        listing: whistles ? .whistles : .chats,
        getConversationsUseCase: GetConversationsUseCase(
          messageRepository: session.messageRepository),
        selection: selection(session),
        globalErrorHandler: app.errorHandler)
    }
  }

  /// Settings, Security, Secret code: the code is tagged under the keys the open session holds.
  func hiddenCodeViewModel(_ entry: BackStackEntry) -> HiddenCodeViewModel? {
    sessionScreen(entry) { session in
      HiddenCodeViewModel(
        pinStepUp: pinStepUp,
        isHiddenCodeSet: IsHiddenCodeSetUseCase(hiddenCodes: session.hiddenCodeRepository),
        setHiddenCode: SetHiddenCodeUseCase(hiddenCodes: session.hiddenCodeRepository),
        removeHiddenCode: RemoveHiddenCodeUseCase(hiddenCodes: session.hiddenCodeRepository),
        globalErrorHandler: app.errorHandler)
    }
  }

  func callsViewModel(_ entry: BackStackEntry) -> CallsViewModel {
    screen(entry) { CallsViewModel(calls: app.callsService, globalErrorHandler: app.errorHandler) }
  }

  /// The calls with `conversationId`, over the session's conversations and the app's call log.
  func callInfoViewModel(_ entry: BackStackEntry, conversationId: String) -> CallInfoViewModel? {
    sessionScreen(entry) { session in
      CallInfoViewModel(
        conversationId: conversationId,
        calls: app.callsService,
        getConversation: GetConversationByIdUseCase(messageRepository: session.messageRepository),
        setBlocked: SetConversationBlockedUseCase(
          messageRepository: session.messageRepository,
          owePeerProfile: session.owePeerProfileUseCase),
        globalErrorHandler: app.errorHandler)
    }
  }

  func settingsViewModel(_ entry: BackStackEntry) -> SettingsViewModel {
    screen(entry) {
      SettingsViewModel(
        getUserProfileUseCase: GetUserProfileUseCase(userRepository: app.userRepository),
        updateDisplayNameUseCase: UpdateDisplayNameUseCase(
          controlOutbox: app.session().controlOutboxRepository,
          flush: app.session().flushControlOutboxUseCase),
        getBiometricAvailabilityUseCase: GetBiometricAvailabilityUseCase(
          biometricsRepository: app.biometricsRepository),
        setBiometricsEnabledUseCase: SetBiometricsEnabledUseCase(
          securityRepository: app.securityRepository),
        biometricVault: app.biometricVault,
        getAppLockTimeoutUseCase: GetAppLockTimeoutUseCase(
          securityRepository: app.securityRepository),
        setAppLockTimeoutUseCase: SetAppLockTimeoutUseCase(
          securityRepository: app.securityRepository),
        getAvailableLanguagesUseCase: GetAvailableLanguagesUseCase(
          languageRepository: app.languageRepository),
        setLanguageUseCase: SetLanguageUseCase(languageRepository: app.languageRepository),
        privacyLevel: { [routes = app.mediatorRouteRepository] in routes.privacyLevel },
        getNotificationAccessUseCase: GetNotificationAccessUseCase(
          repository: app.notificationAccessRepository),
        getLinkPreviewEnabledUseCase: GetLinkPreviewEnabledUseCase(
          repository: app.linkPreviewSettingRepository),
        setLinkPreviewEnabledUseCase: SetLinkPreviewEnabledUseCase(
          repository: app.linkPreviewSettingRepository),
        getIncognitoKeyboardEnabledUseCase: GetIncognitoKeyboardEnabledUseCase(
          repository: app.incognitoKeyboardSettingRepository),
        setIncognitoKeyboardEnabledUseCase: SetIncognitoKeyboardEnabledUseCase(
          repository: app.incognitoKeyboardSettingRepository),
        getMediaQualityUseCase: GetMediaQualityUseCase(repository: app.mediaQualityRepository),
        setMediaQualityUseCase: SetMediaQualityUseCase(repository: app.mediaQualityRepository),
        hasSecureLockScreenUseCase: HasSecureLockScreenUseCase(
          deviceLockState: app.deviceLockState),
        doubleTapStore: app.doubleTapStore,
        newChatTimerStore: app.newChatTimerStore,
        messageTextSizeStore: app.messageTextSizeStore,
        screenSecurityStore: app.screenSecurityStore,
        pinStepUp: pinStepUp,
        presenceInterval: { [presence = app.presenceCheck] in presence.status()?.interval },
        subscription: app.subscription,
        setProfilePicture: SetProfilePictureUseCase(
          controlOutbox: app.session().controlOutboxRepository,
          flush: app.session().flushControlOutboxUseCase),
        makeAvatar: { photo in await Task.detached { AvatarMaker().avatar(of: photo) }.value },
        pictureNotice: app.pictureNoticeRepository,
        // The HOME entry's, as Android's SavedStateHandle is: clearing the stack to the login
        // drops it with the entry, so a rename draft does not outlive a lock or a logout.
        savedState: screen(entry) { SettingsSavedState() },
        globalErrorHandler: app.errorHandler)
    }
  }

  /// Settings, About, Send diagnostics.
  func diagnosticsViewModel(_ entry: BackStackEntry) -> DiagnosticsViewModel {
    screen(entry) { DiagnosticsViewModel(repository: app.diagnosticsRepository) }
  }

  /// The "Remind me to back up" row of Settings, with its own view model as Android's has.
  func backupReminderViewModel(_ entry: BackStackEntry) -> BackupReminderViewModel {
    screen(entry) {
      BackupReminderViewModel(
        getInterval: GetBackupReminderIntervalUseCase(settings: app.storageSettings),
        startReminder: StartBackupReminderUseCase(
          settings: app.storageSettings, clock: app.systemClock),
        setInterval: SetBackupReminderIntervalUseCase(
          settings: app.storageSettings, clock: app.systemClock,
          scheduler: app.storageWorkScheduler),
        globalErrorHandler: app.errorHandler)
    }
  }

  /// The multi-select of a list of conversations: its deletes, whistle closes, bulk writes and
  /// secret code checks run over the session, and its PIN step-up is the app's.
  func selection(_ session: SessionContainer, inHiddenList: Bool = false)
    -> ConversationSelection
  {
    let closeWhistle = CloseWhistleUseCase(whistleRepository: session.whistleRepository)
    return ConversationSelection(
      inHiddenList: inHiddenList,
      deleteConversation: deleteConversation(session),
      closeWhistle: { await closeWhistle(conversationId: $0) },
      change: ChangeConversationsUseCase(messageRepository: session.messageRepository),
      askSuccessor: AskSuccessorUseCase(groupRepository: session.groupRepository),
      isHiddenCodeSet: IsHiddenCodeSetUseCase(hiddenCodes: session.hiddenCodeRepository),
      setHiddenCode: SetHiddenCodeUseCase(hiddenCodes: session.hiddenCodeRepository),
      matchHiddenCode: MatchHiddenCodeUseCase(hiddenCodes: session.hiddenCodeRepository),
      stepUp: pinStepUp.prompt(),
      notReady: { [setups = session.chatSetups] in setups.observeNotReady() },
      errorHandler: container.errorHandler, spread: session.spreadChats)
  }

  func deleteConversation(_ session: SessionContainer) -> DeleteConversationUseCase {
    DeleteConversationUseCase(
      messageRepository: session.messageRepository, groupRepository: session.groupRepository,
      whistleRepository: session.whistleRepository,
      messageDeletion: session.messageDeletionRepository,
      flush: session.flushControlOutboxUseCase, setups: session.chatSetups)
  }
}

// MARK: - Backup, transfer and restore

extension AppShell {
  /// Whether the mark of a join that has not ended is there, asked after an unlock: the login took
  /// a mark that is over off already.
  var isJoinMarked: Bool {
    let stage = try? container.joinMarker.stage()
    return stage != nil
  }

  /// The screen the user comes back to after an unlock: the lock clears the screens, but a device
  /// transfer or a backup write goes on without them, or ended with an outcome nobody has seen.
  var workToResume: NavigationEvent? {
    if container.sendTransferRun.hasStateToShow { return ScreenNavigation.sendTransfer }
    if container.backupWriteRun.hasStateToShow { return ScreenNavigation.createBackup }
    return nil
  }

  func createBackupViewModel(_ entry: BackStackEntry) -> CreateBackupViewModel {
    screen(entry) {
      CreateBackupViewModel(
        run: container.backupWriteRun, wordlist: .bundled, pinStepUp: pinStepUp,
        globalErrorHandler: container.errorHandler)
    }
  }

  /// Where the backup the screen writes goes: a document of the app's export directory, shown in
  /// the document picker when the archive is done.
  func backupOutput(fileName: String) -> any BackupOutput {
    let presenter = container.backupDocumentPresenter
    return ExportedBackupOutput(
      directory: container.exportDirectory, fileName: fileName,
      present: { await presenter.presentExport(of: $0) })
  }

  func restoreFileViewModel(_ entry: BackStackEntry) -> RestoreFileViewModel {
    screen(entry) {
      RestoreFileViewModel(
        restoreBackup: RestoreBackupUseCase(archive: container.backupArchive),
        setupCompletion: container.authenticationStateManager, flow: container.restoreFlowStore,
        foreground: container.transferForeground, wordlist: .bundled,
        hasSecureLockScreenUseCase: HasSecureLockScreenUseCase(
          deviceLockState: container.deviceLockState),
        globalErrorHandler: container.errorHandler)
    }
  }

  /// The old phone's side of a transfer. It closes the account's whistles and erases the phone,
  /// so it takes the session.
  func sendTransferViewModel(_ entry: BackStackEntry) -> SendTransferViewModel? {
    sessionScreen(entry) { session in
      SendTransferViewModel(
        run: container.sendTransferRun,
        closeOpenWhistles: CloseOpenWhistlesUseCase(
          getConversations: GetConversationsIncludingHiddenUseCase(
            messageRepository: session.messageRepository),
          closeWhistle: CloseWhistleUseCase(whistleRepository: session.whistleRepository)),
        pinStepUp: pinStepUp, globalErrorHandler: container.errorHandler)
    }
  }

  func linkJoinViewModel(_ entry: BackStackEntry) -> LinkJoinViewModel {
    screen(entry) {
      let session = container.session()
      return LinkJoinViewModel(
        join: session.joinAccount, progress: session.joinProgress,
        qrRenderer: container.qrCodeRenderer, setupCompletion: container.authenticationStateManager,
        flow: container.restoreFlowStore, history: container.owedHistory,
        prepare: container.openSessionDatabase,
        sessionOpen: container.authenticationStateManager.isAuthenticated,
        globalErrorHandler: container.errorHandler)
    }
  }

  func linkedDevicesViewModel(_ entry: BackStackEntry) -> LinkedDevicesViewModel? {
    sessionScreen(entry) { session in
      LinkedDevicesViewModel(
        service: session.linkedDevices, relink: session.relinkAtMaximum, pinStepUp: pinStepUp,
        globalErrorHandler: container.errorHandler)
    }
  }

  func restoreTransferViewModel(_ entry: BackStackEntry) -> RestoreTransferViewModel {
    screen(entry) {
      RestoreTransferViewModel(
        sessions: container.transferSessions,
        restoreFromTransfer: RestoreFromTransferUseCase(archive: container.backupArchive),
        setupCompletion: container.authenticationStateManager, flow: container.restoreFlowStore,
        hasSecureLockScreenUseCase: HasSecureLockScreenUseCase(
          deviceLockState: container.deviceLockState),
        globalErrorHandler: container.errorHandler)
    }
  }
}
