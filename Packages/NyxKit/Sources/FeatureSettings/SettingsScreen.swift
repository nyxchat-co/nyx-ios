import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// The Settings tab.
///
/// The composition root drops it into the tab bar as Android's `MainScreen` does, with
/// `bottomContentPadding`, the height of the translucent bar the content scrolls behind, which the
/// tab spends as scroll padding, and `onModalStateChanged`, told whether a modal is on screen so
/// the root can blur what lies outside the tab. "Change PIN" calls `onChangePin`, where the root
/// shows FeatureOnboarding's `ChangePinScreen`, "Storage" calls `onStorage`, where it shows
/// `StorageScreen`, and "Terms and Conditions" calls `onTerms`, where the root opens the site's terms page in the
/// browser: Android's `navigate(CHANGE_PIN)` and `navigate(STORAGE)`.
/// "Create backup" and "Transfer to a new phone" call `onCreateBackup` and `onTransfer`, where the
/// root opens the backup and transfer screens (FeatureBackup): Android's `navigate(BACKUP_CREATE)`
/// and `navigate(TRANSFER_SEND)`, which its screen sends itself, not through the view model, as it
/// does "Privacy level" under Privacy (`onPrivacyLevel`, `navigate(TOR_SETTINGS)`). The
/// "Remind me to back up" row after them has a view model of its own (`BackupReminderViewModel`),
/// which Android's screen takes as a slot and the root gives here; its sheet is drawn over the tab
/// with the other modals. The language picker is NyxDesignSystem's `LanguageSelectionModal`, the
/// welcome screen's.
///
/// The screen keeps the first view model it is given and loads it as it first appears
/// (`SettingsViewModel.onAppear()`, Android's `init`). Each time the tab is back on screen it reads
/// the security state and the notification access again (`SettingsResumeTracker`), Android's
/// `repeatOnLifecycle(RESUMED)`. The biometric prompt goes through `device`, and the system's
/// settings open through `openURL`, as Android's screen raises `BiometricPrompt` and the settings
/// intents itself (`SettingsEventRouter`).
public struct SettingsScreen: View {
  @State private var viewModel: SettingsViewModel
  @State private var backupReminder: BackupReminderViewModel
  @State private var resumeTracker = SettingsResumeTracker()
  private let appearanceRow: AnyView
  private let messageSample: (MessageTextSize) -> AnyView
  private let router: SettingsEventRouter
  private let bottomContentPadding: CGFloat
  private let onModalStateChanged: ((Bool) -> Void)?
  private let onCreateBackup: () -> Void
  private let onTransfer: () -> Void
  private let onLinkedDevices: () -> Void
  private let onPrivacyLevel: () -> Void
  private let onChangePlan: () -> Void
  private let onFamilyCodes: () -> Void
  private let redeemCode: RedeemCodeViewModel?
  private let onLicences: () -> Void
  private let onDiagnostics: () -> Void
  private let onDeleteAccount: () -> Void

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.inAppNotifier) private var notifier

  /// `device` defaults to the device's LocalAuthentication and `openURL` to
  /// `UIApplication.open(_:)`; the previews and the tests pass their own.
  public init(
    viewModel: SettingsViewModel,
    backupReminder: BackupReminderViewModel,
    appearance: AppearanceViewModel,
    redeemCode: RedeemCodeViewModel? = nil,
    messageSample: @escaping (MessageTextSize) -> AnyView = { _ in AnyView(EmptyView()) },
    device: any BiometricsDevice = LocalAuthenticationBiometricsDevice(),
    openURL: @escaping @MainActor (URL) async -> Bool = { await UIApplication.shared.open($0) },
    bottomContentPadding: CGFloat = NyxDimensions.bottomNavHeight,
    onModalStateChanged: ((Bool) -> Void)? = nil,
    onChangePin: @escaping () -> Void,
    onDuressPin: @escaping () -> Void,
    onPresence: @escaping () -> Void = {},
    onSubscription: @escaping () -> Void = {},
    onChangePlan: @escaping () -> Void = {},
    onFamilyCodes: @escaping () -> Void = {},
    onSecretCode: @escaping () -> Void,
    onStorage: @escaping () -> Void,
    onTerms: @escaping () -> Void,
    onCreateBackup: @escaping () -> Void,
    onTransfer: @escaping () -> Void,
    onLinkedDevices: @escaping () -> Void = {},
    onPrivacyLevel: @escaping () -> Void,
    onLicences: @escaping () -> Void = {},
    onDiagnostics: @escaping () -> Void = {},
    onDeleteAccount: @escaping () -> Void = {}
  ) {
    _viewModel = State(initialValue: viewModel)
    _backupReminder = State(initialValue: backupReminder)
    appearanceRow = AnyView(AppearanceSettingsRow(viewModel: appearance))
    self.messageSample = messageSample
    self.onCreateBackup = onCreateBackup
    self.onTransfer = onTransfer
    self.onLinkedDevices = onLinkedDevices
    self.onPrivacyLevel = onPrivacyLevel
    self.onChangePlan = onChangePlan
    self.onFamilyCodes = onFamilyCodes
    self.redeemCode = redeemCode
    self.onLicences = onLicences
    self.onDiagnostics = onDiagnostics
    self.onDeleteAccount = onDeleteAccount
    var router = SettingsEventRouter(
      device: device, openURL: openURL, onChangePin: onChangePin, onDuressPin: onDuressPin,
      onSecretCode: onSecretCode, onStorage: onStorage, onTerms: onTerms)
    router.onPresence = onPresence
    router.onSubscription = onSubscription
    self.router = router
    self.bottomContentPadding = bottomContentPadding
    self.onModalStateChanged = onModalStateChanged
  }

  public var body: some View {
    SettingsStateView(
      state: viewModel.state,
      reminder: backupReminder.state,
      bottomContentPadding: bottomContentPadding,
      actions: SettingsActions(
        viewModel: viewModel, backupReminder: backupReminder, onCreateBackup: onCreateBackup,
        onTransfer: onTransfer, onLinkedDevices: onLinkedDevices, onPrivacyLevel: onPrivacyLevel,
        onChangePlan: onChangePlan, onFamilyCodes: onFamilyCodes, onLicences: onLicences,
        onDiagnostics: onDiagnostics, onDeleteAccount: onDeleteAccount),
      appearanceRow: appearanceRow,
      redeemCode: redeemCode,
      messageSample: messageSample
    )
    .pinStepUp(viewModel.stepUp)
    .onAppear {
      viewModel.onAppear()
      backupReminder.onAppear()
      if resumeTracker.appeared() { refresh() }
    }
    .onDisappear {
      resumeTracker.disappeared()
    }
    .onChange(of: scenePhase) { _, phase in
      if resumeTracker.scenePhaseChanged(to: phase) { refresh() }
    }
    .onChange(
      of: SettingsStateView.isBlurredBehind(viewModel.state, reminder: backupReminder.state),
      initial: true
    ) { _, isAnyModalVisible in
      onModalStateChanged?(isAnyModalVisible)
    }
    .task { await viewModel.followSubscription() }
    .task {
      for await event in viewModel.events {
        var router = router
        router.onNameSaved = { notifier?.show(.settingsNameSaved) }
        await router.handle(event, viewModel: viewModel)
      }
    }
  }

  /// What may have changed outside the app: Android's `RESUMED` block.
  private func refresh() {
    viewModel.refreshSecurityState()
    // Notifications are allowed in the system's own settings.
    viewModel.refreshNotificationAccess()
  }
}

