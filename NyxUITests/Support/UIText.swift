/// The English texts the UI tests find the screens by, each under the name of its string in the
/// catalog (`Localizable.xcstrings`, generated from nyx-android), as nyx-android's UI tests find
/// theirs by text. The UI tests run the app in English (`-AppleLanguages (en)`) unless a test
/// picks another language.
///
/// NyxAppCoreTests' `UITestCopiesTests` reads this file and holds each text to its source by the
/// doc line above it: the catalog string it names in English (whole, or a part of it when the
/// line says so after a comma), or in Serbian when the line says "in Serbian"; the language's own
/// name; `LogInViewModel`'s message; or the directory fixture.
enum UIText {
  // Welcome
  /// `welcome_chat_better`
  static let welcomeTitle = "Chat better."
  /// `welcome_set_up`
  static let welcomeSetUp = "Set up"

  /// `welcome_restore`
  static let welcomeRestore = "Restore"
  /// `welcome_restore_choice_title`
  static let welcomeRestoreChoiceTitle = "Bring your account here"
  /// `welcome_restore_choice_transfer`
  static let welcomeRestoreChoiceTransfer = "Transfer from old phone"
  /// `welcome_restore_choice_file`
  static let welcomeRestoreChoiceFile = "Restore from backup file"

  // PIN setup
  /// `pin_setup_main_title`
  static let pinSetupTitle = "Set a PIN"
  /// `pin_setup_confirm_instruction`
  static let pinSetupConfirm = "Confirm PIN"

  // Privacy level
  /// `privacy_setup_title`
  static let privacySetupTitle = "Choose your privacy level"
  /// `privacy_level_standard`
  static let privacyLevelStandard = "Standard"
  /// `privacy_setup_continue`
  static let privacySetupContinue = "Continue"

  // Appearance
  /// `appearance_setup_continue`
  static let appearanceContinue = "Continue"

  // Biometrics
  /// `biometrics_maybe_later`
  static let biometricsMaybeLater = "Maybe later"

  // About you
  /// `about_you_title`
  static let aboutYouTitle = "Pick your display name"
  /// `about_you_next`
  static let aboutYouNext = "Next"

  // Login and lockout
  /// `login_enter_passcode_instruction`
  static let loginInstruction = "Enter your passcode to log in."
  /// `security_warning_title`
  static let securityWarningTitle = "Security Warning"
  /// `modal_warning_last_attempt`, its first sentence
  static let lastAttemptWarning = "You have 1 more attempt remaining"
  /// `modal_i_understand`
  static let iUnderstand = "I understand"
  /// `login_account_locked`
  static let accountLocked = "App Locked"
  /// `modal_account_locked_message`, up to its time
  static let accountLockedMessage = "The app has been locked due to too many incorrect passcode"
  /// `modal_account_locked_message`, the words before its time
  static let accountLockedTimePrefix = "Try again in "
  /// `login_lockout_message`, the words before its time: the line the PIN screen shows
  static let lockoutLine = "Try again in "

  /// The inline error after a wrong PIN while more than one attempt is left:
  /// `login_pin_attempts_remaining`, its plural's English "other" form.
  static func incorrectPin(remaining: Int) -> String {
    "Wrong PIN · \(remaining) tries left"
  }

  // Home
  /// `nav_chats`
  static let tabChats = "Chats"
  /// `nav_whistles`
  static let tabWhistles = "Whistles"
  /// `nav_settings`
  static let tabSettings = "Settings"
  /// `whistles_title`
  static let whistlesTitle = "Whistles"
  /// `whistles_empty_title`
  static let whistlesEmptyTitle = "No whistle conversations yet"
  /// `settings_title`
  static let settingsTitle = "Settings"

  // Subscription
  /// `paywall_continue_free`
  static let paywallContinueFree = "Continue free"

  // Backup and restore
  /// `backup_settings_create`
  static let backupSettingsCreate = "Create backup file"
  /// `backup_create_start`
  static let backupCreateStart = "Continue"
  /// `backup_restore_choose_file`
  static let backupRestoreChooseFile = "Choose file"

