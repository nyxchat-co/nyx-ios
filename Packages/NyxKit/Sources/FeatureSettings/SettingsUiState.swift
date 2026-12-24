import Foundation
import NyxDomain

/// Everything the Settings tab renders.
///
/// A single value rather than a set of phases: the render paths (`isLoading`, `loadFailed`,
/// loaded) are cheap booleans, and every section can fail or refresh on its own without the
/// others losing their content.
public struct SettingsUiState: Sendable, Hashable {
  // Screen phase
  public var isLoading: Bool
  public var loadFailed: Bool

  // Profile
  public var displayName: String
  public var avatarUrl: String?
  public var isEditingDisplayName: Bool
  public var displayNameDraft: String
  public var isSavingDisplayName: Bool
  /// What saving the profile does to the picture; nil leaves it as it is.
  public var pictureDraft: PictureDraft?
  public var displayNameError: DisplayNameError?
  /// The user's own picture; nil while there is none.
  public var pictureRef: AttachmentImageRef?
  /// A picture is being made or sent.
  public var isSavingPicture: Bool
  /// The one-time notice on what a shown picture tells contacts is up, with a picture waiting.
  public var pictureFailed: Bool = false
  public var showPictureNotice: Bool

  // Security
  public var biometricAvailability: GetBiometricAvailabilityUseCase.Result
  public var isBiometricEnabled: Bool
  public var showBiometricEnrollmentPrompt: Bool
  public var biometricError: Bool
  /// The system's settings did not open, so the user was sent nowhere and needs telling rather
  /// than being left staring at the row.
  public var enrollmentLaunchFailed: Bool
  public var lockTimeout: AppLockTimeout
  public var showLockTimeoutModal: Bool
  public var lockTimeoutError: Bool
  /// The interval of the presence check while it is on; nil while it is off.
  public var presenceInterval: PresenceInterval?

  /// The subscription as its section shows it; nil until read, and the section stays hidden while
  /// the mediator does not enforce payment.
  public var subscription: SubscriptionStatus?
  public var showRedeemCodeSheet = false

  // Privacy (`docs/protocols/push.md`, "Registration")
  /// The privacy level in force. The maximum level has no push, so the Privacy row says messages
  /// arrive only while Nyx is open.
  public var privacyLevel: PrivacyLevel
  /// True until read, so the "Allow notifications" row does not flash while the screen loads.
  public var notificationsEnabled: Bool
  /// A ring could not take the full screen (Android's API 34 permission), so the row that opens
  /// the setting shows. iOS has no such permission, so it stays false there.
  public var showFullScreenIntentOffer: Bool
  /// The system's settings did not open, so the user was sent nowhere and needs telling.
  public var systemSettingsLaunchFailed: Bool
  /// Whether this phone loads the pages the user links to build their previews; off by default. It
  /// governs sending only: a preview that arrives is shown either way.
  public var isLinkPreviewEnabled: Bool
  /// The lifetime new chats start with, in seconds, 0 for none, and whether its sheet is up.
  public var newChatTimerSecs: Int
  public var showNewChatTimerModal: Bool
  /// Whether the composer of an ordinary chat refuses the keyboards of other apps and does not
  /// autocorrect; off by default. A whistle's composer always does.
  public var isIncognitoKeyboardEnabled: Bool
  /// Whether the app covers itself in the app switcher and while the screen is recorded; on by
  /// default.
  public var isScreenSecurityEnabled: Bool

  // Chats
  /// The level photos and videos are encoded at when they are sent
  /// (`docs/protocols/attachments.md`, "On the device"). Whistle threads always send Standard.
  public var mediaQuality: MediaQuality
  public var showMediaQualityModal: Bool
  /// What a double tap on a message bubble does, and whether its sheet is up.
  public var doubleTap: DoubleTapChoice
  public var showDoubleTapModal: Bool
  /// How large message text is drawn, and whether its sheet is up.
  public var messageTextSize: MessageTextSize
  public var showMessageTextSizeModal: Bool

  /// Whether the phone has a passcode. False raises a warning in Security, never a block.
  public var hasSecureLockScreen: Bool

  // Language
  public var availableLanguages: [Language]
  public var currentLanguage: Language?
  public var showLanguageModal: Bool