/// The view model's handlers the screen calls, so a preview can draw the screen without one.
@MainActor
struct SettingsActions {
  var load: () -> Void = {}
  var onEditDisplayName: () -> Void = {}
  var onDisplayNameDraftChange: (String) -> Void = { _ in }
  var onDisplayNameSave: () -> Void = {}
  var onDisplayNameCancel: () -> Void = {}
  var onPictureLoading: () -> Void = {}
  var onPictureLoadFailed: () -> Void = {}
  var onPictureChosen: (Data) -> Void = { _ in }
  var onPictureRemoved: () -> Void = {}
  var onPictureNoticeAccepted: () -> Void = {}
  var onPictureNoticeDismissed: () -> Void = {}
  var onPictureFailedDismissed: () -> Void = {}
  var onChangePin: () -> Void = {}
  var onDuressPin: () -> Void = {}
  var onPresence: () -> Void = {}
  var onSubscription: () -> Void = {}
  var onChangePlan: () -> Void = {}
  var onFamilyCodes: () -> Void = {}
  var onManageSubscription: () -> Void = {}
  var onRedeemCodeClick: () -> Void = {}
  var onRedeemCodeDismiss: () -> Void = {}
  var onRedeemStoreCodeClick: () -> Void = {}
  var onSecretCode: () -> Void = {}
  var onBiometricToggle: (Bool) -> Void = { _ in }
  var onLockTimeoutClick: () -> Void = {}
  var onLockTimeoutSelect: (AppLockTimeout) -> Void = { _ in }
  var onLockTimeoutDismiss: () -> Void = {}
  var onLinkPreviewToggle: (Bool) -> Void = { _ in }
  var onNewChatTimerClick: () -> Void = {}
  var onNewChatTimerSelect: (Int) -> Void = { _ in }
  var onNewChatTimerDismiss: () -> Void = {}
  var onIncognitoKeyboardToggle: (Bool) -> Void = { _ in }
  var onScreenSecurityToggle: (Bool) -> Void = { _ in }
  var onMediaQualityClick: () -> Void = {}
  var onMediaQualitySelect: (MediaQuality) -> Void = { _ in }
  var onMediaQualityDismiss: () -> Void = {}
  var onDoubleTapClick: () -> Void = {}
  var onDoubleTapSelect: (DoubleTapChoice, Bool) -> Void = { _, _ in }
  var onDoubleTapDismiss: () -> Void = {}
  var onMessageTextSizeClick: () -> Void = {}
  var onMessageTextSizeSelect: (MessageTextSize) -> Void = { _ in }
  var onMessageTextSizeDismiss: () -> Void = {}
  var onAllowNotificationsClick: () -> Void = {}
  var onAllowFullScreenIntentClick: () -> Void = {}
  var onLanguageClick: () -> Void = {}
  var onLanguageSelect: (String) -> Void = { _ in }
  var onLanguageDismiss: () -> Void = {}
  var onStorageClick: () -> Void = {}
  var onTermsClick: () -> Void = {}
  var onCreateBackup: () -> Void = {}
  var onTransfer: () -> Void = {}
  var onLinkedDevices: () -> Void = {}
  var onPrivacyLevelClick: () -> Void = {}
  var onLicencesClick: () -> Void = {}
  var onDiagnosticsClick: () -> Void = {}
  var onDeleteAccountClick: () -> Void = {}
  var onReminderClick: () -> Void = {}
  var onReminderSelect: (BackupReminderInterval) -> Void = { _ in }
  var onReminderDismiss: () -> Void = {}
  var onBiometricEnrollmentAccept: () -> Void = {}
  var onBiometricEnrollmentDismiss: () -> Void = {}