  // Settings
  /// `settings_security_lock_after`
  static let lockAfter = "Lock after"
  /// `settings_lock_timeout_30_seconds`
  static let lockAfterThirtySeconds = "30 seconds"
  /// `backup_reminder_label`
  static let backupReminderLabel = "Remind me to back up"
  /// `backup_reminder_weekly`
  static let backupReminderWeekly = "Weekly"
  /// `backup_reminder_monthly`
  static let backupReminderMonthly = "Monthly"
  /// `settings_language_label`
  static let appLanguage = "App language"
  /// `storage_settings_row`
  static let storageRow = "Storage"
  /// `storage_subtitle`
  static let storageSubtitle = "What Nyx keeps on this phone."
  /// `storage_actions_title`
  static let storageActionsTitle = "Free up space"
  /// `content_desc_back`
  static let back = "Back"
  /// `settings_content_desc_back`
  static let goBack = "Go back"

  // Share to Nyx
  /// `share_target_title`
  static let shareTargetTitle = "Share to"

  // Settings in Serbian (`sr-Latn`)
  /// `AppLanguage.serbian.displayName`
  static let serbian = "Srpski"
  /// `nav_settings` in Serbian
  static let tabSettingsSerbian = "Podešavanja"
  /// `settings_language_label` in Serbian
  static let appLanguageSerbian = "Jezik aplikacije"
  /// `login_enter_passcode_instruction` in Serbian
  static let loginInstructionSerbian = "Unesite svoju lozinku za prijavu."
  /// `nav_chats` in Serbian
  static let tabChatsSerbian = "Razgovori"

  // Chat
  /// `chat_reply_action`
  static let reply = "Reply"
  /// `chat_reply_cancel`
  static let cancelReply = "Cancel reply"
  /// `chat_message_placeholder`
  static let messagePlaceholder = "Type your message"
  /// `chat_reply_to_you`
  static let replyToYou = "You"
  /// `chat_more_options`
  static let moreOptions = "More options"
  /// `chat_menu_action_search`
  static let menuSearch = "Search"
  /// `chat_search_placeholder`
  static let searchPlaceholder = "Search"
  /// `chat_search_position`, the words between its two numbers
  static let searchPositionConnector = " of "
  /// `chat_search_no_results`
  static let searchNoResults = "No results"
  /// `chat_search_previous`
  static let searchPrevious = "Previous match"
  /// `chat_search_next`
  static let searchNext = "Next match"
  /// `chat_search_clear`
  static let searchClear = "Clear search"
  /// `chat_search_close`
  static let searchClose = "Close search"
  /// `chat_link_copy`
  static let copyLink = "Copy link"
  /// `chat_link_copied`
  static let linkCopied = "Link copied"
  /// The peer's name in the conversation `UITestLaunch.seedChatArgument` seeds: `UITestLaunch.seedPeerName`
  static let seededPeerName = "Alice Johnson"
  /// The message the seeded conversation holds: `UITestLaunch.seedPeerMessage`
  static let seededPeerMessage = "Lunch at noon?"

  // Whistles
  /// `whistles_directory_browse`
  static let browseOrganisations = "Browse organisations"
  /// `new_chat_chooser_whistle_title`
  static let newWhistleRow = "New whistle"
  /// `whistles_directory_title`
  static let directoryTitle = "Organisations"
  /// `whistles_org_verified`
  static let verified = "Verified"
  /// `whistles_org_unverified`
  static let unverified = "Not verified"
  /// `content_desc_verified_badge`
  static let verifiedBadge = "Verified organisation"
  /// `whistles_org_inactive`
  static let notAcceptingWhistles = "Not accepting whistles"
  /// `whistles_org_website`
  static let visitWebsite = "Visit their website"
  /// `whistles_external_link_title`
  static let externalLinkTitle = "Leave Nyx to open this link?"
  /// `whistles_external_link_cancel`
  static let externalLinkStay = "Stay here"
  /// `whistles_external_link_confirm`
  static let externalLinkOpen = "Open link"

  // The directory fixture (`directory_fixture.json`)
  /// The first organisation's name: verified, active, with a website.
  static let demoNews = "Demo News \"Desk\""
  /// The second organisation's name: unverified, not active.
  static let zeroOrg = "Zero \\ Backslash & <tag>"
  /// A search that only the second organisation's name matches.
  static let zeroOrgSearch = "Zero"
  /// The first organisation's website.
  static let demoNewsWebsite = "https://example.org/news"
}