  public init(
    isLoading: Bool = true,
    loadFailed: Bool = false,
    displayName: String = "",
    avatarUrl: String? = nil,
    isEditingDisplayName: Bool = false,
    displayNameDraft: String = "",
    isSavingDisplayName: Bool = false,
    displayNameError: DisplayNameError? = nil,
    pictureRef: AttachmentImageRef? = nil,
    isSavingPicture: Bool = false,
    showPictureNotice: Bool = false,
    biometricAvailability: GetBiometricAvailabilityUseCase.Result = .unsupported,
    isBiometricEnabled: Bool = false,
    showBiometricEnrollmentPrompt: Bool = false,
    biometricError: Bool = false,
    enrollmentLaunchFailed: Bool = false,
    lockTimeout: AppLockTimeout = .defaultTimeout,
    showLockTimeoutModal: Bool = false,
    lockTimeoutError: Bool = false,
    presenceInterval: PresenceInterval? = nil,
    subscription: SubscriptionStatus? = nil,
    privacyLevel: PrivacyLevel = .standard,
    notificationsEnabled: Bool = true,
    showFullScreenIntentOffer: Bool = false,
    systemSettingsLaunchFailed: Bool = false,
    isLinkPreviewEnabled: Bool = false,
    newChatTimerSecs: Int = 0,
    showNewChatTimerModal: Bool = false,
    isIncognitoKeyboardEnabled: Bool = false,
    isScreenSecurityEnabled: Bool = true,
    mediaQuality: MediaQuality = .default,
    showMediaQualityModal: Bool = false,
    doubleTap: DoubleTapChoice = .default,
    showDoubleTapModal: Bool = false,
    messageTextSize: MessageTextSize = .default,
    showMessageTextSizeModal: Bool = false,
    hasSecureLockScreen: Bool = true,
    availableLanguages: [Language] = [],
    currentLanguage: Language? = nil,
    showLanguageModal: Bool = false
  ) {
    self.isLoading = isLoading
    self.loadFailed = loadFailed
    self.displayName = displayName
    self.avatarUrl = avatarUrl
    self.isEditingDisplayName = isEditingDisplayName
    self.displayNameDraft = displayNameDraft
    self.isSavingDisplayName = isSavingDisplayName
    self.displayNameError = displayNameError
    self.pictureRef = pictureRef
    self.isSavingPicture = isSavingPicture
    self.showPictureNotice = showPictureNotice
    self.biometricAvailability = biometricAvailability
    self.isBiometricEnabled = isBiometricEnabled
    self.showBiometricEnrollmentPrompt = showBiometricEnrollmentPrompt
    self.biometricError = biometricError
    self.enrollmentLaunchFailed = enrollmentLaunchFailed
    self.lockTimeout = lockTimeout
    self.showLockTimeoutModal = showLockTimeoutModal
    self.lockTimeoutError = lockTimeoutError
    self.presenceInterval = presenceInterval
    self.subscription = subscription
    self.privacyLevel = privacyLevel
    self.notificationsEnabled = notificationsEnabled
    self.showFullScreenIntentOffer = showFullScreenIntentOffer
    self.systemSettingsLaunchFailed = systemSettingsLaunchFailed
    self.isLinkPreviewEnabled = isLinkPreviewEnabled
    self.newChatTimerSecs = newChatTimerSecs
    self.showNewChatTimerModal = showNewChatTimerModal
    self.isIncognitoKeyboardEnabled = isIncognitoKeyboardEnabled
    self.isScreenSecurityEnabled = isScreenSecurityEnabled
    self.mediaQuality = mediaQuality
    self.showMediaQualityModal = showMediaQualityModal
    self.doubleTap = doubleTap
    self.showDoubleTapModal = showDoubleTapModal
    self.messageTextSize = messageTextSize
    self.showMessageTextSizeModal = showMessageTextSizeModal
    self.hasSecureLockScreen = hasSecureLockScreen
    self.availableLanguages = availableLanguages
    self.currentLanguage = currentLanguage
    self.showLanguageModal = showLanguageModal
  }

  /// The screen has content worth showing. Settings is never really empty, since a signed-in user
  /// always has a profile, a PIN and a version, so the "empty" path collapses into `loadFailed`:
  /// the only way to reach Settings with nothing to show is a failed read.
  public var hasContent: Bool { !isLoading && !loadFailed }

  /// The device has biometric hardware worth a row.
  public var showBiometricRow: Bool { biometricAvailability != .unsupported }

  /// A modal is on screen, which the host uses to drive the blur behind it.
  public var isAnyModalVisible: Bool {
    isEditingDisplayName || showLanguageModal || showLockTimeoutModal || showMediaQualityModal
      || showDoubleTapModal
      || showNewChatTimerModal || showMessageTextSizeModal || showRedeemCodeSheet
      || showBiometricEnrollmentPrompt || showPictureNotice || pictureFailed
  }
}

/// Why a display-name edit was rejected: nyx-android's `DisplayNameError`. A case rather than a
/// message, so the screen says it in its own string.
public enum DisplayNameError: String, Sendable, Hashable, CaseIterable {
  case empty = "EMPTY"
  case tooLong = "TOO_LONG"
  case saveFailed = "SAVE_FAILED"
}

/// A picture chosen in the profile editor, or the removal of the one there is.
public enum PictureDraft: Hashable, Sendable {
  case chosen(Data)
  case removed
}