  init() {}

  /// What a tap on `row` of the backup section does.
  func action(for row: SettingsBackupRow) -> () -> Void {
    switch row {
    case .createBackup: onCreateBackup
    case .transfer: onTransfer
    case .linkedDevices: onLinkedDevices
    case .reminder: onReminderClick
    }
  }

  init(
    viewModel: SettingsViewModel, backupReminder: BackupReminderViewModel,
    onCreateBackup: @escaping () -> Void = {}, onTransfer: @escaping () -> Void = {},
    onLinkedDevices: @escaping () -> Void = {}, onPrivacyLevel: @escaping () -> Void = {},
    onChangePlan: @escaping () -> Void = {}, onFamilyCodes: @escaping () -> Void = {},
    onLicences: @escaping () -> Void = {}, onDiagnostics: @escaping () -> Void = {},
    onDeleteAccount: @escaping () -> Void = {}
  ) {
    self.onCreateBackup = onCreateBackup
    self.onTransfer = onTransfer
    self.onLinkedDevices = onLinkedDevices
    onPrivacyLevelClick = onPrivacyLevel
    self.onChangePlan = onChangePlan
    self.onFamilyCodes = onFamilyCodes
    onLicencesClick = onLicences
    onDiagnosticsClick = onDiagnostics
    onDeleteAccountClick = onDeleteAccount
    onReminderClick = backupReminder.onRowClicked
    onReminderSelect = backupReminder.onIntervalChosen
    onReminderDismiss = backupReminder.onSheetDismissed
    load = viewModel.load
    onEditDisplayName = viewModel.onEditDisplayNameClicked
    onDisplayNameDraftChange = viewModel.onDisplayNameDraftChanged
    onDisplayNameSave = viewModel.onDisplayNameSaveClicked
    onDisplayNameCancel = viewModel.onDisplayNameEditCancelled
    onPictureLoading = viewModel.onPictureLoading
    onPictureLoadFailed = viewModel.onPictureLoadFailed
    onPictureChosen = viewModel.onPictureChosen
    onPictureRemoved = viewModel.onPictureRemoved
    onPictureNoticeAccepted = viewModel.onPictureNoticeAccepted
    onPictureNoticeDismissed = viewModel.onPictureNoticeDismissed
    onPictureFailedDismissed = viewModel.onPictureFailedDismissed
    onChangePin = viewModel.onChangePinClicked
    onDuressPin = viewModel.onDuressPinClicked
    onPresence = viewModel.onPresenceClicked
    onSubscription = viewModel.onSubscriptionClicked
    onManageSubscription = viewModel.onManageSubscriptionClicked
    onRedeemCodeClick = viewModel.onRedeemCodeClicked
    onRedeemCodeDismiss = viewModel.onRedeemCodeSheetDismissed
    onRedeemStoreCodeClick = viewModel.onRedeemStoreCodeClicked
    onSecretCode = viewModel.onSecretCodeClicked
    onBiometricToggle = viewModel.onBiometricToggled
    onLockTimeoutClick = viewModel.onLockTimeoutClicked
    onLockTimeoutSelect = viewModel.onLockTimeoutSelected
    onLockTimeoutDismiss = viewModel.onLockTimeoutModalDismissed
    onLinkPreviewToggle = viewModel.onLinkPreviewToggled
    onNewChatTimerClick = viewModel.onNewChatTimerClicked
    onNewChatTimerSelect = viewModel.onNewChatTimerSelected
    onNewChatTimerDismiss = viewModel.onNewChatTimerModalDismissed
    onIncognitoKeyboardToggle = viewModel.onIncognitoKeyboardToggled
    onScreenSecurityToggle = viewModel.onScreenSecurityToggled
    onMediaQualityClick = viewModel.onMediaQualityClicked
    onMediaQualitySelect = viewModel.onMediaQualitySelected
    onMediaQualityDismiss = viewModel.onMediaQualityModalDismissed
    onDoubleTapClick = viewModel.onDoubleTapClicked
    onDoubleTapSelect = { viewModel.onDoubleTapSelected($0, closeModal: $1) }
    onDoubleTapDismiss = viewModel.onDoubleTapModalDismissed
    onMessageTextSizeClick = viewModel.onMessageTextSizeClicked
    onMessageTextSizeSelect = viewModel.onMessageTextSizeSelected
    onMessageTextSizeDismiss = viewModel.onMessageTextSizeModalDismissed
    onAllowNotificationsClick = viewModel.onAllowNotificationsClicked
    onAllowFullScreenIntentClick = viewModel.onAllowFullScreenIntentClicked
    onLanguageClick = viewModel.onLanguageClicked
    onLanguageSelect = viewModel.onLanguageSelected
    onLanguageDismiss = viewModel.onLanguageModalDismissed
    onStorageClick = viewModel.onStorageClicked
    onTermsClick = viewModel.onTermsClicked
    onBiometricEnrollmentAccept = viewModel.onBiometricEnrollmentAccepted
    onBiometricEnrollmentDismiss = viewModel.onBiometricEnrollmentPromptDismissed
  }
}

