import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The loaded screen: the title and the sections, scrolling behind the translucent bottom
/// bar.
struct SettingsContent: View {
  let state: SettingsUiState
  let reminderInterval: BackupReminderInterval?
  let bottomContentPadding: CGFloat
  let actions: SettingsActions
  var appearanceRow = AnyView(EmptyView())
  /// The name of the row that takes a code; nil leaves the row out.
  var redeemTitle: String?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      header
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
          profileSection
          subscriptionSection
          securitySection
          backupSection
          storageSection
          chatsSection
          privacySection
          appearanceSection
          languageSection
          aboutSection
          accountSection
        }
        .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        .padding(.top, NyxDimensions.tabListTopPadding)
        // Clears the translucent bar this column scrolls behind.
        .padding(.bottom, bottomContentPadding + NyxDimensions.bottomBarContentSpacing)
        .frame(maxWidth: NyxDimensions.contentMaxWidth)
        .frame(maxWidth: .infinity)
      }
    }
  }

  /// The title: Bricolage Grotesque 36 points, tracked -1.8, as every tab's header.
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(36),
    letterSpacing: .ui(-1.8))

  /// The same header as the other tabs: fixed above the scrolling sections.
  private var header: some View {
    HStack {
      Text(L10n.string(.settingsTitle))
        .nyxTextStyleInLineBox(Self.titleStyle)
        .foregroundStyle(theme.colorScheme.onBackground)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 0)
      // The room the Whistles header's search button takes, so every title sits alike.
      NyxIconButtonSpace()
    }
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.tabHeaderVerticalPadding)
  }

  private var profileSection: some View {
    SettingsSection(title: L10n.string(.settingsProfileSection)) {
      ProfileCard(
        displayName: state.displayName,
        avatarUrl: state.avatarUrl,
        picture: state.pictureRef,
        isSavingPicture: state.isSavingPicture,
        isEditing: state.isEditingDisplayName,
        draft: state.displayNameDraft,
        isSaving: state.isSavingDisplayName,
        avatarContentDescription: L10n.string(.settingsProfileAvatarDescription),
        displayNameLabel: L10n.string(.settingsProfileDisplayNameLabel),
        placeholder: L10n.string(.settingsProfileDisplayNamePlaceholder),
        editActionLabel: L10n.string(.settingsProfileEdit),
        saveActionLabel: L10n.string(.settingsProfileSave),
        cancelActionLabel: L10n.string(.settingsProfileCancel),
        onEditClick: actions.onEditDisplayName,
        onDraftChange: actions.onDisplayNameDraftChange,
        onSave: actions.onDisplayNameSave,
        onCancel: actions.onDisplayNameCancel,
        onPictureChosen: actions.onPictureChosen,
        onPictureRemoved: actions.onPictureRemoved,
        errorMessage: state.displayNameError.map(SettingsCopy.message(for:))
      )
    }
  }

  /// Hidden while the mediator does not enforce payment: nothing to buy or to lose yet.
  @ViewBuilder private var subscriptionSection: some View {
    if let status = state.subscription, status.enforced {
      SubscriptionSection(status: status, redeemTitle: redeemTitle, actions: actions)
    }
  }

  private var securitySection: some View {
    SettingsSection(title: L10n.string(.settingsSecuritySection)) {
      let rows = SettingsSecurityRow.rows(for: state)
      ForEach(Array(rows.enumerated()), id: \.element) { index, row in
        if index > 0 { SettingsSectionDivider() }
        securityRow(row)
      }
    }
  }

  @ViewBuilder
  private func securityRow(_ row: SettingsSecurityRow) -> some View {
    switch row {
    case .noScreenLock:
      // A warning that stays while the phone has no passcode, never a block
      NoScreenLockCard()
        .padding(NyxDimensions.paddingMedium)
    case .changePin:
      SettingsRow(
        label: L10n.string(.settingsSecurityChangePin),
        onClick: actions.onChangePin,
        onClickLabel: L10n.string(.settingsSecurityChangePin),
        supportingText: L10n.string(.settingsSecurityChangePinDescription)
      )
    case .duressPin:
      SettingsRow(
        label: L10n.string(.settingsSecurityDuressPin),
        onClick: actions.onDuressPin,
        onClickLabel: L10n.string(.settingsSecurityDuressPin),
        supportingText: L10n.string(.settingsSecurityDuressPinDescription)
      )
    case .presence:
      SettingsRow(
        label: L10n.string(.settingsSecurityPresence),
        onClick: actions.onPresence,
        onClickLabel: L10n.string(.settingsSecurityPresence),
        supportingText: SettingsCopy.presenceSupportingText(state)
      )
    case .secretCode:
      // The same text and the same row whether a secret code is set or not, or anything is hidden
      SettingsRow(
        label: L10n.string(.settingsSecuritySecretCode),
        onClick: actions.onSecretCode,
        onClickLabel: L10n.string(.settingsSecuritySecretCode),
        supportingText: L10n.string(.settingsSecuritySecretCodeDescription)
      )
    case .biometric:
      SettingsToggleRow(
        label: L10n.string(.settingsSecurityBiometric),
        checked: state.isBiometricEnabled,
        onCheckedChange: actions.onBiometricToggle,
        onToggleLabel: L10n.string(.settingsSecurityBiometric),
        toggleStateDescription: SettingsCopy.biometricStateDescription(state),
        supportingText: SettingsCopy.biometricSupportingText(state)
      )
    case .lockAfter:
      SettingsRow(
        label: L10n.string(.settingsSecurityLockAfter),
        onClick: actions.onLockTimeoutClick,
        onClickLabel: L10n.string(.settingsSecurityLockAfter),
        supportingText: SettingsCopy.lockAfterSupportingText(state),
        value: state.lockTimeout.label
      )
    }
  }

  /// "Backup and transfer": the backup file and the phone-to-phone transfer, each its own screen,
  /// and the reminder to back up.
  private var backupSection: some View {
    SettingsSection(title: L10n.string(.backupSettingsSection)) {
      ForEach(Array(SettingsBackupRow.allCases.enumerated()), id: \.element) { index, row in
        if index > 0 { SettingsSectionDivider() }
        switch row {
        case .createBackup, .transfer, .linkedDevices:
          SettingsRow(
            label: L10n.string(row.labelKey),
            onClick: actions.action(for: row),
            onClickLabel: L10n.string(row.labelKey),
            supportingText: L10n.string(row.descriptionKey)
          )
        case .reminder:
          BackupReminderRow(interval: reminderInterval, onClick: actions.action(for: row))
        }
      }
    }
  }

  /// What Nyx keeps on this phone and how to free it; opens its own screen.
  private var storageSection: some View {
    SettingsSection(title: L10n.string(.storageSettingsSection)) {
      SettingsRow(
        label: L10n.string(.storageSettingsRow),
        onClick: actions.onStorageClick,
        onClickLabel: L10n.string(.storageSettingsRow),
        supportingText: L10n.string(.storageSettingsDescription)
      )
    }
  }

  /// What the chats send, what a double tap does and how large message text is: each picked in a
  /// sheet.
  private var chatsSection: some View {
    SettingsSection(title: L10n.string(.settingsChatsSection)) {
      SettingsRow(
        label: L10n.string(.settingsMediaQuality),
        onClick: actions.onMediaQualityClick,
        onClickLabel: L10n.string(.settingsMediaQuality),
        supportingText: L10n.string(.settingsMediaQualityDescription),
        value: state.mediaQuality.label
      )
      SettingsSectionDivider()
      SettingsRow(
        label: L10n.string(.settingsDoubleTap),
        onClick: actions.onDoubleTapClick,
        onClickLabel: L10n.string(.settingsDoubleTap),
        supportingText: L10n.string(.settingsDoubleTapDescription),
        value: state.doubleTap.valueText
      )
      SettingsSectionDivider()
      SettingsRow(
        label: L10n.string(.settingsMessageTextSize),
        onClick: actions.onMessageTextSizeClick,
        onClickLabel: L10n.string(.settingsMessageTextSize),
        supportingText: L10n.string(.settingsMessageTextSizeDescription),
        value: state.messageTextSize.label
      )
    }
  }

  private var privacySection: some View {
    SettingsSection(title: L10n.string(.settingsPrivacySection)) {
      let rows = SettingsPrivacyRow.rows(for: state)
      ForEach(Array(rows.enumerated()), id: \.element) { index, row in
        if index > 0 { SettingsSectionDivider() }
        privacyRow(row)
      }
    }
  }

  @ViewBuilder
  private func privacyRow(_ row: SettingsPrivacyRow) -> some View {
    switch row {
    case .privacyLevel:
      SettingsRow(
        label: L10n.string(.privacyLevelTitle),
        onClick: actions.onPrivacyLevelClick,
        onClickLabel: L10n.string(.privacyLevelTitle),
        supportingText: SettingsCopy.privacyLevelSupportingText(state)
      )
    case .linkPreviews:
      SettingsToggleRow(
        label: L10n.string(.settingsPrivacyLinkPreviews),
        checked: state.isLinkPreviewEnabled,
        onCheckedChange: actions.onLinkPreviewToggle,
        onToggleLabel: L10n.string(.settingsPrivacyLinkPreviews),
        toggleStateDescription: SettingsCopy.linkPreviewStateDescription(state),
        supportingText: L10n.string(.settingsPrivacyLinkPreviewsDescription)
      )
    case .newChatTimer:
      SettingsRow(
        label: L10n.string(.settingsPrivacyDefaultTimer),
        onClick: actions.onNewChatTimerClick,
        onClickLabel: L10n.string(.settingsPrivacyDefaultTimer),
        supportingText: L10n.string(.settingsPrivacyDefaultTimerDescription),
        value: ChatTimerSheet.label(state.newChatTimerSecs)
      )
    case .incognitoKeyboard:
      SettingsToggleRow(
        label: L10n.string(.settingsPrivacyIncognitoKeyboard),
        checked: state.isIncognitoKeyboardEnabled,
        onCheckedChange: actions.onIncognitoKeyboardToggle,
        onToggleLabel: L10n.string(.settingsPrivacyIncognitoKeyboard),
        toggleStateDescription: SettingsCopy.incognitoKeyboardStateDescription(state),
        supportingText: L10n.string(.settingsPrivacyIncognitoKeyboardDescription)
      )
    case .screenSecurity:
      SettingsToggleRow(
        label: L10n.string(.settingsPrivacyScreenSecurity),
        checked: state.isScreenSecurityEnabled,
        onCheckedChange: actions.onScreenSecurityToggle,
        onToggleLabel: L10n.string(.settingsPrivacyScreenSecurity),
        toggleStateDescription: SettingsCopy.screenSecurityStateDescription(state),
        supportingText: L10n.string(.settingsPrivacyScreenSecurityDescription)
      )
    case .allowNotifications:
      SettingsRow(
        label: L10n.string(.settingsPrivacyAllowNotifications),
        onClick: actions.onAllowNotificationsClick,
        onClickLabel: L10n.string(.settingsPrivacyAllowNotifications),
        supportingText: SettingsCopy.allowNotificationsSupportingText(state)
      )
    case .allowFullScreen:
      SettingsRow(
        label: L10n.string(.settingsPrivacyAllowFullScreen),
        onClick: actions.onAllowFullScreenIntentClick,
        onClickLabel: L10n.string(.settingsPrivacyAllowFullScreen),
        supportingText: SettingsCopy.allowFullScreenSupportingText(state)
      )
    }
  }

  private var appearanceSection: some View {
    SettingsSection(title: L10n.string(.appearanceSettingsSection)) {
      appearanceRow.padding(NyxDimensions.spacingMedium)
    }
  }

  private var languageSection: some View {
    SettingsSection(title: L10n.string(.settingsLanguageSection)) {
      SettingsRow(
        label: L10n.string(.settingsLanguageLabel),
        onClick: actions.onLanguageClick,
        onClickLabel: L10n.string(.settingsLanguageLabel),
        supportingText: L10n.string(.settingsLanguageDescription),
        value: state.currentLanguage?.displayName
      )
    }
  }

  private var aboutSection: some View {
    SettingsSection(title: L10n.string(.settingsAboutSection)) {
      // Informational: disabled, so VoiceOver does not offer it as an action, but drawn as a
      // normal row, and without the chevron, so it promises no destination.
      SettingsRow(
        label: L10n.string(.settingsAboutVersion),
        onClick: {},
        onClickLabel: L10n.string(.settingsAboutVersion),
        value: SettingsAppVersion.current,
        enabled: false,
        showChevron: false
      )

      SettingsSectionDivider()

      SettingsRow(
        label: L10n.string(.settingsAboutTerms),
        onClick: actions.onTermsClick,
        onClickLabel: L10n.string(.settingsAboutTerms),
        supportingText: L10n.string(.settingsAboutTermsDescription)
      )

      SettingsSectionDivider()

      SettingsRow(
        label: L10n.string(.settingsAboutLicences),
        onClick: actions.onLicencesClick,
        onClickLabel: L10n.string(.settingsAboutLicences),
        supportingText: L10n.string(.settingsAboutLicencesDescription)
      )

      SettingsSectionDivider()

      SettingsRow(
        label: L10n.string(.diagSendLabel),
        onClick: actions.onDiagnosticsClick,
        onClickLabel: L10n.string(.diagSendLabel),
        supportingText: L10n.string(.diagSendDescription)
      )
    }
  }

  private var accountSection: some View {
    SettingsSection(title: L10n.string(.settingsAccountSection)) {
      SettingsRow(
        label: L10n.string(.settingsDeleteAccount),
        onClick: actions.onDeleteAccountClick,
        onClickLabel: L10n.string(.settingsDeleteAccount),
        supportingText: L10n.string(.settingsDeleteAccountDescription)
      )
    }
  }
}