/// `SettingsScreen` drawn from a state, so a preview can show any: the screen's `Box` and the
/// modals over it.
struct SettingsStateView: View {
  let state: SettingsUiState
  let reminder: BackupReminderUiState
  let bottomContentPadding: CGFloat
  let actions: SettingsActions
  /// The palette choice, which reads and writes through a view model of its own; nothing in a
  /// preview.
  var appearanceRow = AnyView(EmptyView())
  /// What the code sheet types into; nil in a preview, which then has no code row.
  var redeemCode: RedeemCodeViewModel?
  /// The sample bubble of the message text size sheet, which the chat module draws; none in a
  /// preview.
  var messageSample: (MessageTextSize) -> AnyView = { _ in AnyView(EmptyView()) }

  @Environment(\.nyxTheme) private var theme

  /// Whether the tab's content is blurred behind the modals: every one of them blurs it, the lock
  /// timeout sheet, the media quality sheet, the language list, the biometric enrolment prompt and
  /// the reminder's sheet.
  static func isBlurredBehind(
    _ state: SettingsUiState, reminder: BackupReminderUiState = BackupReminderUiState()
  ) -> Bool {
    state.isAnyModalVisible || reminder.isChoosing
  }

  var body: some View {
    ZStack {
      Group {
        switch SettingsRenderPath(state) {
        case .loading:
          SettingsLoading()
        case .error:
          SettingsError(onRetry: actions.load)
        case .content:
          SettingsContent(
            state: state, reminderInterval: reminder.interval,
            bottomContentPadding: bottomContentPadding, actions: actions,
            appearanceRow: appearanceRow, redeemTitle: redeemCode?.title)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.colorScheme.background.color.ignoresSafeArea())
      .modalBlur(Self.isBlurredBehind(state, reminder: reminder))

      if state.isEditingDisplayName {
        DisplayNameModal(
          currentName: state.displayName, draft: state.displayNameDraft,
          isSaving: state.isSavingDisplayName,
          errorMessage: state.displayNameError.map(SettingsCopy.message(for:)),
          onDraftChange: actions.onDisplayNameDraftChange, onSave: actions.onDisplayNameSave,
          onCancel: actions.onDisplayNameCancel,
          avatarUrl: state.avatarUrl, picture: state.pictureRef, pictureDraft: state.pictureDraft,
          isMakingPicture: state.isSavingPicture,
          onPictureLoading: actions.onPictureLoading,
          onPictureLoadFailed: actions.onPictureLoadFailed,
          onPictureChosen: actions.onPictureChosen, onPictureRemoved: actions.onPictureRemoved
        )
      }

      if state.showLockTimeoutModal {
        LockTimeoutModal(
          selected: state.lockTimeout,
          onSelect: actions.onLockTimeoutSelect,
          onDismiss: actions.onLockTimeoutDismiss
        )
      }

      if state.showMessageTextSizeModal {
        MessageTextSizeModal(
          selected: state.messageTextSize,
          sample: messageSample,
          onSelect: actions.onMessageTextSizeSelect,
          onDismiss: actions.onMessageTextSizeDismiss
        )
      }

      if state.showRedeemCodeSheet, let redeemCode {
        RedeemCodeSheet(viewModel: redeemCode, onDismiss: actions.onRedeemCodeDismiss)
      }

      if state.showDoubleTapModal {
        DoubleTapModal(
          selected: state.doubleTap,
          onSelect: actions.onDoubleTapSelect,
          onDismiss: actions.onDoubleTapDismiss
        )
      }

      if state.showNewChatTimerModal {
        ChatTimerSheet(
          currentSecs: state.newChatTimerSecs,
          title: L10n.string(.settingsPrivacyDefaultTimer),
          explainer: L10n.string(.settingsPrivacyDefaultTimerSheetExplainer),
          onChoose: actions.onNewChatTimerSelect,
          onDismiss: actions.onNewChatTimerDismiss
        )
      }

      if state.showMediaQualityModal {
        MediaQualityModal(
          selected: state.mediaQuality,
          onSelect: actions.onMediaQualitySelect,
          onDismiss: actions.onMediaQualityDismiss
        )
      }

      if reminder.isChoosing {
        BackupReminderSheet(
          selected: reminder.interval, onSelect: actions.onReminderSelect,
          onDismiss: actions.onReminderDismiss)
      }

      if state.showLanguageModal {
        LanguageSelectionModal(
          languages: LanguageSelectionModal.options(state.availableLanguages),
          matches: { SearchText.matches($0, query: $1) },
          onLanguageSelected: actions.onLanguageSelect,
          onDismiss: actions.onLanguageDismiss
        )
      }

      InfoModal(
        isVisible: state.pictureFailed,
        title: L10n.string(.settingsProfileChangePicture),
        message: L10n.string(.settingsProfilePictureFailed),
        primaryButtonText: L10n.string(.biometricSettingsModalOk),
        onPrimaryClick: actions.onPictureFailedDismissed,
        onDismiss: actions.onPictureFailedDismissed
      )

      InfoModal(
        isVisible: state.showPictureNotice,
        title: L10n.string(.settingsProfilePictureNoticeTitle),
        message: L10n.string(.settingsProfilePictureNoticeBody),
        primaryButtonText: L10n.string(.settingsProfileSave),
        secondaryButtonText: L10n.string(.settingsProfileCancel),
        onPrimaryClick: actions.onPictureNoticeAccepted,
        onSecondaryClick: actions.onPictureNoticeDismissed,
        onDismiss: actions.onPictureNoticeDismissed,
        icon: .user, iconUsesContentColor: true
      )

      // The onboarding copy and modal: the same "no biometric is enrolled, go to the device's
      // settings" case the biometrics screen handles.
      InfoModal(
        isVisible: state.showBiometricEnrollmentPrompt,
        title: L10n.string(.biometricSettingsModalTitle),
        message: L10n.string(.biometricSettingsModalMessage),
        primaryButtonText: L10n.string(.biometricSettingsModalOk),
        secondaryButtonText: L10n.string(.biometricSettingsModalCancel),
        onPrimaryClick: actions.onBiometricEnrollmentAccept,
        onSecondaryClick: actions.onBiometricEnrollmentDismiss,
        onDismiss: actions.onBiometricEnrollmentDismiss
      )
    }
  }
}

// MARK: - Render paths

/// The spinner while the screen loads.
struct SettingsLoading: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let color = theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha)
    VStack(spacing: 0) {
      // CircularProgressIndicator() at its default 40 dp: the system's large spinner.
      ProgressView()
        .progressViewStyle(.circular)
        .controlSize(.large)
        .tint(color.color)
      Text(L10n.string(.settingsLoading))
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(color)
        .padding(.top, NyxDimensions.spacingMedium)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// What the screen shows when the profile could not be read.
struct SettingsError: View {
  let onRetry: () -> Void

  var body: some View {
    ErrorState(
      title: L10n.string(.errorStateSettingsTitle),
      message: L10n.string(.errorStateBodyDevice), onRetry: onRetry)
  }
}

// MARK: - Previews

/// The states the previews draw.
private enum SettingsPreview {
  static let languages = [
    Language(code: "en", displayName: "English", isSelected: true),
    Language(code: "sr", displayName: "Srpski"),
  ]

  /// A loaded screen with `change` made to it.
  static func state(_ change: (inout SettingsUiState) -> Void = { _ in }) -> SettingsUiState {
    var state = SettingsUiState(
      isLoading: false,
      displayName: "Mark Anderson",
      displayNameDraft: "Mark Anderson",
      biometricAvailability: .available,
      isBiometricEnabled: true,
      lockTimeout: .oneMinute,
      availableLanguages: languages,
      currentLanguage: languages[0]
    )
    change(&state)
    return state
  }
}

#Preview("SettingsScreen") {
  SettingsStateView(
    state: SettingsPreview.state(), reminder: BackupReminderUiState(interval: .monthly),
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: SettingsActions()
  )
  .nyxTheme()
}

#Preview("SettingsScreen, notifications off") {
  SettingsStateView(
    state: SettingsPreview.state {
      $0.notificationsEnabled = false
    },
    reminder: BackupReminderUiState(interval: .weekly),
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: SettingsActions()
  )
  .nyxTheme()
}

#Preview("SettingsScreen, lock timeout") {
  SettingsStateView(
    state: SettingsPreview.state { $0.showLockTimeoutModal = true },
    reminder: BackupReminderUiState(interval: .monthly),
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: SettingsActions()
  )
  .nyxTheme()
}

#Preview("SettingsScreen, loading") {
  SettingsStateView(
    state: SettingsUiState(), reminder: BackupReminderUiState(),
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: SettingsActions()
  )
  .nyxTheme()
}

#Preview("SettingsScreen, error") {
  SettingsStateView(
    state: SettingsUiState(isLoading: false, loadFailed: true), reminder: BackupReminderUiState(),
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: SettingsActions()
  )
  .nyxTheme()
}

#Preview("SettingsScreen, backup reminder") {
  SettingsStateView(
    state: SettingsPreview.state(),
    reminder: BackupReminderUiState(interval: .monthly, isChoosing: true),
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: SettingsActions()
  )
  .nyxTheme()
}
